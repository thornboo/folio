import Foundation
import Testing

@testable import folio

@MainActor struct StandingImportTests {
    private func grant(_ f: RulesFixture, provider: StatementSource = .wechat, input: PostingInput = .both) async throws
        -> PostingPolicy
    {
        let book = try await f.ledger.postingBook()
        let bank = try #require(book.accounts.first { $0.name == "工资卡" })
        let draft = PostingDraft(
            provider: provider, accountID: bank.id, merchant: nil, input: input, singleFen: 3000, dailyFen: 4000,
            monthlyFen: 5000, days: nil)
        try await f.ledger.enablePosting(draft, in: book)
        return try await f.ledger.postingBook().policy
    }

    private func writer(for ledger: LedgerSession) throws -> ShareWriter {
        let root = try #require(ledger.shareRoot)
        return try ShareWriter(root: root)
    }

    private func share(_ rows: [String], to ledger: LedgerSession) throws {
        let text = (["交易时间,商户,收支,金额,支付方式,当前状态,交易单号"] + rows).joined(separator: "\n")
        let writer = try self.writer(for: ledger)
        try writer.append(data: Data(text.utf8), suggestedName: "share.csv", type: nil)
        try writer.publish()
    }

    @Test func shortcutPostingRequiresTheGrantAtReceiptAndAtCommit() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        let policy = try await grant(f)
        ledger.ruleClock = RuleClock()
        let before = try f.data
        let root = try #require(ledger.shareRoot)
        func send(_ id: String, under grant: UUID?) throws {
            let writer = try ShareWriter(root: root, origin: .shortcut(grant))
            let text = "交易时间,商户,收支,金额,支付方式,当前状态,交易单号\n" + f.bill(id, "6")
            try writer.append(data: Data(text.utf8), suggestedName: "bill.csv", type: nil)
            try writer.publish()
        }
        #expect(policy.shortcutGrant == nil)
        try send("NO-GRANT", under: nil)
        try ledger.setShortcutPosting(true, binding: policy.binding)
        let first = try #require(try await ledger.postingBook().policy.shortcutGrant)
        try send("REVOKED", under: first)
        try ledger.setShortcutPosting(false, binding: policy.binding)
        try ledger.setShortcutPosting(true, binding: policy.binding)
        let current = try await ledger.postingBook().policy
        let second = try #require(current.shortcutGrant)
        #expect(first != second)
        try send("APPROVED", under: second)

