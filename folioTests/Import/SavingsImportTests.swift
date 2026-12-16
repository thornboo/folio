import Foundation
import Testing

@testable import folio

struct SavingsImportTests {
    private func withLedger(_ body: (LedgerStore, String, String) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try await LedgerStore.open(at: folder.appendingPathComponent("ledger.sqlite"))
        let start = try #require(CreditCycle.date("2025-01-01"))
        let source = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: start)
        let destination = try await store.addAccount(name: "储蓄卡", kind: .bank, openingFen: 0, date: start)
        try await store.savePlanning(.init(emergencyFen: 300_000))
        try await store.addSavingsGoal(SavingsDraft(name: "长期储蓄"))
        try await body(store, source, destination)
        try await store.close()
    }

    private func statement(_ row: String, source: StatementSource = .bank) throws -> StatementDocument {
        let text = "交易时间,商户,收支,金额,支付方式,交易状态,流水号\n2025-01-02 09:00:00," + row
        return try StatementReader.decode(Data(text.utf8), format: "csv", preferredSource: source)
    }

    @Test func matchingAndReimportingAManualTransferPreservesTheOriginalReservation() async throws {
        try await withLedger { store, source, destination in
            let goal = try #require(try await store.snapshot().savings.goals.first)
            try await store.applySavings(.reserve(accountID: source, amountFen: 50_000), to: goal)
            let reserved = try await store.snapshot()
            #expect(reserved.plan.projection?.discretionaryFen == 150_000)
            let file = try statement("转账,支出,500,工资卡,成功,OUT-001")
            let id = try await store.record(
                .init(kind: .transfer, amountFen: 50_000, accountID: source, destinationID: destination),
                date: file.lines.first?.date)
            let updated = try #require(reserved.savings.goals.first)
            try await store.applySavings(.transfer(entryID: id, amountFen: 50_000, movedFen: 50_000), to: updated)
            let batch = try await store.commitImport(store.previewImport(file))
            let pending = try #require(try await store.snapshot().imports.pending.first)
            try await store.resolveImport(pending, as: .match(id))
            let retry = try await store.previewImport(file)
            #expect(retry.duplicates == 1 && retry.importCount == 0)
            await #expect(throws: ImportError.noChanges) { _ = try await store.commitImport(retry) }
            let matched = try await store.snapshot()
            #expect(matched.entries.map(\.id) == [id] && matched.entries.first?.savingsLinkedFen == 50_000)
            #expect(matched.imports.linked[id]?.first?.createdEntry == false)
            #expect(matched.accounts.map(\.balanceFen) == [450_000, 50_000])
            #expect(matched.savings.goals.first?.positions == [destination: 50_000])
            #expect(matched.savings.totalFen == 50_000 && matched.plan.projection?.discretionaryFen == 150_000)
            try await store.undoImport(batch)
            let after = try await store.snapshot()
            #expect(after.imports.linked.isEmpty && after.entries.first?.isReversed == false)
            #expect(after.plan.savingsFen == 50_000 && after.plan.projection?.discretionaryFen == 150_000)
        }
    }

    @Test func batchUndoRetainsAnImportedTransferUntilSavingsAreDetached() async throws {
        try await withLedger { store, source, destination in
            let file = try statement("转账,支出,500,工资卡,成功,OUT-002")
            let batch = try await store.commitImport(store.previewImport(file))
            let pending = try #require(try await store.snapshot().imports.pending.first)
            try await store.resolveImport(pending, as: .transfer(from: source, to: destination))
            let moved = try await store.snapshot()
            #expect(moved.plan.projection?.discretionaryFen == 200_000)
            let goal = try #require(moved.savings.goals.first)
            let id = try #require(moved.entries.first?.id)
            try await store.applySavings(.transfer(entryID: id, amountFen: 50_000, movedFen: 0), to: goal)
            await #expect(throws: SavingsError.linked) { _ = try await store.reverse(transactionID: id) }
            try await store.undoImport(batch)
            let retained = try await store.snapshot()
            #expect(retained.imports.batches.first?.retained == 1 && retained.imports.linked.isEmpty)
            #expect(retained.entries.first?.isReversed == false && retained.entries.first?.savingsLinkedFen == 50_000)
            #expect(retained.accounts.map(\.balanceFen) == [450_000, 50_000])
            #expect(retained.savings.totalFen == 50_000 && retained.plan.projection?.discretionaryFen == 150_000)

            try await store.commitImport(store.previewImport(file))
            let replay = try #require(try await store.snapshot().imports.pending.first)
            await #expect(throws: ImportError.invalidChoice) {
                try await store.resolveImport(replay, as: .transfer(from: source, to: destination))
            }
            try await store.resolveImport(replay, as: .match(id))
            let relinked = try await store.snapshot()
            #expect(relinked.entries.map(\.id) == [id])
            let latest = try #require(relinked.savings.goals.first)
            try await store.undoSavings(try #require(latest.events.first), in: latest)
            let detached = try await store.snapshot()
            #expect(detached.entries.first?.savingsLinkedFen == 0 && detached.entries.first?.isReversed == false)
            #expect(detached.accounts.map(\.balanceFen) == [450_000, 50_000])
            #expect(detached.savings.totalFen == 0 && detached.plan.projection?.discretionaryFen == 200_000)
            try await store.reverse(transactionID: id)
            let reversed = try await store.snapshot()
            #expect(reversed.accounts.map(\.balanceFen) == [500_000, 0])
            #expect(reversed.imports.pending.first?.reason == .reversed)
        }
    }

    @Test(arguments: [true, false])
    func oppositeBankLegWithItsOwnOrderNumberNeedsReview(outgoingFirst: Bool) async throws {
        try await withLedger { store, source, destination in
            let first = try statement(
                outgoingFirst ? "转账,支出,500,工资卡,成功,OUT-003" : "转账,收入,500,储蓄卡,成功,IN-003")
            try await store.commitImport(store.previewImport(first))
            let pending = try #require(try await store.snapshot().imports.pending.first)
            try await store.resolveImport(pending, as: .transfer(from: source, to: destination))
            let moved = try await store.snapshot()
            let id = try #require(moved.entries.first?.id)
            let goal = try #require(moved.savings.goals.first)
            try await store.applySavings(.transfer(entryID: id, amountFen: 50_000, movedFen: 0), to: goal)

            let independent = try statement(
                outgoingFirst ? "超市,支出,500,工资卡,成功,BUY-003" : "工资代发,收入,500,储蓄卡,成功,PAY-003")
            #expect(try await store.previewImport(independent).items.first?.decision == .post)
            let other = try statement(
                outgoingFirst ? "本人,收入,500,储蓄卡,成功,IN-003" : "本人,支出,500,工资卡,成功,OUT-003")
            let preview = try await store.previewImport(other)
            try #require(preview.items.first?.decision == .review(.candidate))
            #expect(preview.expenseFen == 0 && preview.incomeFen == 0)
            try await store.commitImport(preview)
            let candidate = try #require(try await store.snapshot().imports.pending.first)
            try await store.resolveImport(candidate, as: .match(id))
            let final = try await store.snapshot()
            #expect(final.entries.map(\.id) == [id] && final.imports.linked[id]?.count == 2)
            #expect(final.cashFen == 500_000 && final.plan.projection?.discretionaryFen == 150_000)
            #expect(final.savings.totalFen == 50_000)
            #expect(try await store.previewImport(independent).items.first?.decision == .post)
        }
    }

    @Test func unconfirmedTransfersProtectTheOtherBankLegInTheSameOrALaterFile() async throws {
        try await withLedger { store, _, _ in
            let outgoing = "转账,支出,500,工资卡,成功,OUT-004"
            let incoming = "本人,收入,500,储蓄卡,成功,IN-004"
            let together = try statement("\(incoming)\n2025-01-02 09:00:00,\(outgoing)")
            let preview = try await store.previewImport(together)
            #expect(preview.items.map(\.decision) == [.review(.candidate), .review(.transfer)])
            #expect(preview.incomeFen == 0 && preview.expenseFen == 0)
            let excluded = try await store.previewImport(together, options: .init(excluded: [3]))
            #expect(excluded.items.map(\.decision) == [.post, .excluded])

            try await store.commitImport(store.previewImport(statement(outgoing)))
            let other = try statement(incoming)
            #expect(try await store.previewImport(other).items.first?.decision == .review(.candidate))
            let salary = try statement("工资代发,收入,500,工资卡,成功,PAY-004")
            #expect(try await store.previewImport(salary).items.first?.decision == .post)
            let pending = try #require(try await store.snapshot().imports.pending.first)
            try await store.resolveImport(pending, as: .ignore)
            #expect(try await store.previewImport(other).items.first?.decision == .post)
        }
    }

    @Test(arguments: [true, false], [true, false])
    func ordinaryBankLegCanBeReviewedBeforeRecordingTheTransfer(incomeFirst: Bool, independent: Bool) async throws {
        try await withLedger { store, source, destination in
            let first = try statement(
                incomeFirst ? "本人,收入,500,储蓄卡,成功,IN-005" : "本人,支出,500,工资卡,成功,OUT-005")
            try await store.commitImport(store.previewImport(first))
            let original = try #require(try await store.snapshot().entries.first)
            let second = try statement(
                incomeFirst ? "转账,支出,500,工资卡,成功,OUT-005" : "转账,收入,500,储蓄卡,成功,IN-005")
            try await store.commitImport(store.previewImport(second))
            let pending = try await store.snapshot()
            let event = try #require(pending.imports.pending.first)
            let candidates = event.potentialTransferLegs(
                from: source, to: destination, in: pending.entries, linked: pending.imports.linked)
            #expect(candidates.map(\.id) == [original.id])
            let unlinked = event.potentialTransferLegs(from: source, to: destination, in: pending.entries, linked: [:])
            #expect(unlinked.isEmpty)
            #expect(
                event.potentialTransferLegs(
                    from: destination, to: source, in: pending.entries, linked: pending.imports.linked
                ).isEmpty)
            #expect(try await store.snapshot().cashFen == (incomeFirst ? 550_000 : 450_000))

            if independent {
                try await store.resolveImport(event, as: .transfer(from: source, to: destination))
                let kept = try await store.snapshot()
                #expect(kept.entries.count == 2 && kept.entries.allSatisfy { !$0.isReversed })
                #expect(kept.cashFen == pending.cashFen && kept.imports.linked.count == 2)
                return
            }
            try await store.reverse(transactionID: original.id)
            let reversed = try await store.snapshot()
            #expect(
                event.potentialTransferLegs(
                    from: source, to: destination, in: reversed.entries, linked: pending.imports.linked
                ).isEmpty)
            try await store.resolveImport(event, as: .transfer(from: source, to: destination))
            let moved = try await store.snapshot()
            let id = try #require(moved.entries.first { $0.kind == .transfer }?.id)
            let reopened = try #require(moved.imports.pending.first)
            try await store.resolveImport(reopened, as: .match(id))
            let goal = try #require(moved.savings.goals.first)
            try await store.applySavings(.transfer(entryID: id, amountFen: 50_000, movedFen: 0), to: goal)
            let final = try await store.snapshot()
            #expect(final.entries.filter { !$0.isReversed }.map(\.id) == [id] && final.imports.linked[id]?.count == 2)
            #expect(final.accounts.map(\.balanceFen) == [450_000, 50_000] && final.cashFen == 500_000)
            #expect(final.savings.totalFen == 50_000 && final.plan.projection?.discretionaryFen == 150_000)
        }
    }

    @Test func otherDatesAmountsAndWalletReceiptsDoNotSuggestASecondBankLeg() async throws {
        try await withLedger { store, source, destination in
            let unrelated = try statement(
                """
                本人,收入,501,储蓄卡,成功,IN-006
                2025-01-03 09:00:00,本人,收入,500,储蓄卡,成功,IN-007
                """)
            try await store.commitImport(store.previewImport(unrelated))
            let wallet = try statement("本人,收入,500,储蓄卡,成功,PAY-006", source: .wechat)
            try await store.commitImport(store.previewImport(wallet))
            let transfer = try statement("转账,支出,500,工资卡,成功,OUT-006")
            try await store.commitImport(store.previewImport(transfer))
            let snapshot = try await store.snapshot()
            try #require(snapshot.entries.count == 3 && snapshot.imports.pending.count == 1)
            let event = try #require(snapshot.imports.pending.first)
            let candidates = event.potentialTransferLegs(
                from: source, to: destination, in: snapshot.entries, linked: snapshot.imports.linked)
            #expect(candidates.isEmpty)
        }
    }
}
