import Foundation
import GRDB
import Testing

@testable import folio

@MainActor
struct AgentPracticeTest {
    let demo: AgentDemo
    let ledger: LedgerSession
    let decisions = AgentDecisionSession()

    init() async throws {
        let demo = try await AgentDemo.practice()
        self.demo = demo
        let preferences = try #require(UserDefaults(suiteName: UUID().uuidString))
        ledger = LedgerSession(practice: demo, preferences: preferences)
        await ledger.load()
        try await decisions.load(from: ledger)
    }

    var book: AgentActionBook {
        get throws { try #require(decisions.book) }
    }

    var suggestions: [AgentChange] {
        get throws {
            let data = try book
            return data.expenses.compactMap { item in
                guard let target = data.suggestion(for: item) else { return nil }
                return .classify(transaction: item.id, category: target.id)
            }
        }
    }

    func action(_ kind: AgentEffect) throws -> AgentChange {
        let data = try book
        return try #require(data.review.first { (try? data.difference(for: $0).kind) == kind })
    }

    func preview(_ changes: [AgentChange]) async throws -> AgentPlan {
        try await decisions.prepare(changes, in: ledger)
        return try #require(decisions.preview)
    }

    @discardableResult
    func apply(_ changes: [AgentChange]) async throws -> AgentPlan {
        let plan = try await preview(changes)
        try await confirm(plan)
        return plan
    }

    func confirm(_ plan: AgentPlan) async throws {
        try await decisions.confirm(plan.id, in: ledger)
        try await decisions.load(from: ledger)
    }

    @discardableResult
    func undo(_ requests: [String]) async throws -> AgentPlan {
        try decisions.prepareUndo(requests, in: ledger)
        let plan = try #require(decisions.preview)
        try await confirm(plan)
        return plan
    }

    func database<T: Sendable>(_ action: @Sendable (Database) throws -> T) async throws -> T {
        let connection = try DatabaseQueue(path: demo.file.path)
        defer { try? connection.close() }
        return try await connection.write(action)
    }
}

private actor ProposalSpy: AgentModel {
    private(set) var calls = [AgentCall]()
    private(set) var facts = [AgentTurn.Observation]()
    var replay = false
    func replayNext() { replay = true }

    func next(_ turn: AgentTurn) async throws -> AgentReply {
        if replay, let old = calls.first { return .request(old) }
        guard turn.offers.count == 1, let call = turn.offers.first else { throw AgentFailure.invalidRequest }
        calls.append(call)
        facts += turn.observations
        return .request(call)
    }
}

@MainActor
struct AgentDecisionTests {
    @Test func allThreeActionsAndTheirCorrectionsRunOnActualSyntheticStatements() async throws {
        let fixture = try await AgentPracticeTest()
        defer { fixture.ledger.lock() }
        let original = try fixture.book
        #expect(original.snapshot.entries.count == 5 && original.snapshot.cashFen == 504_000)
        #expect(original.snapshot.todayExpenseFen == 6_000 && original.snapshot.imports.pending.count == 4)
        #expect(original.review.count == 2 && original.history.isEmpty)
        let suggestions = try fixture.suggestions
        #expect(suggestions.count == 2)
        let batch = try await fixture.preview(suggestions)
        #expect(batch.changes.count == 2 && batch.kind == .classify)
        #expect(Set(batch.changes.compactMap(\.category?.path)) == ["餐饮 / 正餐", "购物 / 日用"])
        let before = try await fixture.ledger.actionBook()
        #expect(before.history.isEmpty && before.snapshot.cashFen == 504_000)
        try await fixture.confirm(batch)
        let classified = try fixture.book
        #expect(classified.history.count == 2 && classified.snapshot.cashFen == 504_000)
        for change in batch.changes {
            let entry = try #require(classified.snapshot.entries.first { $0.id == change.entry.id })
            #expect(entry.category == change.category?.path && entry.classification?.locked == true)
        }

        let link = try await fixture.apply([fixture.action(.link)])
        let paired = try fixture.book
        let transaction = link.changes[0].entry.id
        #expect(paired.snapshot.imports.linked[transaction]?.count == 2)
        #expect(paired.snapshot.entries.count == 5 && paired.snapshot.cashFen == 504_000)
        #expect(paired.snapshot.todayExpenseFen == 6_000 && paired.snapshot.imports.pending.count == 3)
        let refund = try await fixture.apply([fixture.action(.refund)])
        let credited = try fixture.book
        #expect(credited.snapshot.cashFen == 504_850 && credited.snapshot.todayExpenseFen == 5_150)
        #expect(credited.snapshot.imports.pending.count == 2 && credited.history.count == 4)
        let meal = try #require(credited.snapshot.entries.first { $0.id == refund.changes[0].entry.id })
        #expect(meal.amountFen - meal.refundedFen == 2_000)
        #expect(meal.primaryCategory == "餐饮" && meal.category == "餐饮 / 正餐")
        #expect(meal.symbol == "fork.knife" && meal.categoryStyle.symbol == "fork.knife")
        #expect(credited.review.isEmpty)
        await #expect(throws: AgentFailure.stale) { try await fixture.decisions.confirm(refund.id, in: fixture.ledger) }

        try await fixture.undo(refund.steps.requests.map(\.uuidString))
        let reversed = try fixture.book
        #expect(reversed.snapshot.cashFen == 504_000 && reversed.snapshot.todayExpenseFen == 6_000)
        #expect(reversed.snapshot.imports.pending.count == 3)
        #expect(reversed.snapshot.entries.contains { $0.kind == .refund && $0.isReversed })
        #expect(!reversed.snapshot.entries.contains { $0.kind == .expense && $0.isReversed })
        #expect(throws: AgentFailure.stale) {
            try fixture.decisions.prepareUndo(batch.steps.requests.map(\.uuidString), in: fixture.ledger)
        }
        try await fixture.undo(link.steps.requests.map(\.uuidString))
        let unpaired = try fixture.book
        #expect(unpaired.snapshot.imports.linked[transaction]?.count == 1)
        #expect(unpaired.snapshot.imports.pending.count == 4 && unpaired.snapshot.cashFen == 504_000)
        try await fixture.undo(batch.steps.requests.map(\.uuidString))
        let reset = try fixture.book
        #expect(reset.history.count == 4 && reset.history.allSatisfy(\.undone))
        #expect(reset.snapshot.cashFen == 504_000 && reset.snapshot.todayExpenseFen == 6_000)
        for old in original.snapshot.entries {
            #expect(reset.snapshot.entries.first { $0.id == old.id }?.classification == old.classification)
        }
        #expect(throws: AgentFailure.stale) {
            try fixture.decisions.prepareUndo(batch.steps.requests.map(\.uuidString), in: fixture.ledger)
        }
    }

    @Test func aPartialUndoHonorsTheRemainingSourceDependency() async throws {
        let fixture = try await AgentPracticeTest()
        defer { fixture.ledger.lock() }
        let batch = try await fixture.apply(fixture.suggestions)
        let link = try await fixture.apply([fixture.action(.link)])
        let book = try fixture.book
        let receipts = book.history.filter { $0.groupID == batch.id.uuidString }
        let linked = try #require(receipts.first { $0.transactionID == link.changes[0].entry.id })
        let independent = try #require(receipts.first { $0.id != linked.id })
        #expect(throws: AgentFailure.stale) {
            try fixture.decisions.prepareUndo([independent.id, linked.id], in: fixture.ledger)
        }
        try await fixture.undo([independent.id])
        let partial = try fixture.book
        #expect(partial.history.filter(\.undone).map(\.id) == [independent.id])
        #expect(partial.original(for: independent)?.category == independent.priorPath)
        #expect(partial.original(for: linked)?.category == linked.categoryPath)
        #expect(throws: AgentFailure.stale) {
            try fixture.decisions.prepareUndo([linked.id], in: fixture.ledger)
        }
        try await fixture.undo(link.steps.requests.map(\.uuidString))
        try await fixture.undo([linked.id])
        let restored = try fixture.book
        #expect(restored.history.count == 3 && restored.history.allSatisfy(\.undone))
        #expect(restored.snapshot.cashFen == 504_000 && restored.snapshot.todayExpenseFen == 6_000)
    }

    @Test func livingCostsUseTheParentCategoryAndOnlyTheUnrefundedAmount() async throws {
        let fixture = try await AgentPracticeTest()
        defer { fixture.ledger.lock() }
        try await fixture.ledger.save { store in
            try await store.savePlanning(.init(dailyFloorFen: 5_000))
        }
        try await fixture.decisions.load(from: fixture.ledger)
        let initial = try fixture.book.snapshot.plan
        // The coffee and bus already cover ¥20 of a ¥50 daily allowance.
        #expect(initial.livingCostFen == 148_000)
        let batch = try await fixture.apply(fixture.suggestions)
        let classified = try fixture.book.snapshot.plan
        #expect(classified.livingCostFen == 145_150)
        #expect(classified.projection?.availableToAllocateFen == 358_850)
        let refund = try await fixture.apply([fixture.action(.refund)])
        let credited = try fixture.book.snapshot.plan
        #expect(credited.livingCostFen == 146_000)
        // Returning ¥8.50 to cash also restores ¥8.50 of essential spending room.
        #expect(credited.projection?.availableToAllocateFen == 358_850)
        try await fixture.undo(refund.steps.requests.map(\.uuidString))
        #expect(try fixture.book.snapshot.plan.livingCostFen == 145_150)
        try await fixture.undo(batch.steps.requests.map(\.uuidString))
        let restored = try fixture.book.snapshot.plan
        #expect(restored.livingCostFen == initial.livingCostFen)
        #expect(restored.projection?.availableToAllocateFen == initial.projection?.availableToAllocateFen)
    }

    @Test nonisolated func aCreditPurchaseCannotBeRefundedToCashThroughAProposal() async throws {
        try await AgentTestLedger.withLedger { store, _ in
            let bank = try #require(try await store.snapshot().accounts.first?.id)
            let credit = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 10,
                payFromID: bank, date: CreditCycle.date("2025-01-01"))
            let lines = [AgentTestLedger.lunch, AgentTestLedger.refund].map {
                $0.replacingOccurrences(of: "工资卡", with: "花呗")
            }
            try await AgentTestLedger.load(lines, into: store)
            let snapshot = try await store.snapshot()
            let purchase = try #require(snapshot.entries.first { $0.kind == .expense })
            let refund = try #require(snapshot.imports.pending.first { $0.line.kind == .refund })
            #expect(purchase.draft.accountID == credit)
            let book = AgentActionBook(snapshot: snapshot, binding: UUID(), history: [])
            #expect(book.review.isEmpty)
            await #expect(throws: AgentFailure.stale) {
                try await AgentCoordinator.propose([.refund(event: refund.id, transaction: purchase.id)], in: book)
            }
            let after = try await store.snapshot()
            #expect(after.cashFen == 500_000 && after.creditDebtFen == 2850)
            #expect(after.entries.count == 1 && after.imports.pending.count == 1)
        }
    }

    @Test func proposalAliasesCannotApproveReplayOrUndo() async throws {
        let fixture = try await AgentPracticeTest()
        defer { fixture.ledger.lock() }
        let spy = ProposalSpy()
        let flow = fixture.decisions
        let ledger = fixture.ledger
        let selected = try fixture.suggestions
        try await flow.prepare(selected, in: ledger, using: spy)
        let draft = try #require(flow.preview)
        flow.cancelPreview()
        await #expect(throws: AgentFailure.stale) { try await flow.confirm(draft.id, in: ledger) }
        try await flow.prepare([fixture.action(.link)], in: ledger, using: spy)
        let old = try #require(flow.preview)
        try await flow.prepare([fixture.action(.refund)], in: ledger, using: spy)
        await #expect(throws: AgentFailure.stale) { try await flow.confirm(old.id, in: ledger) }
        let calls = await spy.calls
        #expect(calls.map(\.tool) == [.proposeCategory, .proposeReview, .proposeReview])
        #expect(Set(calls.map(\.alias)).count == 3)
        #expect(await spy.facts == [.categorySelection(count: 2), .finding(.link), .finding(.refund)])
        await spy.replayNext()
        await #expect(throws: AgentFailure.invalidRequest) {
            try await flow.prepare(selected, in: ledger, using: spy)
        }
        #expect(flow.preview == nil)
        let untouched = try await ledger.actionBook()
        #expect(untouched.history.isEmpty && untouched.snapshot.cashFen == 504_000)
        await #expect(throws: AgentFailure.invalidRequest) {
            try await flow.prepare(selected + selected, in: ledger)
        }
        await #expect(throws: AgentFailure.invalidRequest) {
            try await flow.prepare(Array(repeating: selected[0], count: 21), in: ledger)
        }
        await #expect(throws: AgentFailure.invalidRequest) {
            try await flow.prepare(untouched.review, in: ledger)
        }
        let approved = try await fixture.apply(selected)
        let history = try fixture.book
        await #expect(throws: AgentFailure.invalidRequest) {
            try await AgentCoordinator.propose([.undo(request: approved.steps.requests[0].uuidString)], in: history)
        }
    }
}
