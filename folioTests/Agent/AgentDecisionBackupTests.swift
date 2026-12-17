import Foundation
import GRDB
import Testing

@testable import folio

@MainActor
struct AgentDecisionBackupTests {
    @Test func restoredHistoryReopensWithoutRevivingConfirmationOrRepeatingMoney() async throws {
        let test = try await AgentPracticeTest()
        let ledger = test.ledger
        defer { ledger.lock() }
        let password = UUID().uuidString
        let category = try await test.apply(test.suggestions)
        let link = try await test.apply([test.action(.link)])
        let refund = try await test.apply([test.action(.refund)])
        let backup = try await ledger.exportBackup(password: password)
        let original = try test.book
        let refundIDs = refund.steps.requests.map(\.uuidString)
        try await test.undo(refundIDs)
        try await test.undo(link.steps.requests.map(\.uuidString))
        try await test.undo(category.steps.requests.map(\.uuidString))
        let previous = try test.book
        #expect(previous.history.allSatisfy(\.undone) && previous.snapshot.cashFen == 504_000)
        #expect(try BackupValidation.inspect(test.demo.file) == LedgerStore.migrations.count)
        let abandoned = try await test.preview(test.suggestions)
        let oldDevice = try await AgentTaskStore.open(AgentWorkspace.current(beside: test.demo.file))
        try await oldDevice.stage(abandoned.steps)
        try oldDevice.close()
        let review = try await ledger.reviewBackup(backup, password: password)
        #expect(review.summary.cashFen == 504_850)
        try await ledger.restoreBackup(review, password: password)
        await #expect(throws: AgentFailure.stale) { try await test.decisions.confirm(abandoned.id, in: ledger) }
        try await test.decisions.load(from: ledger)
        let restored = try test.book
        #expect(restored.binding != original.binding && restored.recovered == 0)
        #expect(restored.history.map(\.id) == original.history.map(\.id))
        #expect(restored.snapshot.cashFen == 504_850 && restored.snapshot.todayExpenseFen == 5_150)
        #expect(restored.snapshot.imports.pending.count == 2 && restored.history.allSatisfy { !$0.undone })
        let copy = try #require(try ledger.recoveryVault.copies().first)
        let undoRestore = try await ledger.reviewBackup(BackupFiles.read(copy), password: password)
        try await ledger.restoreBackup(undoRestore, password: password)
        try await test.decisions.load(from: ledger)
        let reset = try test.book
        #expect(reset.binding != restored.binding && reset.history.allSatisfy(\.undone))
        #expect(reset.snapshot.cashFen == 504_000 && reset.snapshot.todayExpenseFen == 6_000)
        #expect(reset.history.count == 4 && reset.snapshot.imports.pending.count == 4)
    }

    @Test func hidingLockingRefreshingOrRebindingMakesTheOldConfirmationUseless() async throws {
        let test = try await AgentPracticeTest()
        let session = test.ledger
        defer { session.lock() }
        let flow = test.decisions
        for kind in 0..<5 {
            let draft = try await test.preview([test.action(.refund)])
            switch kind {
            case 0: session.preferences.set(true, forKey: "maskAmounts")
            case 1: session.lock()
            case 2: await session.load()
            case 3: try AgentWorkspace.invalidate(beside: test.demo.file)
            default: flow.clear()
            }
            await #expect(throws: AgentFailure.stale) { try await flow.confirm(draft.id, in: session) }
            session.preferences.set(false, forKey: "maskAmounts")
            await session.load()
            try await flow.load(from: session)
            let book = try test.book
            #expect(book.snapshot.cashFen == 504_000 && book.history.isEmpty)
        }
        let expired = try await AgentCoordinator.propose(
            test.suggestions, in: test.book, now: Date().addingTimeInterval(-301))
        #expect(throws: AgentFailure.stale) { try expired.checkExpiry() }
    }

