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
