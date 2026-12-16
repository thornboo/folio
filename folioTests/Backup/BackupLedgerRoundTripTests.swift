import Foundation
import Testing

@testable import folio

struct BackupLedgerRoundTripTests {
    @Test func restoringMixedSavingsKeepsOneReserveAndAnUndoableTransferLink() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await LedgerStore.open(at: directory.appending(path: "source/ledger.sqlite"))
        let bank = try await source.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000)
        let other = try await source.addAccount(name: "储蓄卡", kind: .bank, openingFen: 0)
        try await source.savePlanning(.init(emergencyFen: 300_000, dailyFloorFen: 1000))
        let draft = SavingsDraft(name: "长期储蓄", targetFen: 100_000, monthlyFen: 30_000, paused: true)
        let id = try await source.addSavingsGoal(draft)
        let empty = try #require(try await source.snapshot().savings.goals.first)
        try await source.applySavings(.reserve(accountID: bank, amountFen: 50_000), to: empty)
        let transfer = try await source.record(
            .init(kind: .transfer, amountFen: 80_000, accountID: bank, destinationID: other))
        let held = try #require(try await source.snapshot().savings.goals.first)
        try await source.applySavings(.transfer(entryID: transfer, amountFen: 70_000, movedFen: 50_000), to: held)
        let returned = try await source.record(
            .init(kind: .transfer, amountFen: 10_000, accountID: other, destinationID: bank))
        let saved = try #require(try await source.snapshot().savings.goals.first)
        try await source.applySavings(.withdraw(accountID: other, amountFen: 10_000, transferID: returned), to: saved)
        let password = UUID().uuidString
        let data = try await LedgerBackup.export(source, password: password)
        try await source.close()

        let preview = try await LedgerBackup.preview(data, password: password)
        #expect(preview.savingsCount == 1 && preview.savingsFen == 60_000)
        #expect(preview.cashFen == 500_000 && preview.entryCount == 2)
        let file = directory.appending(path: "destination/ledger.sqlite")
        let destination = try await LedgerStore.open(at: file)
        try await LedgerBackup.restore(
            data, password: password, to: destination, recovery: RecoveryVault(ledgerFile: file))
        try await destination.close()

        let store = try await LedgerStore.open(at: file)
        let restored = try await store.snapshot()
        let goal = try #require(restored.savings.goals.first)
        #expect(goal.id == id && goal.draft == draft && goal.positions == [other: 60_000])
        #expect(restored.plan.projection?.discretionaryFen == 140_000 && restored.todayExpenseFen == 0)
        let withdrawal = try #require(goal.events.first { $0.transferID == returned })
        try await store.undoSavings(withdrawal, in: goal)
        try await store.reverse(transactionID: returned)
        let reopened = try await store.snapshot()
        let funded = try #require(reopened.savings.goals.first)
        #expect(funded.positions == [other: 70_000] && reopened.plan.projection?.discretionaryFen == 130_000)
        let link = try #require(funded.events.first { $0.transferID == transfer })
        #expect(link.movedFen == 50_000 && link.changeFen == 20_000)
        try await store.undoSavings(link, in: funded)
        try await store.reverse(transactionID: transfer)
        let undone = try await store.snapshot()
        #expect(undone.savings.goals.first?.positions[bank] == 50_000 && undone.cashFen == 500_000)
        #expect(undone.plan.projection?.discretionaryFen == 150_000)
        let corrected = try await LedgerBackup.export(store, password: password)
        #expect(try await LedgerBackup.preview(corrected, password: password).savingsFen == 50_000)
        try await store.close()
    }

    @Test func restoringAndReopeningKeepsPaidDebtPlanningAndImportHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await LedgerStore.open(at: directory.appendingPathComponent("source/ledger.sqlite"))
        let start = try #require(CreditCycle.date("2025-01-01"))
        let close = try #require(CreditCycle.date("2025-01-10"))
        let due = try #require(CreditCycle.date("2025-01-20"))
        let paymentDay = try #require(CreditCycle.date("2025-01-12"))
        let bank = try await source.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: start)
        let card = try await source.addCreditAccount(
            name: "花呗", kind: .payLater, statementDay: 10, paymentDay: 20, payFromID: bank, date: start)
        let expense = try await source.record(.init(kind: .expense, amountFen: 10_000, accountID: card), date: start)
        let statement = try await source.closeStatement(accountID: card, closesOn: close, dueOn: due)
        let request = UUID()
        let payment = try await source.repay(
            statementID: statement, from: bank, amountFen: 10_000, requestID: request, date: paymentDay)
        let settings = PlanningSettings(emergencyFen: 30_000, dailyFloorFen: 5_000)
        try await source.savePlanning(settings)
        let rent = try await source.addBill(name: "房租", amountFen: 70_000, dueOn: "2025-01-15", accountID: bank)
        let csv = """
            交易时间,商户,收支,金额,支付方式,交易状态,流水号
            2025-01-02 09:00:00,早安咖啡,支出,16.80,工资卡,成功,A01
            """
        let document = try StatementReader.decode(Data(csv.utf8), format: "csv", preferredSource: .alipay)
        let batch = try await source.commitImport(source.previewImport(document))
        let password = UUID().uuidString
        let data = try await LedgerBackup.export(source, password: password)
        try await source.close()

        let file = directory.appendingPathComponent("destination/ledger.sqlite")
        let destination = try await LedgerStore.open(at: file)
        let wallet = try await destination.addAccount(name: "零钱", kind: .wallet, openingFen: 77_777)
        let vault = RecoveryVault(ledgerFile: file)
        let preview = try await LedgerBackup.preview(data, password: password)
        #expect(preview.accountCount == 2 && preview.entryCount == 3)
        #expect(try await destination.snapshot().accounts.map(\.id) == [wallet])
        try await LedgerBackup.restore(data, password: password, to: destination, recovery: vault)
        try await destination.close()

        let restored = try await LedgerStore.open(at: file)
        let saved = try await restored.snapshot(on: paymentDay)
        #expect(saved.accounts.map(\.id) == [bank] && saved.cashFen == 488_320)
        let credit = try #require(saved.creditAccounts.first)
        #expect(credit.id == card && credit.payFromID == bank && credit.outstandingFen == 0)
        let paid = try #require(credit.statements.first)
        #expect(paid.id == statement && paid.isPaid && paid.items.map(\.id) == [expense])
        let retry = try await restored.repay(
            statementID: statement, from: bank, amountFen: 10_000, requestID: request, date: paymentDay)
        #expect(retry == payment)
        #expect(saved.plan.settings == settings && saved.plan.dueBills.map(\.id) == [rent])
        #expect(saved.plan.projection?.discretionaryFen == 388_320)
        #expect(saved.plan.projection?.availableToAllocateFen == 238_320)

        #expect(saved.imports.batches.map(\.id) == [batch] && saved.imports.linked.count == 1)
        let replay = try await restored.previewImport(document)
        #expect(replay.duplicates == 1 && replay.importCount == 0)
        try await restored.undoImport(batch)
        let undone = try await restored.snapshot(on: paymentDay)
        #expect(undone.cashFen == 490_000 && undone.imports.linked.isEmpty)
        #expect(undone.entries.filter(\.isReversed).map(\.amountFen) == [1_680])
        #expect(try await restored.previewImport(document).newCount == 1)

        let copies = try vault.copies()
        let previous = try Data(contentsOf: #require(copies.first))
        try await LedgerBackup.restore(previous, password: password, to: restored, recovery: vault)
        let original = try await restored.snapshot()
        #expect(original.accounts.map(\.id) == [wallet] && original.cashFen == 77_777)
        #expect(original.creditAccounts.isEmpty && original.entries.isEmpty && original.imports.batches.isEmpty)
        #expect(original.plan.settings == PlanningSettings() && original.plan.bills.isEmpty)
        try await restored.close()
    }
}
