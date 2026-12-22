import Foundation

enum ModelGoal: String, CaseIterable, Encodable, Sendable {
    case reconcile, spending, analysis, question, balance
}

enum ModelTopic: String, Encodable, Sendable {
    case refund, duplicate, review, incoming, small, repeated, financial, question, balance
}

/// Identical hints share a rank. The suggestion IDs and their evidence stay in the view.
struct BalanceSignal: Hashable, Sendable {
    let kind: BalanceSuggestion.Kind
    let count: Int
}

extension AgentFinding.Kind {
    var modelTopic: ModelTopic {
        switch self {
        case .refund: .refund
        case .link: .duplicate
        case .review, .ambiguous: .review
        case .possibleReturn: .incoming
        }
    }
}

enum SpendingBand: String, Encodable, Sendable {
    case low = "under_30"
    case medium = "from_30_to_100"
    case high = "at_least_100"

    init(total: Int64) {
        self = total < 3_000 ? .low : total < 10_000 ? .medium : .high
    }
}

/// The only financial payload the adapter can encode. Free-form text, dates,
/// names, account numbers and exact amounts have no representation here.
struct ModelPrompt: Sendable {
    struct Choice: Encodable, Sendable, Identifiable {
        let id: String
        let topic: ModelTopic
        let count: Int
        let window: String?
        let band: SpendingBand?
        let signal: FinancialSignal?
        let intent: QuestionIntent?
        let balance: BalanceSignal?

        fileprivate init(_ topic: ModelTopic, count: Int, window: Bool, band: SpendingBand?) {
            id = String(UUID().uuidString.prefix(8))
            self.topic = topic
            self.count = count
            self.window = window ? "last_30_days" : nil
            self.band = band
            signal = nil
            intent = nil
            balance = nil
        }

