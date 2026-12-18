import Foundation
import GRDB
import Testing

@testable import folio

private actor TraceModel: AgentModel {
    private(set) var calls = [AgentCall]()
    private(set) var observed = [AgentTurn.Observation]()

    func next(_ turn: AgentTurn) async throws -> AgentReply {
        guard let call = turn.offers.last else {
            observed += turn.observations
            return .finish
        }
        calls.append(call)
        return .request(call)
    }
}

private struct BadModel: AgentModel {
    let reply: AgentReply
    func next(_ turn: AgentTurn) async throws -> AgentReply { reply }
}

private actor ReplayingModel: AgentModel {
    var first: AgentCall?

    func next(_ turn: AgentTurn) async throws -> AgentReply {
        if let first { return .request(first) }
        guard let call = turn.offers.first else { return .finish }
        first = call
        return .request(call)
    }
}

struct AgentCoordinatorTests {
    @Test func fundingUsesOneReadWithNoPersonalDetailsOrWriteTools() async throws {
        let snapshot = try await AgentDemo.snapshot()
        let spy = TraceModel()
        let basis = try await AgentCoordinator.funding(in: snapshot, using: spy)
        let call = try #require(await spy.calls.first)
        #expect(await spy.calls == [call] && call.tool == .funding)
        #expect(await spy.observed == [.planned])
        #expect(
            basis.revision == snapshot.revision
                && basis.forecast.discretionaryFen == snapshot.plan.projection?.discretionaryFen)
        for bad in [AgentReply.finish, .request(call), .request(AgentCall(.proposeCategory, alias: call.alias))] {
            await #expect(throws: AgentFailure.invalidRequest) {
                try await AgentCoordinator.funding(in: snapshot, using: BadModel(reply: bad))
            }
        }
        await #expect(throws: AgentFailure.invalidRequest) {
            try await AgentCoordinator.funding(in: snapshot, using: ReplayingModel())
        }
    }

    @Test func questionsOfferOnlyOneReadAndNeverReturnTheAnswerToTheModel() async throws {
        let snapshot = try await AgentDemo.snapshot()
        let spy = TraceModel()
        let reply = try await AgentCoordinator.answer("最近30天的小额消费", in: snapshot, using: spy)
        let call = try #require(await spy.calls.first)
        #expect(await spy.calls == [call] && call.tool == .question)
        #expect(await spy.observed == [.answered])
        #expect(reply.answer.amountFen == 6000)
        for bad in [AgentReply.finish, .request(call), .request(AgentCall(.proposeCategory, alias: call.alias))] {
            await #expect(throws: AgentFailure.invalidRequest) {
                try await AgentCoordinator.answer("本月支出", in: snapshot, using: BadModel(reply: bad))
            }
        }
        await #expect(throws: AgentFailure.invalidRequest) {
            try await AgentCoordinator.answer("本月支出", in: snapshot, using: ReplayingModel())
        }
    }

    @Test func financialRoundsOfferOnlyThreeOneUseReadCallsAndNoLedgerFacts() async throws {
        let snapshot = try await AgentDemo.snapshot()
        let spy = TraceModel()
        let result = try await AgentCoordinator.analyze(snapshot, using: spy)
        let calls = await spy.calls
        #expect(calls.map(\.tool) == [.wishImpact, .compareSpending, .forecast])
        #expect(Set(calls.map(\.alias)).count == 3)
        #expect(await spy.observed == [.simulated, .compared, .forecasted])
        #expect(result.forecast?.discretionaryFen == snapshot.plan.projection?.discretionaryFen)
        #expect(result.spending?.current.totalFen == 6000)
        #expect(result.purchase == nil)
        for bad in [AgentReply.finish, .request(calls[0]), .request(AgentCall(.proposeCategory))] {
            await #expect(throws: AgentFailure.invalidRequest) {
                try await AgentCoordinator.analyze(snapshot, using: BadModel(reply: bad))
            }
        }
        await #expect(throws: AgentFailure.invalidRequest) {
            try await AgentCoordinator.analyze(snapshot, using: ReplayingModel())
        }
    }

    @Test func aCallCanBeUsedOnlyOnceEvenInsideTheSameTurn() async throws {
        let snapshot = try await AgentDemo.snapshot()
        let runner = try AgentCoordinator(store: AgentTaskStore(), model: ReplayingModel())
        await #expect(throws: AgentFailure.invalidRequest) { try await runner.review(snapshot) }
    }

    @Test func checksTheOriginalPurchaseAgainWhenReadingAValidButIncorrectCheckpoint() async throws {
        try await AgentTestLedger.withLedger { ledger, url in
            try await AgentTestLedger.load([AgentTestLedger.lunch, AgentTestLedger.refund], into: ledger)
            let snapshot = try await ledger.snapshot()
            let workspace = try await AgentWorkspace.current(beside: url)
            let runner = try await AgentCoordinator(store: AgentTaskStore.open(workspace))
            let original = try await runner.review(snapshot)
            #expect(original.findings.first?.kind == .refund)
            try runner.store.close()
            let device = try DatabaseQueue(path: workspace.database.path)
            try await device.write { db in
                try db.execute(sql: "UPDATE agent_findings SET transaction_id='unrelated'")
            }
            try device.close()
            let next = try await AgentCoordinator(store: AgentTaskStore.open(workspace))
            let verified = try await next.review(snapshot)
            #expect(verified.findings == original.findings && verified.reused == 0)
            try next.store.close()
        }
    }

    @Test func mockModelRunsAllFiveToolsOnTheFourDemoFiles() async throws {
        let snapshot = try await AgentDemo.snapshot()
        let runner = try AgentCoordinator(store: AgentTaskStore())
        let report = try await runner.review(snapshot)
        #expect(report.batches.count == 4 && report.added == 5 && report.matched == 1)
        #expect(report.duplicates == 1 && report.skipped == 1 && report.findings.count == 3)
        #expect(report.findings.filter { $0.kind == .refund }.count == 1)
        #expect(report.small.entries.count == 4 && report.small.totalFen == 6000)
        #expect(report.sharedExpenses.first?.entry.amountFen == 1680)
        let trial = try await AgentCoordinator.simulate(AgentScenario(amountFen: 10_000, payment: .cash), in: snapshot)
        #expect(trial.projection.discretionaryFen == 494_000)
        #expect(report.projection?.discretionaryFen == 504_000)
        let again = try await runner.review(snapshot, limitFen: 1000)
        #expect(again.findings == report.findings && again.reused == 5)
        #expect(again.small.totalFen == 320)
    }

    @Test func theHostResolvesAliasesAndRejectsAnUnfinishedOrForeignTurn() async throws {
        let snapshot = try await AgentDemo.snapshot()
        let spy = TraceModel()
        let runner = try AgentCoordinator(store: AgentTaskStore(), model: spy)
        let report = try await runner.review(snapshot)
        let account = try #require(snapshot.accounts.first)
        _ = try await AgentCoordinator.simulate(
            .init(amountFen: 999_999, payment: .account(account.id)), in: snapshot, using: spy)
        let calls = await spy.calls
        #expect(Set(calls.map(\.tool)) == [.summary, .candidates, .small, .available, .simulate])
        #expect(Set(calls.map(\.alias)).count == calls.count)
        #expect(await spy.observed.contains(.finding(.refund)))
        #expect(report.findings.filter { $0.kind == .refund }.count == 1)
        let rejected: [AgentReply] = [.request(calls[0]), .request(AgentCall(.simulate)), .finish]
        for reply in rejected {
            let bad = AgentCoordinator(store: runner.store, model: BadModel(reply: reply))
            await #expect(throws: AgentFailure.invalidRequest) { try await bad.review(snapshot, restart: true) }
            await #expect(throws: AgentFailure.failed) { try await runner.review(snapshot) }
        }
        let recovered = try await runner.review(snapshot, restart: true)
        #expect(recovered.findings == report.findings)
    }

    @Test func resumedPagesReuseOnlyCompleteResultsAcrossAReopen() async throws {
        try await AgentTestLedger.withLedger { ledger, url in
            let rows = (1...17).map { "2025-01-02 09:00:00,转账,支出,1.00,工资卡,成功,ID\($0)" }
            try await AgentTestLedger.load(rows, into: ledger)
            let snapshot = try await ledger.snapshot()
            #expect(snapshot.imports.pending.count == 17)
            let workspace = try await AgentWorkspace.current(beside: url)
            let tasks = try await AgentTaskStore.open(workspace)
            let runner = AgentCoordinator(store: tasks)
            let interrupted = Task {
                try await runner.review(snapshot) { stage in
                    if stage.completed >= 7 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            await #expect(throws: CancellationError.self) { try await interrupted.value }
            try tasks.close()
            let account = try #require(snapshot.accounts.first)
            _ = try await ledger.record(.init(kind: .expense, amountFen: 1_250, accountID: account.id, memo: "书店"))
            let fresh = try await ledger.snapshot()
            let reopened = try await AgentTaskStore.open(AgentWorkspace.current(beside: url))
            let spy = TraceModel()
            let result = try await AgentCoordinator(store: reopened, model: spy).review(fresh)
            #expect(result.reused == 7 && result.findings.count == 17)
            #expect(result.small.totalFen == 1_250)
            #expect(Set(result.findings.map(\.eventID)).count == 17)
            #expect(await spy.calls.filter { $0.tool == .candidates }.count == 10)
            #expect(result.findings.allSatisfy { $0.kind == .review })
            try reopened.close()
        }
    }

    @Test func receiptAndRefundChangesInvalidateOldHintsWithoutAnyAgentLedgerWrite() async throws {
        try await AgentTestLedger.withLedger { ledger, url in
            let id = try await AgentTestLedger.load([AgentTestLedger.lunch, AgentTestLedger.refund], into: ledger)
            let workspace = try await AgentWorkspace.current(beside: url)
            let runner = try await AgentCoordinator(store: AgentTaskStore.open(workspace))
            let before = try await ledger.snapshot()
            let changes = try await version(ledger)
            let result = try await runner.review(before)
            let replay = try await runner.review(before)
            #expect(result.findings == replay.findings && replay.reused == 1)
            #expect(try await version(ledger) == changes)
            let original = try #require(result.findings.first?.transactionID)
            let credit = try await AgentTestLedger.load(
                ["2025-01-02 12:49:30,其他入账,收入,8.50,工资卡,成功,BANK111"], into: ledger, source: .bank)
            let blocked = try await runner.review(ledger.snapshot())
            #expect(blocked.findings.first?.kind == .possibleReturn)
            try await ledger.undoImport(credit)
            let event = try #require(before.imports.pending.first)
            try await ledger.resolveImport(event, as: .refund(expense: original))
            let updated = try await ledger.snapshot()
            let count = try await version(ledger)
            let resolved = try await runner.review(updated)
            #expect(resolved.findings.isEmpty && resolved.added == 2)
            #expect(updated.cashFen == 498_000)
            #expect(try await version(ledger) == count)
            try await ledger.undoImport(id)
            let undone = try await runner.review(ledger.snapshot())
            #expect(undone.batches.isEmpty && undone.added == 0 && undone.findings.isEmpty)
            try runner.store.close()
            let bytes = try Data(contentsOf: workspace.database)
            for text in ["云朵面馆", "工资卡", "WX001", "WX002", "其他入账"] {
                #expect(bytes.range(of: Data(text.utf8)) == nil)
            }
        }
    }

    private func version(_ ledger: LedgerStore) async throws -> [Int] {
        try await ledger.queue.read { db in
            try [
                "SELECT total_changes()", "PRAGMA data_version", "PRAGMA user_version",
                "SELECT count(*) FROM operations", "SELECT count(*) FROM postings",
            ].compactMap {
                try Int.fetchOne(db, sql: $0)
            }
        }
    }
}
