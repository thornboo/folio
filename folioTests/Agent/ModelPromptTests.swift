import Foundation
import Testing

@testable import folio

struct ModelPromptTests {
    private func prompt(_ fields: ModelFields, small: Int = 14) throws -> ModelPrompt {
        try ModelPrompt(
            goal: .spending, fields: fields, refunds: 1, duplicates: 2, review: 3, incoming: 1, small: small,
            repeatCounts: small > 1 ? [2, 1, 5, 4, 2] : [], totalBand: .high)
    }

    @Test func fieldsOnlyRemoveInformationAndNeverAddPreciseAmounts() throws {
        let minimal = try prompt(.counts)
        let payload = minimal.query.payload
        #expect(!payload.contains("window") && !payload.contains("band") && !payload.contains("repeated"))
        let groups = try prompt([.counts, .groups])
        #expect(groups.choices.filter { $0.topic == .repeated }.map(\.count) == [5, 4, 2])
        #expect(!groups.query.payload.contains("window") && !groups.query.payload.contains("band"))
        let expanded = try prompt(.allowed)
        #expect(expanded.choices.count == 8)
        #expect(expanded.choices.filter { $0.band != nil }.map(\.topic) == [.small])
        #expect(expanded.choices.filter { $0.window != nil }.count == 4)
        #expect(try !prompt(.allowed, small: 1).query.payload.contains("band"))
        #expect(throws: RemoteModelError.privacy) { try prompt([]) }
        #expect(throws: RemoteModelError.privacy) { try prompt([.window, .band]) }
        #expect(throws: RemoteModelError.privacy) { try prompt(.init(rawValue: 255)) }
        #expect(SpendingBand(total: 2999) == .low && SpendingBand(total: 3000) == .medium)
        #expect(SpendingBand(total: 9999) == .medium && SpendingBand(total: 10000) == .high)
    }