        fileprivate init(signal: FinancialSignal) {
            // Use a different alias length so review IDs can never match analysis IDs.
            id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))
            topic = .financial
            count = 0
            window = nil
            band = nil
            self.signal = signal
            intent = nil
            balance = nil
        }

        fileprivate init(intent: QuestionIntent) {
            // Question aliases are disjoint from review and reminder aliases.
            id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24))
            topic = .question
            count = 0
            window = nil
            band = nil
            signal = nil
            self.intent = intent
            balance = nil
        }

        fileprivate init(balance: BalanceSignal) {
            id = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            topic = .balance
            count = balance.count
            window = nil
            band = nil
            signal = nil
            intent = nil
            self.balance = balance
        }

        private enum CodingKeys: String, CodingKey { case id, topic, count, window, band, signal, intent }

        func encode(to encoder: Encoder) throws {
            var row = encoder.container(keyedBy: CodingKeys.self)
            try row.encode(id, forKey: .id)
            if let intent {
                try row.encode(intent, forKey: .intent)
                return
            }
            if let signal {
                try row.encode(signal, forKey: .signal)
                return
            }
            if let balance {
                try row.encode(balance.kind.rawValue, forKey: .signal)
                try row.encode(balance.count, forKey: .count)
                return
            }
            try row.encode(topic, forKey: .topic)
            try row.encode(count, forKey: .count)
            try row.encodeIfPresent(window, forKey: .window)
            try row.encodeIfPresent(band, forKey: .band)
        }
    }

    private struct Payload: Encodable {
        let goal: ModelGoal
        let choices: [Choice]
    }

    let query: ModelQuery
    let choices: [Choice]
    let goal: ModelGoal?
    let fields: ModelFields
    private(set) var isExample = false

    /// A single checked topic is useful for previewing the remaining selection.
    /// It cannot be ranked against anything and must not use a paid request.
    var canRankSignals: Bool {
        goal == .analysis && fields.isEmpty && choices.count >= 2
            && choices.allSatisfy { $0.topic == .financial && $0.signal != nil }
    }

    var canClassifyQuestion: Bool {
        goal == .question && fields.isEmpty && choices.allSatisfy { $0.topic == .question && $0.intent != nil }
            && choices.compactMap(\.intent) == QuestionIntent.allCases
    }

    var canRankBalances: Bool {
        goal == .balance && fields == .counts && choices.count >= 2
            && choices.allSatisfy { $0.topic == .balance && $0.balance != nil }
    }

    /// No data from an account or an actual review is needed to verify credentials.
    static let probe = ModelPrompt(
        query: ModelQuery(
            instruction: #"Respond with exactly one JSON object: {"picks":["ready"]}. No other text."#,
            payload: "Return the JSON connection check.", maxOutputTokens: 512),
        choices: [], goal: nil, fields: [])

    private init(query: ModelQuery, choices: [Choice], goal: ModelGoal?, fields: ModelFields) {
        self.query = query
        self.choices = choices
        self.goal = goal
        self.fields = fields
    }

    /// A deterministic set of invented counts; aliases are still new for every trial.
    static func example() throws -> ModelPrompt {
        var example = try ModelPrompt(
            goal: .reconcile, fields: .allowed, refunds: 1, duplicates: 2, review: 1, incoming: 0, small: 20,
            repeatCounts: [18], totalBand: .high)
        example.isExample = true
        return example
    }

    /// The signals are already reduced to an explicit, user-approved subset.
    /// Discard local urgency order before assigning fresh aliases.
    init(signals: [FinancialSignal]) throws {
        guard !signals.isEmpty, Set(signals).count == signals.count else { throw RemoteModelError.privacy }
        let choices = signals.sorted { $0.rawValue < $1.rawValue }.map { Choice(signal: $0) }
        guard Set(choices.map(\.id)).count == choices.count else { throw RemoteModelError.privacy }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(["choices": choices])
        let instruction = """
            Rank the most useful 1 to 3 distinct financial signals for a user to review. \
            The list is alphabetical, not ranked. No amounts or dates are provided. \
            Use only the offered choices. Return ONLY a JSON object with picks, an array of exact ids \
            in priority order, for example {"picks":["ID_FROM_CHOICES"]}. No prose, tools or markup.
            """
        self.init(
            query: ModelQuery(
                instruction: instruction, payload: String(decoding: payload, as: UTF8.self), maxOutputTokens: 1024),
            choices: choices, goal: .analysis, fields: [])
    }

    init(balance signals: Set<BalanceSignal>) throws {
        guard signals.count >= 2, signals.allSatisfy({ (1...10_000).contains($0.count) }) else {
            throw RemoteModelError.privacy
        }
        let choices = signals.sorted { ($0.kind.rawValue, $0.count) < ($1.kind.rawValue, $1.count) }
            .map { Choice(balance: $0) }
        guard Set(choices.map(\.id)).count == choices.count else { throw RemoteModelError.privacy }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(["choices": choices])
        let instruction = """
            Rank 1 to 3 distinct leads for checking a balance discrepancy. Count is the number of entries \
            in a lead. Prioritize direct evidence before combinations. Choose only offered ids in priority \
            order. Return ONLY {"picks":["ID_FROM_CHOICES"]}. No prose, tools or other fields.
            """
        self.init(
            query: ModelQuery(
                instruction: instruction, payload: String(decoding: payload, as: UTF8.self), maxOutputTokens: 1024),
            choices: choices, goal: .balance, fields: .counts)
    }

    /// The same public taxonomy is offered even when a ledger has no matching records.
    /// Only a fixed vocabulary can reach this initializer, never the original sentence.
    init(sketch: QuestionSketch) throws {
        struct QuestionPayload: Encodable {
            let words: [String]
            let choices: [Choice]
        }
        let choices = QuestionIntent.allCases.map { Choice(intent: $0) }
        guard Set(choices.map(\.id)).count == choices.count else { throw RemoteModelError.privacy }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(QuestionPayload(words: sketch.words, choices: choices))
        let instruction = """
            Classify these unordered Chinese keywords as one read-only finance question. \
            Choose available for spendable funds, balance for money held, due for upcoming payments, \
            debt for outstanding debt, pending for records awaiting review. Choose unclear if ambiguous. \
            Return ONLY one JSON object {"picks":["ID_FROM_CHOICES"]} with exactly one offered id. \
            Do not answer the question, calculate, supply parameters, use tools or add prose.
            """
        self.init(
            query: ModelQuery(
                instruction: instruction, payload: String(decoding: payload, as: UTF8.self), maxOutputTokens: 512),
            choices: choices, goal: .question, fields: [])
    }

    init(
        goal: ModelGoal, fields: ModelFields, refunds: Int, duplicates: Int, review: Int, incoming: Int,
        small: Int, repeatCounts: [Int], totalBand: SpendingBand?
    ) throws {
        guard goal == .reconcile || goal == .spending, fields.valid else { throw RemoteModelError.privacy }
        var choices: [Choice] = []
        func add(_ topic: ModelTopic, _ count: Int, band: SpendingBand? = nil) {
            guard count > 0 else { return }
            let window = (topic == .small || topic == .repeated) && fields.contains(.window)
            choices.append(Choice(topic, count: count, window: window, band: band))
        }
        add(.refund, refunds)
        add(.duplicate, duplicates)
        add(.incoming, incoming)
        add(.review, review)
        add(.small, small, band: fields.contains(.band) && small >= 2 ? totalBand : nil)
        if fields.contains(.groups) {
            // Sort by the disclosed count only. Ledger groups are normally sorted by money.
            for count in repeatCounts.filter({ $0 >= 2 }).sorted(by: >).prefix(3) { add(.repeated, count) }
        }
        guard !choices.isEmpty, Set(choices.map(\.id)).count == choices.count else {
            throw RemoteModelError.privacy
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(Payload(goal: goal, choices: choices))
        let instruction = """
            You help a user decide what to review first. Rank the most useful 1 to 3 distinct choices for their goal. \
            For reconcile, prevent double counting and verify possible credits. For spending, look for repeated \
            small purchases. A repeated choice is one anonymous merchant group inside small. A band, if present, \
            is for the overall small total, not individual prices. Use only the given choices. \
            Reply ONLY with a JSON object containing picks, an array of exact ids in priority order. \
            Example format: {"picks":["ID_FROM_CHOICES"]}. No prose, tools or markup.
            """
        self.init(
            query: ModelQuery(
                instruction: instruction, payload: String(decoding: payload, as: UTF8.self), maxOutputTokens: 1024),
            choices: choices, goal: goal, fields: fields)
    }

    /// There is one legal key and the only legal values are the offered ASCII aliases.
    /// Check the canonical shape as well as decoding, so duplicate keys, escaped names,
    /// stray fields and tool invocations can never be silently accepted by Codable.
    func selected(by text: String) throws -> [Choice] {
        struct Picks: Codable { let picks: [String] }
        guard text.utf8.count <= 16 * 1024 else { throw RemoteModelError.tooLarge }
        let compact = text.utf8.filter { ![9, 10, 13, 32].contains($0) }
        guard compact.count <= 128, compact.filter({ $0 == 91 }).count == 1,
            let selection = try? JSONDecoder().decode(Picks.self, from: Data(text.utf8)),
            (1...(goal == .question ? 1 : 3)).contains(selection.picks.count),
            Set(selection.picks).count == selection.picks.count,
            let encoded = try? JSONEncoder().encode(selection), encoded.elementsEqual(compact)
        else { throw RemoteModelError.invalidReply }
        if goal == nil {
            guard selection.picks == ["ready"] else { throw RemoteModelError.invalidReply }
            return []
        }
        return try selection.picks.map { id in
            guard let choice = choices.first(where: { $0.id == id }) else { throw RemoteModelError.invalidReply }
            return choice
        }
    }
}