        let files = try ShareFolder(root: root).files()
        let stale = try #require(files.first { $0.origin == .shortcut(first) })
        let document = try await f.preview([f.bill("REVOKED", "6")]).document
        await #expect(throws: ImportError.stale) {
            try await ledger.postShared(.statement(stale, document), policy: current)
        }
        await ledger.inbox.load(in: ledger, snapshot: before)
        let after = try f.data
        #expect(ledger.inbox.count == 2 && ledger.inbox.issue == nil)
        #expect(after.cashFen == before.cashFen.map { $0 - 600 })
        // The share sheet can deliver a previously posted order again.
        try share([f.bill("APPROVED", "6")], to: ledger)
        await ledger.inbox.load(in: ledger, snapshot: after)
        #expect(try f.data.cashFen == after.cashFen)
        #expect(ledger.inbox.count == 2)
    }

    @Test func inboxPostsOnlyKnownExpensesAndLeavesOtherItemsForReview() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        _ = try await grant(f)
        ledger.ruleClock = RuleClock()
        let before = try f.data
        let receipt = f.bill("SAFE-01", "23.50")
        try share(
            [
                receipt, receipt, f.bill("NEW-01", "8", merchant: "青禾面馆"), f.bill("BIG-01", "88"),
                f.bill("WRONG-01", "1", account: "备用卡"), f.bill("DAY-01", "18"),
                "2025-01-07 09:00:00,云朵小铺,收入,10,工资卡,退款成功,RETURN-1",
                f.bill("EARLY-01", "11", at: "2025-01-03 11:00:00"),
            ], to: ledger)
        await ledger.inbox.load(in: ledger, snapshot: before)
        let after = try f.data
        #expect(ledger.inbox.count == 0 && ledger.inbox.issue == nil)
        #expect(after.cashFen == before.cashFen.map { $0 - 2350 })
        #expect(after.imports.batches.first?.duplicate == 1)
        #expect(after.imports.postedToday()?.amount == 2350 && after.imports.postedToday()?.count == 1)
        let reasons = Set(after.imports.pending.compactMap(\.reason))
        #expect(reasons == [.postingMerchant, .postingSingle, .imageAccount, .postingDaily, .refund, .postingDate])
        let merchant = try #require(after.imports.pending.first { $0.reason == .postingMerchant })
        let bank = try #require(after.accounts.first { $0.name == "工资卡" })
        try await ledger.save {
            try await $0.resolveImport(merchant, as: .record(.expense, account: bank.id, category: nil))
        }
        let confirmed = try f.data
        #expect(confirmed.imports.postedToday()?.amount == 2350)
        try share([receipt, f.bill("NEW-02", "6", at: "2025-01-08 14:00:00", merchant: "青禾面馆")], to: ledger)
        await ledger.inbox.load(in: ledger, snapshot: confirmed)
        #expect(try f.data.cashFen == confirmed.cashFen.map { $0 - 600 })
        let book = try await ledger.postingBook()
        try await ledger.pauseAllPosting(in: book)
        let paused = try f.data
        try share([f.bill("STOP-1", "1")], to: ledger)
        await ledger.inbox.load(in: ledger, snapshot: paused)
        #expect(ledger.inbox.count == 1)
        #expect(try f.data.revision == paused.revision)
    }

    @Test func undoAndRenewalKeepUsageAndDoNotReplayAnOldOrder() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.ledger.enableRule(f.plan())
        let policy = try await grant(f)
        let ledger = f.ledger
        let before = try f.data
        try f.setTime("2025-01-08 12:00:00")
        func deliver(_ rows: [String], _ policy: PostingPolicy) async throws {
            let stamp = ledger.ruleClock.read().seconds
            let file = ShareFile(
                batch: UUID(), index: 0, digest: StatementValues.digest(rows), kind: .csv,
                received: Date(timeIntervalSince1970: TimeInterval(stamp)), size: 200)
            let payload = try await f.preview(rows).document
            _ = try await ledger.postShared(.statement(file, payload), policy: policy)
        }
        let first = f.bill("ONCE-01", "30")
        try await deliver([first], policy)
        let posted = try f.data
        let expense = try #require(posted.entries.first { $0.amountFen == 3000 })
        #expect(expense.classification?.categoryID == "tea")
        let evidence = try #require(posted.imports.linked[expense.id]?.first { $0.createdEntry })
        let batch = try #require(posted.imports.batches.first { $0.id == evidence.batchID })
        #expect(posted.imports.postedToday(at: batch.createdAt)?.amount == 3000)
        try await ledger.save { try await $0.undoImport(batch.id) }
        #expect(try f.data.imports.postedToday(at: batch.createdAt) == nil)
        #expect(try f.data.cashFen == before.cashFen)
        let book = try await ledger.postingBook()
        let rule = try #require(book.rules.first)
        #expect(book.usage(for: rule).todayFen == 3000)
        try await ledger.enablePosting(rule.draft, in: book)
        try f.setTime("2025-01-09 12:00:00")
        await #expect(throws: ImportError.stale) { try await deliver([first], policy) }
        let renewed = try await ledger.postingBook()
        let next = "2025-01-09 11:00:00"
        try await deliver(
            [first, f.bill("MONTH-01", "20.01", at: next), f.bill("OK-02", "20", at: next)], renewed.policy)
        let final = try await ledger.postingBook()
        #expect(final.usage(for: rule).monthFen == 5000 && final.usage(for: rule).todayFen == 2000)
        #expect(try f.data.imports.pending.contains { $0.reason == .postingMonthly })
        #expect(try f.data.cashFen == before.cashFen.map { $0 - 2000 })
    }

    @Test func sharedPhotoUsesLocalProofAndTheExportIsNotChargedAgain() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        let prior = try await f.preview(
            [f.bill("ALI-BASE", "18", at: "2025-01-04 10:00:00", merchant: "蓝湾咖啡")], source: .alipay)
        try await ledger.commitImport(prior)
        _ = try await grant(f, provider: .alipay)
        ledger.ruleClock = RuleClock()
        let before = try f.data
        let writer = try self.writer(for: ledger)
        try writer.append(data: ReceiptVisionTests.sample(), suggestedName: nil, type: .image)
        try writer.publish()
        await ledger.inbox.load(in: ledger, snapshot: before)
        let posted = try f.data
        #expect(posted.cashFen == before.cashFen.map { $0 - 2350 })
        #expect(ledger.inbox.count == 0 && posted.imports.batches.first?.fromImages == true)
        let retry = try self.writer(for: ledger)
        try retry.append(data: ReceiptVisionTests.sample(), suggestedName: nil, type: .image)
        try retry.publish()
        await ledger.inbox.load(in: ledger, snapshot: posted)
        #expect(ledger.inbox.count == 0 && ledger.inbox.issue == nil)
        #expect(try f.data.revision == posted.revision)
        let csv = """
            交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号
            \(BusinessDay.local(Date())) 00:00:01,蓝湾咖啡,支出,23.50,工资卡,交易成功,202601160123456789
            """
        let second = try self.writer(for: ledger)
        try second.append(data: Data(csv.utf8), suggestedName: "bill.csv", type: nil)
        try second.publish()
        await ledger.inbox.load(in: ledger, snapshot: posted)
        #expect(try f.data.cashFen == posted.cashFen)
        #expect(try f.data.revision == posted.revision)
        #expect(ledger.inbox.count == 0)
    }
}