    @Test func unlinkingAndRelinkingTheSameEvidenceDoesNotGiveTheOldReceiptNewAuthority() async throws {
        let test = try await AgentPracticeTest()
        let ledger = test.ledger
        defer { ledger.lock() }
        let link = try await test.apply([test.action(.link)])
        let paired = try test.book
        let source = try #require(link.changes.first?.event)
        let id = link.changes[0].entry.id
        let observation = try #require(paired.snapshot.imports.linked[id]?.first { $0.id == source.id })
        try await ledger.save { try await $0.unlinkImport(observation) }
        let open = try await ledger.actionBook()
        let pending = try #require(open.snapshot.imports.pending.first { $0.id == source.id })
        try await ledger.save { try await $0.resolveImport(pending, as: .match(id)) }
        try await test.decisions.load(from: ledger)
        let relinked = try test.book
        #expect(relinked.history.first?.undone == true)
        #expect(relinked.snapshot.imports.linked[id]?.count == 2)
        #expect(throws: AgentFailure.stale) {
            try test.decisions.prepareUndo(link.steps.requests.map(\.uuidString), in: ledger)
        }
        #expect(relinked.snapshot.cashFen == 504_000)
        // Native corrections have no Agent undo marker and can legitimately replace the active link.
        #expect(try BackupValidation.inspect(test.demo.file) == LedgerStore.migrations.count)
    }

    @Test(arguments: [AgentEffect.classify, .link, .refund])
    func aBackupCannotRedirectAnUndoToAnotherValidReceipt(_ kind: AgentEffect) async throws {
        let test = try await AgentPracticeTest()
        defer { test.ledger.lock() }
        let categories = try await test.apply(test.suggestions)
        let plan = kind == .classify ? categories : try await test.apply([test.action(kind)])
        let target = plan.steps.requests[0].uuidString
        let other = categories.steps.requests[1].uuidString
        let undo = try await test.undo([target])
        let operation = undo.steps.requests[0].uuidString
        #expect(try BackupValidation.inspect(test.demo.file) == LedgerStore.migrations.count)
        try await test.database { db in
            let guardSQL = try String.fetchOne(
                db, sql: "SELECT sql FROM sqlite_schema WHERE name='change_log_no_update'")
            let restoreGuard = try #require(guardSQL)
            try db.execute(sql: "DROP TRIGGER change_log_no_update")
            try db.execute(
                sql: "UPDATE change_log SET old_value=? WHERE operation_id=? AND entity='agent_undo'",
                arguments: [other, operation])
            #expect(db.changesCount == 1)
            try db.execute(sql: restoreGuard)
        }
        #expect(throws: BackupError.invalid) { try BackupValidation.inspect(test.demo.file) }
    }

    @Test func anEditedUndoLogCannotRedirectAnOldCategory() async throws {
        let test = try await AgentPracticeTest()
        defer { test.ledger.lock() }
        let group = try await test.apply(test.suggestions)
        let id = group.steps.requests[0].uuidString
        try await test.database { db in
            // Simulate a damaged file even though normal writes to the log are blocked.
            let guardSQL = try String.fetchOne(
                db, sql: "SELECT sql FROM sqlite_schema WHERE name='change_log_no_update'")
            let restoreGuard = try #require(guardSQL)
            try db.execute(sql: "DROP TRIGGER change_log_no_update")
            try db.execute(
                sql: """
                    UPDATE change_log SET old_value=(SELECT id FROM categories WHERE name='交通')
                    WHERE operation_id=? AND entity='posting_details' AND field='category_id'
                    """, arguments: [id])
            try db.execute(sql: restoreGuard)
        }
        try await test.decisions.load(from: test.ledger)
        await #expect(throws: LedgerError.inconsistentData) { try await test.undo([id]) }
        let logged = try await test.ledger.actionBook()
        #expect(logged.history.count == 2 && logged.history.allSatisfy { !$0.undone })
    }
}
