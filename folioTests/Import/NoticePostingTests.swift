import Foundation
import Testing

@testable import folio

@MainActor
struct NoticePostingTests {
    @MainActor private struct Sample {
        let stamp: String
        let workspace: AgentWorkspace
        let account: String
        let ledger: LedgerSession
        let cardType: String

        init(_ f: RulesFixture, input: PostingInput = .notices, credit: Bool = false) async throws {
            ledger = f.ledger
            cardType = credit ? "信用卡" : "储蓄卡"
            try await f.ledger.save { store in
                let date = try #require(CreditCycle.date("2025-01-01"))
                if credit {
                    _ = try await store.addCreditAccount(
                        name: "招行 1234", kind: .creditCard, limitFen: 500_000,
                        statementDay: 1, paymentDay: 9, date: date)
                } else {
                    _ = try await store.addAccount(name: "招行 1234", kind: .bank, openingFen: 500_000, date: date)
                }
            }
            let prior = try await f.preview(
                [f.bill("PRIOR-001", "9.9", at: "2025-01-02 10:00:00", account: "招行 1234", merchant: "云朵咖啡")],
                source: .alipay)
            try await ledger.commitImport(prior)
            let book = try await ledger.postingBook()
            account = try #require(book.accounts.first { $0.name == "招行 1234" }?.id)
            let draft = PostingDraft(
                provider: .alipay, accountID: account, merchant: nil, input: input,
                singleFen: 3000, dailyFen: 4000, monthlyFen: 5000, days: nil)
            try await ledger.enablePosting(draft, in: book)
            ledger.ruleClock = RuleClock()
            workspace = try ledger.reviewWorkspace(for: f.data.revision)
            var journal = PaymentNoticeJournal(binding: workspace.binding)
            for origin in [PaymentNoticeOrigin.alipay, .cmb] {
                journal.set(origin, enabled: true, now: Date.now.addingTimeInterval(-3600))
            }
            try journal.persist(in: workspace)
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy-MM-dd HH:mm:ss"
            stamp = format.string(from: Date.now.addingTimeInterval(-1200))
        }

        func send(
            _ order: String = "001", amount: String = "16.80", merchant: String = "云朵咖啡",
            wallet: Bool = true, bank: Bool = true
        ) throws {
            let app = "支付成功，金额：\(amount)元，商户：\(merchant)，支付方式：招行\(cardType)(1234)，交易时间：\(stamp)，交易单号：PAY-\(order)"
            let card = "您尾号1234的\(cardType)于\(stamp)通过支付宝消费人民币\(amount)元，商户：\(merchant)，银行流水号：BANK-\(order)"
            if bank {
                try ledger.receivePaymentNotice(from: .cmb, app: "招商银行", title: "交易提醒", body: card, deliveredAt: .now)
            }
            if wallet {
                try ledger.receivePaymentNotice(from: .alipay, app: "支付宝", title: "支付通知", body: app, deliveredAt: .now)
            }
        }

        var queue: PaymentNoticeJournal { get throws { try PaymentNoticeJournal.read(in: workspace) } }

        func statement(_ f: RulesFixture, bank: Bool, amount: String = "16.80") async throws -> ImportPreview {
            let bill = f.bill(
                bank ? "BANK-001" : "PAY-001", amount, at: stamp, account: "招行 1234",
                merchant: bank ? "支付宝-云朵咖啡" : "云朵咖啡")
            return try await f.preview([bill], source: bank ? .bank : .alipay)
        }
    }