    @Test func financialPayloadContainsOnlyAnonymousSignalsInPublicOrder() throws {
        let signals = FinancialSignal.allCases
        let first = try ModelPrompt(signals: signals)
        let second = try ModelPrompt(signals: signals.reversed())
        let expected = [
            "budgetAdjustment", "budgetPace", "cashGap", "livingGap", "outlookGap", "payerGap",
            "repaymentPressure", "repeatedSmall", "reserveGap",
            "spendingRise", "wishGap",
        ]
        #expect(first.goal == .analysis && first.fields.isEmpty)
        #expect(first.choices.allSatisfy { $0.topic == .financial && $0.window == nil && $0.band == nil })
        #expect(first.choices.compactMap(\.signal) == second.choices.compactMap(\.signal))
        #expect(Set(first.choices.map(\.id)).isDisjoint(with: second.choices.map(\.id)))
        let data = Data(first.query.payload.utf8)
        let payload = try JSONDecoder().decode([String: [[String: String]]].self, from: data)
        #expect(Set(payload.keys) == ["choices"])
        let rows = try #require(payload["choices"])
        #expect(rows.map { $0["signal"] } == expected)
        #expect(rows.map { $0["id"] } == first.choices.map(\.id))
        #expect(rows.allSatisfy { Set($0.keys) == ["id", "signal"] })

        let one = try ModelPrompt(signals: [.wishGap])
        #expect(one.choices.count == 1)
        #expect(one.query.instruction == first.query.instruction)
        for signal in signals where signal != .wishGap {
            #expect(!one.query.payload.contains(signal.rawValue))
        }
        #expect(try prompt(.allowed).choices.allSatisfy { $0.signal == nil })
        #expect(throws: RemoteModelError.privacy) { try ModelPrompt(signals: []) }
        #expect(throws: RemoteModelError.privacy) { try ModelPrompt(signals: [.cashGap, .cashGap]) }
        #expect(throws: RemoteModelError.privacy) {
            try ModelPrompt(
                goal: .analysis, fields: .allowed, refunds: 2, duplicates: 0, review: 0, incoming: 0,
                small: 3, repeatCounts: [], totalBand: .high)
        }
    }

    @Test func financialPicksCannotCrossRequestsInvokeToolsOrSupplyValues() throws {
        let first = try ModelPrompt(signals: [.spendingRise, .payerGap, .wishGap, .livingGap])
        let other = try ModelPrompt(signals: [.wishGap])
        let ledger = try prompt(.allowed)
        let ids = first.choices.map(\.id)
        let selected = #"{"picks":["\#(ids[2])","\#(ids[1])","\#(ids[0])"]}"#
        #expect(try first.selected(by: selected).compactMap(\.signal) == [.spendingRise, .payerGap, .livingGap])
        #expect(throws: RemoteModelError.invalidReply) { try ledger.selected(by: selected) }
        #expect(throws: RemoteModelError.invalidReply) { try other.selected(by: selected) }
        for invalid in [
            #"{"picks":["ready"]}"#, #"{"picks":["livingGap"]}"#,
            #"{"picks":["\#(ledger.choices[0].id)"]}"#, #"{"picks":["\#(other.choices[0].id)"]}"#,
            #"{"picks":["\#(ids[0])","\#(ids[0])"]}"#,
            #"{"picks":["\#(ids[0])","\#(ids[1])","\#(ids[2])","\#(ids[3])"]}"#,
            #"{"picks":["\#(ids[0])"],"amount":100}"#, #"{"picks":["\#(ids[0])"],"tool":"rule.enable"}"#,
            #"{"picks":[],"picks":["\#(ids[0])"]}"#,
        ] {
            #expect(throws: RemoteModelError.invalidReply) { try first.selected(by: invalid) }
        }
    }

    @Test func legacyGrantsCannotAuthorizeFinancialTopicsOrMixRequestPurposes() throws {
        let profile = UUID()
        let binding = UUID()
        let old = """
            {"profileID":"\(profile.uuidString)","binding":"\(binding.uuidString)","fields":15}
            """
        var permission = try JSONDecoder().decode(ModelPermission.self, from: Data(old.utf8))
        #expect(permission.fields == .allowed && permission.allowsFinancialTopics == nil)
        let finance = try ModelPrompt(signals: [.reserveGap, .spendingRise])
        let ledger = try prompt(.allowed)
        let example = try ModelPrompt.example()
        let analysis = ModelPreview.Purpose.analysis(revision: UUID(), binding: binding, analysis: UUID())
        let review = ModelPreview.Purpose.ledger(revision: UUID(), binding: binding, report: UUID())
        func allows(_ prompt: ModelPrompt, _ purpose: ModelPreview.Purpose) -> Bool {
            ModelVault.permits(prompt, for: purpose, profileID: profile, permission: permission)
        }

        #expect(allows(ledger, review))
        #expect(!allows(finance, analysis))
        permission.allowsFinancialTopics = false
        #expect(!allows(finance, analysis))
        permission.allowsFinancialTopics = true
        #expect(allows(finance, analysis))
        #expect(!allows(try ModelPrompt(signals: [.reserveGap]), analysis))
        #expect(!ModelVault.permits(finance, for: analysis, profileID: UUID(), permission: permission))
        #expect(!ModelVault.permits(finance, for: analysis, profileID: profile, permission: nil))
        #expect(!allows(finance, .analysis(revision: UUID(), binding: UUID(), analysis: UUID())))
        #expect(!allows(finance, review) && !allows(ledger, analysis))
        #expect(!allows(example, review) && !allows(example, analysis))
        #expect(!allows(.probe, review) && !allows(.probe, analysis))
        #expect(!allows(finance, .connection) && !allows(finance, .example))
        #expect(!allows(ledger, .connection) && !allows(ledger, .example))
        #expect(!allows(.probe, .example) && !allows(example, .connection))
        #expect(allows(.probe, .connection) && allows(example, .example))
    }

    @Test func aliasesAreSinglePreviewOnlyAndCannotExecuteToolsOrInjectProse() throws {
        let first = try prompt(.allowed)
        let other = try prompt(.allowed)
        let a = first.choices[0].id
        let b = first.choices[1].id
        let reply = " { \n \"picks\" : [ \"\(b)\" , \"\(a)\"] } "
        #expect(try first.selected(by: reply).map(\.id) == [b, a])
        #expect(throws: RemoteModelError.invalidReply) { try other.selected(by: reply) }
        for invalid in [
            "", "{}", "[]", "ok", "```json\n\(reply)\n```",
            #"{"picks":["ready"]}"#, #"{"picks":[true]}"#, #"{"picks":[]}"#,
            #"{"picks":["\#(a)","\#(a)"]}"#, #"{"picks":["\#(a)"],"tool":"approve"}"#,
            #"{"picks":["bad"],"picks":["\#(a)"]}"#, #"{"picks":["\#(a)"],"msg":"secret"}"#,
            #"{"picks":["\#(a)","not-offered"]}"#, #"{"picks":["\#(a)"],"url":"https://a.invalid"}"#,
        ] {
            #expect(throws: RemoteModelError.invalidReply) { try first.selected(by: invalid) }
        }
        #expect(throws: RemoteModelError.tooLarge) { try first.selected(by: String(repeating: "x", count: 16385)) }
        #expect(try ModelPrompt.probe.selected(by: #"{"picks":["ready"]}"#).isEmpty)
        #expect(throws: RemoteModelError.invalidReply) { try ModelPrompt.probe.selected(by: reply) }
    }

    @Test func balanceRankingRequiresSeparateConsentAndOnlyAcceptsFreshAliases() throws {
        let signals: Set<BalanceSignal> = [
            .init(kind: .missing, count: 1), .init(kind: .duplicate, count: 2),
            .init(kind: .amountMismatch, count: 2), .init(kind: .combination, count: 3),
        ]
        let item = try ModelPrompt(balance: signals)
        let data = Data(item.query.payload.utf8)
        let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(payload["choices"] as? [[String: Any]])
        let ids = item.choices.map(\.id)
        #expect(Set(payload.keys) == ["choices"])
        #expect(rows.allSatisfy { Set($0.keys) == ["id", "signal", "count"] })
        #expect(rows.compactMap { $0["id"] as? String } == ids)
        let labels = rows.compactMap { $0["signal"] as? String }
        #expect(labels == ["amountMismatch", "combination", "duplicate", "missing"])
        #expect(rows.compactMap { $0["count"] as? Int } == [2, 3, 2, 1])
        #expect(throws: RemoteModelError.privacy) { try ModelPrompt(balance: [.init(kind: .missing, count: 1)]) }

        let profile = UUID()
        let binding = UUID()
        let old = """
            {"profileID":"\(profile)","binding":"\(binding)","fields":15,"allowsFinancialTopics":true}
            """
        var permission = try JSONDecoder().decode(ModelPermission.self, from: Data(old.utf8))
        let use = ModelPreview.Purpose.balance(revision: UUID(), binding: binding)
        func allows(_ prompt: ModelPrompt, _ purpose: ModelPreview.Purpose) -> Bool {
            ModelVault.permits(prompt, for: purpose, profileID: profile, permission: permission)
        }
        #expect(!allows(item, use))
        permission.allowsBalanceTopics = true
        #expect(allows(item, use))
        #expect(!allows(item, .balance(revision: UUID(), binding: UUID())))
        #expect(!allows(item, .ledger(revision: UUID(), binding: binding, report: UUID())))
        #expect(!allows(item, .analysis(revision: UUID(), binding: binding, analysis: UUID())))
        #expect(!allows(try prompt(.counts), use))
        let reply = #"{"picks":["\#(ids[3])","\#(ids[0])","\#(ids[2])"]}"#
        #expect(try item.selected(by: reply).compactMap(\.balance?.kind) == [.missing, .amountMismatch, .duplicate])
        let other = try ModelPrompt(balance: signals)
        #expect(throws: RemoteModelError.invalidReply) { try other.selected(by: reply) }
        for invalid in [
            #"{"picks":["missing"]}"#, #"{"picks":["\#(ids[0])","\#(ids[0])"]}"#,
            #"{"picks":["\#(ids[0])"],"tool":"adjust"}"#,
        ] {
            #expect(throws: RemoteModelError.invalidReply) { try item.selected(by: invalid) }
        }
    }

    @Test func onlyClosedKeywordsAndTheCompleteReadOnlyTaxonomyAreEncoded() throws {
        let sketch = try #require(QuestionSketch("2026年1月张三的工资卡尾号 7654 在云朵咖啡消费超过 123.45 元几笔？"))
        let first = try ModelPrompt(sketch: sketch)
        let other = try ModelPrompt(sketch: #require(QuestionSketch("昨天支出多少？")))
        #expect(first.canClassifyQuestion && !first.canRankSignals && first.fields.isEmpty)
        #expect(first.choices.allSatisfy { $0.topic == .question && $0.signal == nil })
        #expect(first.choices.compactMap(\.intent) == QuestionIntent.allCases)
        #expect(Set(first.choices.map(\.id)).isDisjoint(with: other.choices.map(\.id)))
        #expect(first.query.instruction == other.query.instruction)
        for item in [first, other] {
            let data = Data(item.query.payload.utf8)
            let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(Set(payload.keys) == ["words", "choices"])
            #expect(payload["words"] as? [String] == ["支出"])
            let rows = try #require(payload["choices"] as? [[String: String]])
            #expect(rows.map { $0["id"] } == item.choices.map(\.id))
            #expect(rows.map { $0["intent"] } == QuestionIntent.allCases.map(\.rawValue))
            #expect(rows.allSatisfy { Set($0.keys) == ["id", "intent"] })
        }
        #expect(throws: RemoteModelError.privacy) {
            try ModelPrompt(
                goal: .question, fields: .allowed, refunds: 2, duplicates: 0, review: 0, incoming: 0,
                small: 3, repeatCounts: [], totalBand: .high)
        }
    }

    @Test func questionsRequireExactlyOneFreshAliasAndCannotSupplyAnAnswerOrAction() throws {
        let sketch = try #require(QuestionSketch("最近咖啡花了多少？"))
        let first = try ModelPrompt(sketch: sketch)
        let other = try ModelPrompt(sketch: sketch)
        let review = try prompt(.allowed)
        let analysis = try ModelPrompt(signals: [.cashGap, .payerGap])
        let id = try #require(first.choices.first { $0.intent == .expenses }?.id)
        let unclear = try #require(first.choices.first { $0.intent == .unclear }?.id)
        let reply = #"{"picks":["\#(id)"]}"#
        #expect(try first.selected(by: reply).first?.intent == .expenses)
        #expect(try first.selected(by: #"{"picks":["\#(unclear)"]}"#).first?.intent == .unclear)
        for item in [other, review, analysis, .probe, try ModelPrompt.example()] {
            #expect(throws: RemoteModelError.invalidReply) { try item.selected(by: reply) }
        }
        for invalid in [
            #"{"picks":[]}"#, #"{"picks":["expenses"]}"#, #"{"picks":["ready"]}"#,
            #"{"picks":["\#(id)","\#(unclear)"]}"#, #"{"picks":["\#(id)","\#(id)"]}"#,
            #"{"picks":["\#(id)"],"picks":["\#(unclear)"]}"#,
            #"{"picks":["\#(id)"],"tool":"confirm"}"#, #"{"picks":["\#(id)"],"amount":18}"#,
            #"{"picks":["\#(id)"],"period":"yesterday"}"#, reply + "OK",
            #"{"picks":["\#(review.choices[0].id)"]}"#, #"{"picks":["\#(analysis.choices[0].id)"]}"#,
        ] {
            #expect(throws: RemoteModelError.invalidReply) { try first.selected(by: invalid) }
        }
    }

    @Test func keywordConsentIsIndependentOfEveryPriorGrantAndRequestPurpose() throws {
        let profile = UUID()
        let binding = UUID()
        let old = """
            {"profileID":"\(profile)","binding":"\(binding)","fields":15,"allowsFinancialTopics":true}
            """
        var permission = try JSONDecoder().decode(ModelPermission.self, from: Data(old.utf8))
        let question = try ModelPrompt(sketch: #require(QuestionSketch("上个月收入多少？")))
        let key = FinancialAnalysis.Key(revision: UUID(), day: "2026-01-01", limitFen: 3000)
        let purpose = ModelPreview.Purpose.question(key: key, binding: binding)
        let review = ModelPreview.Purpose.ledger(revision: key.revision, binding: binding, report: UUID())
        let ranking = ModelPreview.Purpose.analysis(revision: key.revision, binding: binding, analysis: UUID())
        let financial = try ModelPrompt(signals: [.livingGap, .wishGap])
        func allows(_ prompt: ModelPrompt, _ use: ModelPreview.Purpose) -> Bool {
            ModelVault.permits(prompt, for: use, profileID: profile, permission: permission)
        }

        #expect(permission.allowsQuestionTopics == nil)
        #expect(!allows(question, purpose) && allows(financial, ranking))
        permission.allowsQuestionTopics = false
        #expect(!allows(question, purpose))
        permission.allowsQuestionTopics = true
        #expect(allows(question, purpose) && allows(financial, ranking))
        for other in [review, ranking, .example, .connection] { #expect(!allows(question, other)) }
        for other in [financial, try prompt(.allowed), try ModelPrompt.example(), .probe] {
            #expect(!allows(other, purpose))
        }
        permission.allowsFinancialTopics = false
        #expect(allows(question, purpose) && !allows(financial, ranking))
        #expect(!allows(question, .question(key: key, binding: UUID())))
        #expect(!ModelVault.permits(question, for: purpose, profileID: UUID(), permission: permission))
        #expect(!ModelVault.permits(question, for: purpose, profileID: profile, permission: nil))
    }
}
