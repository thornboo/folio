import Foundation

/// A rule always starts with an observed merchant and the account actually charged.
/// The import alias is already hashed. It is never reconstructed or sent to a service.
struct RuleSource: Sendable, Equatable, Identifiable {
    let accountID: String
    let accountName: String
    let provider: StatementSource
    let scope: String
    let merchant: String

    var id: String { Self.key(accountID, provider, scope, merchant) }

    static func key(_ account: String, _ provider: StatementSource, _ scope: String, _ merchant: String) -> String {
        StatementValues.digest([account, provider.rawValue, scope, merchant])
    }

    var scopeLabel: String {
        scope == StatementValues.digest([""]) ? "默认账号" : "账号标识 " + scope.prefix(8).uppercased()
    }

    static func identified(_ merchant: String, provider: StatementSource) -> Bool {
        !merchant.isEmpty && merchant != provider.name && !merchant.contains(where: { "*＊•●…".contains($0) })
            && merchant.count < 80
            && merchant == StatementValues.display(merchant)
    }

    static func observed(_ entry: LedgerEntry, in inbox: ImportInbox) -> RuleSource? {
        guard entry.kind == .expense, entry.splitID == nil, !entry.isReversed, !entry.historical,
            let events = inbox.linked[entry.id],
            let event = events.first(where: \.createdEntry), event.hasActiveEntry, !event.undone,
            event.state == "accepted", event.accountID == entry.draft.accountID, event.conflictsWith == nil,
            event.reason == nil, event.line.kind.ordinary == .expense, event.line.direction == .outgoing,
            event.line.externalID != nil, !event.line.dateOnly, event.line.amountFen == entry.amountFen,
            event.line.identifiedMerchant, identified(event.line.merchant, provider: event.source)
        else { return nil }
        return RuleSource(
            accountID: entry.draft.accountID, accountName: entry.accountName, provider: event.source,
            scope: event.scope, merchant: event.line.merchant)
    }
}

struct RuleDraft: Equatable, Sendable {
    let source: RuleSource
    let category: LedgerCategory
    let singleFen: Int64
    let monthlyFen: Int64
    let days: Int

    var valid: Bool {
        singleFen > 0 && monthlyFen >= singleFen && (1...365).contains(days)
    }
}

struct RuleVersion: Identifiable, Sendable, Equatable {
    let id: String
    let ruleID: String
    let revision: Int
    let binding: String
    let source: RuleSource
    let category: LedgerCategory
    let singleFen: Int64
    let monthlyFen: Int64
    let granted: Int64
    let expires: Int64
    let revoked: Int64?
    let usedFen: Int64
    let available: Bool

    enum Status: String {
        case active = "已启用"
        case paused = "已停用"
        case expired = "已到期"
        case unbound = "需重新授权"
        case unavailable = "账户或分类不可用"
        case clock = "请核对设备时间"
    }

    func status(at time: Int64, binding: UUID, trusted: Bool) -> Status {
        if revoked != nil { return .paused }
        if self.binding != binding.uuidString { return .unbound }
        if !available { return .unavailable }
        if !trusted || time < granted { return .clock }
        return time < expires ? .active : .expired
    }

    static func cycle(at time: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(time))
        let day = BusinessDay.local(date, timeZone: TimeZone(secondsFromGMT: 8 * 3600) ?? .gmt)
        return String(day.prefix(7)) + "-01"
    }
}

struct RuleScope: Sendable, Equatable {
    let revision: UUID
    let binding: UUID
    let session: UUID
}

/// Informational only. The import transaction repeats every check against the live ledger.
struct ImportRuleNotice: Sendable, Equatable {
    let grantID: String
    let category: LedgerCategory
    let cycle: String
    let exclusion: String?
    var applies: Bool { exclusion == nil }
}

struct RuleBook: Sendable {
    let scope: RuleScope
    let versions: [RuleVersion]
    let categories: [LedgerCategory]
    let sources: [RuleSource]
    let now: Int64
    let trusted: Bool
    private let examples: [String: [LedgerEntry]]

    init(snapshot: LedgerSnapshot, scope: RuleScope, versions: [RuleVersion], now: Int64, trusted: Bool) {
        self.init(snapshot: snapshot, scope: scope, versions: versions, now: now, trusted: trusted, choiceIDs: nil)
    }

