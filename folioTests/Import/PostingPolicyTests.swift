import Foundation
import Testing

@testable import folio

@MainActor struct PostingPolicyTests {
    @Test func onlyExplicitDeviceBoundConsentSurvivesRelaunch() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let book = try await f.ledger.postingBook()
        let account = try #require(book.accounts.first { $0.name == "工资卡" })
        let draft = PostingDraft(
            provider: .wechat, accountID: account.id, merchant: nil, input: .both,
            singleFen: 5000, dailyFen: 15000, monthlyFen: 150000, days: nil)
        #expect(book.rules.isEmpty)
        try await f.ledger.enablePosting(draft, in: book)
        await #expect(throws: ImportError.stale) { try await f.ledger.enablePosting(draft, in: book) }

        let other = LedgerSession(file: f.file)
        await other.load()
        let loaded = try await other.postingBook()
        let rule = try #require(loaded.rules.first)
        #expect(rule.expires == nil && loaded.status(rule) == .active)
        #expect(!rule.accepts(received: rule.granted, photos: true, now: rule.granted + 3))
        // Revoking a grant remains available while the ledger is busy.
        try await other.withRulePermission(loaded.scope) { store, permit in
            other.postingPermit = permit
            try await other.pausePosting(rule, in: loaded)
            #expect(throws: AgentFailure.self) { try permit.consume(on: store.queue) }
        }
        let paused = try await other.postingBook()
        #expect(paused.status(try #require(paused.rules.first)) == .paused)
        try await other.enablePosting(draft, in: paused)
        await other.lock().value

        // Restore invalidates this same marker before switching the ledger.
        try AgentWorkspace.invalidate(beside: f.file)
        await f.ledger.lock().value
        await f.ledger.load()
        let restored = try await f.ledger.postingBook()
        #expect(restored.rules.isEmpty && restored.scope.binding != book.scope.binding)
    }
}