    @Test func bothExportsSettleOneChargeAndKeepItOnNoticeUndo() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let sample = try await Sample(f)
        let ledger = f.ledger
        let before = try f.data
        try sample.send(wallet: false)
        try await ledger.processPaymentNotices()
        #expect(try f.data.cashFen == before.cashFen)
        try sample.send()
        await ledger.inbox.load(in: ledger, snapshot: before)
        let posted = try f.data
        let batch = try #require(posted.imports.batches.first { $0.fromNotices })
        #expect(batch.standing?.count == 1 && posted.cashFen == before.cashFen.map { $0 - 1680 })
        let bank = try await sample.statement(f, bank: true)
        let wallet = try await sample.statement(f, bank: false)
        #expect(bank.matchedCount == 1 && wallet.matchedCount == 1)
        let preview = try await ledger.previewReconciliation([bank.document, wallet.document, bank.document])
        #expect(preview.matches == 2 && preview.duplicates == 1 && preview.newCount == 0)
        try await ledger.commitReconciliation(preview)
        let settled = try f.data
        #expect(settled.cashFen == posted.cashFen && settled.imports.pending.isEmpty)
        let links = try #require(settled.imports.linked.values.first { $0.count == 3 })
        #expect(links.count(where: \.settlesNotice) == 2)
        let transaction = try #require(links.first?.transactionID)
        let plan = try settled.previewPaymentNotices(sample.queue.items.map(\.notice))
        #expect(plan.candidates.first?.decision == .recorded(transaction))
        #expect(try await sample.statement(f, bank: true).duplicates == 1)
        let retained = try await ledger.retainedImportEntries(batch.id, revision: settled.revision)
        #expect(retained == [transaction])
        try await ledger.save { try await $0.undoImport(batch.id, expectedRetained: retained) }
        #expect(try f.data.cashFen == posted.cashFen)
        #expect(try f.data.imports.linked[transaction]?.count == 2)
    }

    @Test func retryAfterCommitFinishesTheQueueWithoutChargingTwice() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let sample = try await Sample(f)
        let initial = try f.data
        try sample.send()
        let interrupted = try sample.queue
        try #require(interrupted.items.count == 2 && interrupted.items.allSatisfy { $0.policy != nil })
        try await f.ledger.processPaymentNotices()

        // Restore only the device queue as if the app exited between SQLite
        // commit and the atomic replacement of its local notice file.
        try interrupted.persist(in: sample.workspace)
        try await f.ledger.processPaymentNotices()
        try await f.ledger.processPaymentNotices()
        let result = try f.data
        let journal = try sample.queue
        #expect(journal.items.map(\.id) == interrupted.items.map(\.id))
        #expect(journal.items.allSatisfy { $0.policy == nil && $0.review == .manual })
        #expect(!f.ledger.paymentInbox.hasPostingPair)
        #expect(result.cashFen == initial.cashFen.map { $0 - 1680 })
        #expect(result.entries.count == initial.entries.count + 1)
        let rules = try await f.ledger.postingBook()
        let active = try #require(rules.rules.first)
        #expect(rules.usage(for: active).todayFen == 1680)
        #expect(try await sample.statement(f, bank: true).matchedCount == 1)
        #expect(try await sample.statement(f, bank: false).matchedCount == 1)
    }

    @Test func undoDoesNotReturnAllowanceOrReviveEitherOrder() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let sample = try await Sample(f)
        let before = try f.data
        try sample.send()
        try await f.ledger.processPaymentNotices()
        let batch = try #require(try f.data.imports.batches.first { $0.fromNotices })
        try await f.ledger.save { try await $0.undoImport(batch.id, expectedRetained: []) }
        #expect(try f.data.cashFen == before.cashFen)
        try f.ledger.removePaymentNotices(Set(sample.queue.items.map(\.id)), binding: sample.workspace.binding)
        try sample.send()
        try sample.send("002", amount: "26.00")
        try sample.send("003", amount: "4.00", merchant: "陌生小铺")
        try await f.ledger.processPaymentNotices()
        let journal = try sample.queue
        let book = try await f.ledger.postingBook()
        let active = try #require(book.rules.first)
        #expect(book.usage(for: active).todayFen == 1680)
        #expect(Set(journal.items.compactMap(\.review)) == [.postingDaily, .postingMerchant])
        #expect(try f.data.cashFen == before.cashFen)
        #expect(try await sample.statement(f, bank: true).items.first?.decision == .review(.noticeReversed))
    }

    @Test func unrelatedOrReissuedGrantsCannotAdoptEarlierPayments() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let sample = try await Sample(f, input: .both)
        let before = try f.data
        try sample.send()
        #expect(try sample.queue.items.allSatisfy { $0.policy == nil })
        let book = try await f.ledger.postingBook()
        var draft = try #require(book.rules.first?.draft)
        draft.input = .notices
        try await f.ledger.enablePosting(draft, in: book)
        try sample.send("002", amount: "8.00")
        try await f.ledger.pauseAllPosting(in: f.ledger.postingBook())
        try await f.ledger.enablePosting(draft, in: f.ledger.postingBook())
        try await f.ledger.processPaymentNotices()
        #expect(try f.data.cashFen == before.cashFen)
        #expect(try sample.queue.items.allSatisfy { $0.policy == nil })
    }

    @Test func conflictingBankProofCannotCreateAnotherExpense() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let sample = try await Sample(f)
        try sample.send()
        try await f.ledger.processPaymentNotices()
        let posted = try f.data
        func preview(_ method: String) async throws -> ImportPreview {
            let line = f.bill("PAY-001", "16.80", at: sample.stamp, account: method, merchant: "云朵咖啡")
            return try await f.preview([line], source: .alipay, options: .init(accounts: [method: sample.account]))
        }
        #expect(try await preview("招商银行信用卡(1234)").items.first?.decision == .review(.noticeConflict))
        #expect(try await preview("建行储蓄卡(1234)").items.first?.decision == .review(.noticeConflict))
        #expect(try await preview("招商银行储蓄卡(1234)").matchedCount == 1)
        let statement = try await sample.statement(f, bank: false)
        let cleared = try await f.ledger.previewImport(
            statement.document, options: .init(accounts: ["招行 1234": ""]))
        #expect(cleared.items.first?.decision == .review(.missingAccount))
        let wrong = try await sample.statement(f, bank: true, amount: "18.80")
        #expect(wrong.items.first?.decision == .review(.noticeConflict))
        try await f.ledger.commitImport(wrong)
        let review = try #require(try f.data.imports.pending.first)
        #expect(!review.canRecord && review.noticeTargetID != nil)
        await #expect(throws: ImportError.invalidChoice) {
            try await f.ledger.save {
                try await $0.resolveImport(review, as: .record(.expense, account: sample.account, category: nil))
            }
        }
        #expect(try f.data.cashFen == posted.cashFen)
    }

    @Test func firstVisitNeedsConfirmationBeforeNewPaymentsCanPost() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let sample = try await Sample(f)
        let ledger = f.ledger
        let before = try f.data
        try sample.send(merchant: "秋天面馆")
        try await ledger.processPaymentNotices()
        #expect(try f.data.cashFen == before.cashFen)
        let held = try sample.queue.items
        #expect(held.count == 2 && held.allSatisfy { $0.review == .postingMerchant && $0.policy == nil })
        let ids = Set(held.map(\.id))
        try await ledger.confirmPaymentNotices(ids, scope: ledger.currentRuleScope())
        #expect(try f.data.cashFen == before.cashFen.map { $0 - 1680 })
        await #expect(throws: ImportError.stale) {
            try await ledger.confirmPaymentNotices(ids, scope: ledger.currentRuleScope())
        }
        try sample.send("002", amount: "12.50", merchant: "秋天面馆")
        try await ledger.processPaymentNotices()
        #expect(try f.data.cashFen == before.cashFen.map { $0 - 2930 })
        let book = try await ledger.postingBook()
        let rule = try #require(book.rules.first)
        #expect(book.usage(for: rule).todayFen == 1250)
    }

    @Test func creditSpendingSettlesFromAnExportEvenAfterAnImageAndInboxCleanup() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let sample = try await Sample(f, credit: true)
        let before = try f.data
        try sample.send()
        try await f.ledger.processPaymentNotices()
        try f.ledger.removePaymentNotices(Set(sample.queue.items.map(\.id)), binding: sample.workspace.binding)
        let posted = try f.data
        #expect(posted.cashFen == before.cashFen)
        #expect(posted.creditDebtFen == before.creditDebtFen.map { $0 + 1680 })
        let statement = try await sample.statement(f, bank: false)
        var image = statement.document
        image.fromImage = true
        let line = try #require(image.lines.first)
        let preview = try await f.ledger.previewImport(image, options: .init(reviewReasons: [line.row: .candidate]))
        #expect(preview.duplicates == 1 && preview.importCount == 0)
        let file = try await sample.statement(f, bank: false)
        #expect(file.matchedCount == 1 && file.newCount == 0)
        try await f.ledger.commitImport(file)
        #expect(try f.data.creditDebtFen == posted.creditDebtFen)
    }

    @Test func afterUndoEitherExportGuardsTheOtherAgainstManualDoublePosting() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let sample = try await Sample(f)
        try sample.send()
        try await f.ledger.processPaymentNotices()
        let posted = try f.data
        let batch = try #require(posted.imports.batches.first { $0.fromNotices })
        try await f.ledger.save { try await $0.undoImport(batch.id, expectedRetained: []) }
        try await f.ledger.commitImport(sample.statement(f, bank: false))
        let wallet = try #require(try f.data.imports.pending.first)
        #expect(wallet.canRecord)
        try await f.ledger.save {
            try await $0.resolveImport(wallet, as: .record(.expense, account: sample.account, category: nil))
        }
        try await f.ledger.commitImport(sample.statement(f, bank: true))
        let bank = try #require(try f.data.imports.pending.first)
        let id = try #require(bank.noticeTargetID)
        #expect(!bank.canRecord)
        try await f.ledger.save { try await $0.resolveImport(bank, as: .match(id)) }
        #expect(try f.data.cashFen == posted.cashFen)
        #expect(try f.data.imports.linked[id]?.count == 2)
    }
}