    /// A foreground refresh only needs merchants backed by a current choice.
    /// The restricted book never leaves this method or reaches a rule preview.
    static func suggestions(
        in snapshot: LedgerSnapshot, scope: RuleScope, versions: [RuleVersion], now: Int64,
        choices: CategoryChoice.History, preferencesID: UUID
    ) -> [RuleSuggestion] {
        guard choices.selections.count >= RuleSuggestion.minimum else { return [] }
        let book = RuleBook(
            snapshot: snapshot, scope: scope, versions: versions, now: now, trusted: true,
            choiceIDs: Set(choices.selections.keys.map(\.transactionID)))
        return book.suggestions(from: choices, preferencesID: preferencesID)
    }

    private init(
        snapshot: LedgerSnapshot, scope: RuleScope, versions: [RuleVersion], now: Int64,
        trusted: Bool, choiceIDs: Set<String>?
    ) {
        self.scope = scope
        self.versions = versions
        self.categories = snapshot.expenseCategories
        self.now = now
        self.trusted = trusted
        var collected: [RuleSource] = []
        var examples = [String: [LedgerEntry]]()
        let accounts = Set(snapshot.accounts.map(\.id) + snapshot.creditAccounts.map(\.id))
        for entry in snapshot.entries {
            guard choiceIDs?.contains(entry.id) != false, accounts.contains(entry.draft.accountID),
                let source = RuleSource.observed(entry, in: snapshot.imports)
            else { continue }
            let key = source.id
            if examples[key] == nil { collected.append(source) }
            examples[key, default: []].append(entry)
        }
        // A previously confirmed scope remains editable after its original import is undone.
        for version in versions
        where choiceIDs == nil && accounts.contains(version.source.accountID) && examples[version.source.id] == nil {
            collected.append(version.source)
        }
        self.sources = collected
        self.examples = examples
    }

    func status(_ rule: RuleVersion) -> RuleVersion.Status {
        rule.status(at: now, binding: scope.binding, trusted: trusted)
    }

    func examples(for source: RuleSource) -> [LedgerEntry] {
        examples[source.id] ?? []
    }

    func preview(_ draft: RuleDraft, suggestion: RuleSuggestion? = nil) throws -> RulePreview {
        guard trusted, draft.valid, sources.contains(where: { $0.id == draft.source.id && $0 == draft.source }),
            categories.contains(draft.category)
        else { throw AgentFailure.invalidRequest }
        let prior = versions.first { $0.source.id == draft.source.id }
        if let suggestion {
            guard suggestion.scope == scope, suggestion.source == draft.source, prior == nil else {
                throw AgentFailure.stale
            }
        }
        let items = examples[draft.source.id] ?? []
        var remaining = max(0, draft.monthlyFen - (prior?.usedFen ?? 0))
        // A counterfactual, oldest first. Never enqueue or change a historical transaction.
        let samples = items.reversed().map { entry -> RulePreview.Sample in
            let exclusion: String?
            if entry.classification?.locked != false {
                exclusion = "手动选择已锁定"
            } else if entry.classification?.categoryID != nil {
                exclusion = "已有分类"
            } else if entry.amountFen > draft.singleFen {
                exclusion = "超过单笔上限"
            } else if entry.amountFen > remaining {
                exclusion = "超过本月可用额度"
            } else {
                remaining -= entry.amountFen
                exclusion = nil
            }
            return .init(entry: entry, exclusion: exclusion)
        }
        return RulePreview(
            scope: scope, draft: draft, previous: prior, preparedAt: now,
            samples: samples.reversed(), suggestion: suggestion)
    }
}

struct RulePreview: Identifiable, Sendable {
    struct Sample: Identifiable, Sendable {
        let entry: LedgerEntry
        let exclusion: String?
        var id: String { entry.id }
    }

    let id = UUID()
    let scope: RuleScope
    let draft: RuleDraft
    let previous: RuleVersion?
    let preparedAt: Int64
    let samples: [Sample]
    let suggestion: RuleSuggestion?
    let deadline = ContinuousClock.now.advanced(by: .seconds(300))
    var expires: Int64 { preparedAt + Int64(draft.days) * 86_400 }
    var usedFen: Int64 { previous?.usedFen ?? 0 }
    var remainingFen: Int64 { max(0, draft.monthlyFen - usedFen) }
    var hits: Int { samples.count { $0.exclusion == nil } }

    fileprivate init(
        scope: RuleScope, draft: RuleDraft, previous: RuleVersion?, preparedAt: Int64, samples: [Sample],
        suggestion: RuleSuggestion?
    ) {
        self.scope = scope
        self.draft = draft
        self.previous = previous
        self.preparedAt = preparedAt
        self.samples = samples
        self.suggestion = suggestion
    }
}
