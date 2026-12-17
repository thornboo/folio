import Foundation
import Testing

@testable import folio

@MainActor
struct AgentFocusTests {
    private func report(_ fixture: AgentPracticeTest) async throws -> AgentReport {
        let book = try fixture.book
        let ledger = fixture.ledger
        let workspace = try ledger.reviewWorkspace(for: book.snapshot.revision)
        await ledger.agent.run(.ledger(book.snapshot, workspace, includingHistory: true), limitFen: 3000)
        guard case .ready(_, let report) = ledger.agent.state else { throw AgentFailure.stale }
        return report
    }

    @Test func eachTopicOnlyOffersItsOwnEvidenceAndNoAutomaticWrite() async throws {
        let fixture = try await AgentPracticeTest()
        defer { fixture.ledger.lock() }
        let book = try fixture.book
        let report = try await report(fixture)
        let prompt = try AgentCoordinator.reviewPrompt(report, goal: .reconcile, fields: .counts)
        let routes = try report.focuses(for: prompt, revision: book.snapshot.revision, binding: book.binding)
        let refund = try fixture.action(.refund)
        let link = try fixture.action(.link)
        #expect(routes.count == prompt.choices.count)
        for choice in prompt.choices {
            let focus = try #require(routes[choice.id])
            #expect(focus.allows([link]) == (choice.topic == .duplicate))
            #expect(focus.allows([refund]) == (choice.topic == .refund))
            #expect(!focus.allows([link, refund]))
            #expect(!focus.allows([.undo(request: "unrelated")]))
            if choice.topic == .review {
                guard case .evidence(let items) = focus.selection else { throw AgentFailure.stale }
                #expect(items.count == 2 && focus.single == nil)
                #expect(items.allSatisfy { $0.proposal == nil })
            }
            if choice.topic == .small {
                #expect(focus.expenseIDs == Set(report.small.entries.map(\.id)))
                #expect(focus.allows(try fixture.suggestions))
                #expect(!focus.allows([.classify(transaction: "another", category: "food")]))
            }
        }
        #expect(try await fixture.ledger.actionBook().history.isEmpty)
    }

    @Test func currentFocusRejectsAnotherRowAndARebuiltReportVoidsTheConfirmation() async throws {
        let fixture = try await AgentPracticeTest()
        defer { fixture.ledger.lock() }
        let book = try fixture.book
        let ledger = fixture.ledger
        let first = try await report(fixture)
        let refund = try fixture.action(.refund)
        let matching = first.findings.filter { $0.proposal == refund }
        let focus = AgentFocus(
            revision: book.snapshot.revision, binding: book.binding, reportID: first.reviewID,
            selection: .evidence(matching), alias: nil)
        let decisions = fixture.decisions
        await #expect(throws: AgentFailure.stale) {
            try await decisions.prepare([fixture.action(.link)], in: ledger, focus: focus)
        }
        try await decisions.prepare([refund], in: ledger, focus: focus)
        let plan = try #require(decisions.preview)
        let second = try await report(fixture)
        #expect(first.reviewID != second.reviewID)
        await #expect(throws: AgentFailure.stale) { try await decisions.confirm(plan.id, in: ledger) }
        #expect(try await ledger.actionBook().history.isEmpty)
        #expect(try await ledger.actionBook().snapshot.cashFen == 504_000)
    }

    @Test nonisolated func twoMerchantsWithEqualCountsRemainDistinctWhenRankedInReverse() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let rows = ["甲小店", "乙小店", "甲小店", "乙小店"].enumerated().map { i, shop in
                "2025-01-02 11:00:0\(i),\(shop),支出,\(i + 1).00,工资卡,成功,SHOP-\(i)"
            }
            try await AgentTestLedger.load(rows, into: store)
            let snapshot = try await store.snapshot(on: #require(CreditCycle.date("2025-01-02")))
            let small = try AgentReadTools(snapshot: snapshot).smallSpending(limitFen: 3000)
            let report = AgentReport(
                batches: [], findings: [], sharedExpenses: [], small: small, projection: nil, reused: 0)
            let prompt = try AgentCoordinator.reviewPrompt(report, goal: .spending, fields: [.counts, .groups])
            let routes = try report.focuses(for: prompt, revision: snapshot.revision, binding: UUID())
            let groups = prompt.choices.filter { $0.topic == .repeated }
            try #require(groups.count == 2)
            let reply = #"{"picks":["\#(groups[1].id)","\#(groups[0].id)"]}"#
            let choices = try prompt.selected(by: reply)
            let selected = try choices.map { try #require(routes[$0.id]?.expenseIDs) }
            #expect(selected[0] == Set(small.groups[1].entries.map(\.id)))
            #expect(selected[1] == Set(small.groups[0].entries.map(\.id)))
            #expect(selected[0].isDisjoint(with: selected[1]))
            for text in ["甲小店", "乙小店", "SHOP-", "工资卡"] + snapshot.entries.map(\.id) {
                #expect(!prompt.query.payload.contains(text))
            }
        }
    }
}
