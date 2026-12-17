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
            "cashGap", "livingGap", "payerGap", "repeatedSmall", "reserveGap", "spendingRise", "wishGap",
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
}
