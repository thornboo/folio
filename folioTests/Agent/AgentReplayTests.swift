import Foundation
import GRDB
import Testing

@testable import folio

@MainActor
struct AgentReplayTests {
    @Test func changingOneSelectedExpenseInvalidatesTheWholeBatchUnderTheWriteLock() async throws {
        let test = try await AgentPracticeTest()
        defer { test.ledger.lock() }
        let plan = try await test.preview(test.suggestions)
        let entry = try #require(plan.changes.last?.entry)
        let writer = try await LedgerStore.open(at: test.demo.file)
        var manual = entry.draft
        manual.category = "自己选的"
        _ = try await writer.updateEntry(id: entry.id, to: manual, date: entry.occurredAt)
        await #expect(throws: AgentFailure.stale) { try await test.decisions.confirm(plan.id, in: test.ledger) }
        let data = try await writer.snapshot()
        let untouched = try #require(plan.changes.first?.entry)
        #expect(data.entries.first { $0.id == untouched.id }?.classification == untouched.classification)
        #expect(data.entries.first { $0.id == entry.id }?.category == "自己选的")
        #expect(try await writer.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM agent_receipts") } == 0)
        try await writer.close()
    }

    @Test func aReceiptFailureRollsBackOperationsLinksMoneyAndOtherItems() async throws {
        for kind in [AgentEffect.classify, .link, .refund] {
            let test = try await AgentPracticeTest()
            defer { test.ledger.lock() }
            let original = try test.book
            let selection = try kind == .classify ? test.suggestions : [test.action(kind)]
            let plan = try await test.preview(selection)
            let before = try await counts(test)
            try await test.database { db in
                try db.execute(
                    sql: """
                        CREATE TRIGGER fail_final_receipt BEFORE INSERT ON agent_receipts
                        WHEN NEW.item_index=NEW.item_count-1 BEGIN SELECT RAISE(ABORT,'test'); END;
                        """)
            }
            await #expect(throws: DatabaseError.self) { try await test.decisions.confirm(plan.id, in: test.ledger) }
            #expect(try await counts(test) == before)
            let store = try await LedgerStore.open(at: test.demo.file)
            let current = try await store.snapshot(on: test.demo.day)
            try await store.close()
            #expect(original.snapshot.entries.map(\.classification) == current.entries.map(\.classification))
            #expect(original.snapshot.imports.pending.map(\.id) == current.imports.pending.map(\.id))
            #expect(current.cashFen == 504_000 && current.todayExpenseFen == 6_000)
            try await test.decisions.load(from: test.ledger)
            #expect(try test.book.history.isEmpty)
        }
    }

    @Test func aLostDeviceAcknowledgementIsReconciledWithoutReposting() async throws {
        let test = try await AgentPracticeTest()
        let plan = try await test.apply([test.action(.refund)])
        let after = try await counts(test)
        let workspace = try AgentWorkspace.current(beside: test.demo.file)
        let device = try await AgentTaskStore.open(workspace)
        try await device.stage(plan.steps)
        let missing = try await test.preview([test.action(.link)])
        try await device.stage(missing.steps)
        try device.close()
        test.ledger.lock()

        let reopened = LedgerSession(practice: test.demo, preferences: test.ledger.preferences)
        defer { reopened.lock() }
        await reopened.load()
        let recovered = try await reopened.actionBook()
        #expect(recovered.recovered == 1 && recovered.history.count == 1)
        #expect(recovered.snapshot.cashFen == 504_850 && recovered.snapshot.imports.pending.count == 3)
        #expect(try await counts(test) == after)
        #expect(try await reopened.actionBook().recovered == 0)
        let pending = try await AgentTaskStore.open(workspace)
        #expect(try await pending.pendingSteps().isEmpty)
        try pending.close()
        await #expect(throws: AgentFailure.stale) { try await test.decisions.confirm(missing.id, in: reopened) }
    }

    @Test func changedAndPartialReceiptsAndOrphanOperationsCannotAuthorizeRetries() async throws {
        let test = try await AgentPracticeTest()
        defer { test.ledger.lock() }
        let group = try await test.apply(test.suggestions).steps
        #expect(try await test.database { try AgentReceipts.recorded($0, group: group) })
        let mismatch = AgentStepGroup(
            binding: group.binding, taskID: group.taskID, id: group.id, requests: group.requests,
            digest: Data(repeating: 1, count: 32), isUndo: false)
        let partial = AgentStepGroup(
            binding: group.binding, taskID: group.taskID, id: group.id, requests: [group.requests[0]],
            digest: group.digest, isUndo: false)
        let orphan = AgentStepGroup(
            binding: group.binding, taskID: group.taskID, id: UUID(), requests: group.requests,
            digest: group.digest, isUndo: false)
        for bad in [mismatch, partial, orphan] {
            await #expect(throws: LedgerError.mismatchedRetry) {
                try await test.database { try AgentReceipts.recorded($0, group: bad) }
            }
        }
        let undo = try await test.undo(group.requests.map(\.uuidString))
        #expect(try await test.database { try AgentReceipts.recorded($0, group: group) })
        #expect(try await test.database { try AgentReceipts.recorded($0, group: undo.steps) })
    }

    @Test func aCommittedRefundSurvivesAReadFailureAndReopensOnlyOnce() async throws {
        let test = try await AgentPracticeTest()
        defer { test.ledger.lock() }
        let plan = try await test.preview([test.action(.refund)])
        // The financial write is valid. Only the next snapshot sees this broken
        // batch header, and the fixture is repaired before reloading the ledger.
        try await test.database { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER inject_reload_failure AFTER INSERT ON agent_receipts BEGIN
                        UPDATE import_batches SET provider='test-unreadable' WHERE provider='wechat';
                    END;
                    """)
        }
        await #expect(throws: AgentFailure.verifying) { try await test.decisions.confirm(plan.id, in: test.ledger) }
        if case .unavailable = test.ledger.state {} else { Issue.record("Expected a failed refresh") }
        try await test.database { db in
            try db.execute(
                sql: """
                    DROP TRIGGER inject_reload_failure;
                    UPDATE import_batches SET provider='wechat' WHERE provider='test-unreadable';
                    """)
        }
        await test.ledger.load()
        try await test.decisions.load(from: test.ledger)
        let after = try test.book
        #expect(after.recovered == 1 && after.history.count == 1 && after.snapshot.cashFen == 504_850)
        #expect(after.snapshot.entries.count { $0.kind == .refund } == 1)
        await #expect(throws: AgentFailure.stale) { try await test.decisions.confirm(plan.id, in: test.ledger) }
    }

    private func counts(_ test: AgentPracticeTest) async throws -> [Int] {
        try await test.database { db in
            try [
                "operations", "transactions", "postings", "posting_details", "source_links", "change_log",
                "agent_receipts",
            ].map {
                try Int.fetchOne(db, sql: "SELECT count(*) FROM \($0)") ?? -1
            }
        }
    }
}
