import AppIntents
import Foundation
import Testing

@testable import folio

@MainActor
struct PaymentNoticeShortcutTests {
    private let wallet = "支付成功，金额：16.80元，商户：云朵咖啡，支付方式：招行储蓄卡(1234)，交易时间：2025-01-07 10:00:00，交易单号：PAY-9001"
    private let bank = "您尾号1234的储蓄卡于2025-01-07 10:00:05通过支付宝消费人民币16.80元，商户：云朵咖啡，余额9,876.54元，银行流水号：BANK-9001"

    @Test func coldDeliveryOnlyStoresAuthorizedSanitizedEvidence() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.ledger.save { store in
            let date = try #require(CreditCycle.date("2025-01-01"))
            _ = try await store.addAccount(name: "招行 1234", kind: .bank, openingFen: 500_000, date: date)
        }
        let snapshot = try f.data
        let workspace = try f.ledger.reviewWorkspace(for: snapshot.revision)
        let file = PaymentNoticeJournal.file(in: workspace)
        let cold = LedgerSession(file: f.file)
        defer { cold.lock() }

        func send(_ origin: PaymentNoticeOrigin, _ app: String, _ body: String, _ date: Date = .now) throws -> Bool {
            try cold.receivePaymentNotice(
                from: origin, app: app, title: "交易提醒", body: body, deliveredAt: date)
        }
        #expect(try !send(.alipay, "支付宝", wallet))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try f.ledger.setNoticeSource(.alipay, enabled: true, binding: workspace.binding)
        #expect(try !send(.cmb, "招商银行", bank))
        #expect(try !send(.alipay, "招商银行", bank))
        #expect(try !send(.alipay, "支付宝", wallet + "，验证码：234567"))
        #expect(try send(.alipay, "支付宝", wallet))
        #expect(try !send(.alipay, "支付宝", wallet))
        try f.ledger.setNoticeSource(.cmb, enabled: true, binding: workspace.binding)
        #expect(try !send(.ccb, "中国建设银行", bank))
        #expect(try send(.cmb, "招商银行", bank))
        if case .loading = cold.state {} else { Issue.record("Background receipt opened the ledger") }
        #expect(cold.shortcut == nil && cold.paymentInbox.rows.isEmpty)
        let stored = try PaymentNoticeJournal.read(in: workspace)
        #expect(stored.items.count == 2 && stored.sources == [.alipay, .cmb])
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!["9,876", "您尾号", "BANK-9001", "PAY-9001", "234567"].contains(where: text.contains))
        #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let plan = try snapshot.previewPaymentNotices(stored.items.map(\.notice))
        #expect(plan.candidates.count == 1 && plan.candidates.first?.notices.count == 2)
        #expect(plan.candidates.first?.accountID == snapshot.accounts.first { $0.name == "招行 1234" }?.id)
        #expect(try f.data.revision == snapshot.revision)
        let earlier = Date.now
        try f.ledger.setNoticeSource(.alipay, enabled: false, binding: workspace.binding)
        #expect(try PaymentNoticeJournal.read(in: workspace).items.map(\.origin) == [.cmb])
        try f.ledger.setNoticeSource(.alipay, enabled: true, binding: workspace.binding)
        #expect(try !send(.alipay, "支付宝", wallet, earlier))
        #expect(try send(.alipay, "支付宝", wallet))
        try f.ledger.removePaymentNotices(Set(stored.items.map(\.id).suffix(1)), binding: workspace.binding)
        #expect(try PaymentNoticeJournal.read(in: workspace).items.map(\.origin) == [.alipay])
    }

    @Test func lockMaskAndReplacementRetireTheOldDeliveryPath() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let workspace = try f.ledger.reviewWorkspace(for: f.data.revision)
        try f.ledger.setNoticeSource(.wechat, enabled: true, binding: workspace.binding)
        func receive(_ ledger: LedgerSession, _ title: String) throws -> Bool {
            try ledger.receivePaymentNotice(
                from: .wechat, app: "微信", title: title, body: "支付成功，付款金额：¥6.00，支付方式：零钱", deliveredAt: .now)
        }
        #expect(try !receive(f.ledger, "朋友群"))
        f.ledger.preferences.set(true, forKey: "maskAmounts")
        #expect(try !receive(f.ledger, "微信支付"))
        f.ledger.preferences.set(false, forKey: "maskAmounts")
        #expect(try receive(f.ledger, "微信支付"))
        await f.ledger.lock().value
        #expect(try !receive(f.ledger, "微信支付"))
        #expect(f.ledger.paymentInbox.rows.isEmpty && f.ledger.paymentInbox.sources.isEmpty)
        try AgentWorkspace.invalidate(beside: f.file)
        #expect(!FileManager.default.fileExists(atPath: PaymentNoticeJournal.file(in: workspace).path))
        let fresh = LedgerSession(file: f.file)
        defer { fresh.lock() }
        #expect(try !receive(fresh, "微信支付"))
        #expect(try AgentWorkspace.existing(beside: f.file) == nil)
        await fresh.load()
        let replacement = try #require(try fresh.noticeWorkspace())
        #expect(replacement.binding != workspace.binding)
        #expect(try !receive(fresh, "微信支付"))
        #expect(try PaymentNoticeJournal.read(in: replacement).sources.isEmpty)
        #expect(throws: ImportError.stale) {
            try fresh.setNoticeSource(.wechat, enabled: true, binding: workspace.binding)
        }
    }

    @Test func fullQueueKeepsUnreviewedItemsAndExpiresOldHints() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let workspace = try f.ledger.reviewWorkspace(for: f.data.revision)
        let start = Date.now
        var local = PaymentNoticeJournal(binding: workspace.binding)
        local.set(.unionPay, enabled: true, now: start)
        #expect(!local.allows(.unionPay, deliveredAt: start, now: start.addingTimeInterval(86401)))
        #expect(!local.allows(.unionPay, deliveredAt: start.addingTimeInterval(1), now: start))
        for i in 0...PaymentNoticePreview.maximumCount {
            let notice = try #require(
                PaymentNoticeReader.read(
                    app: "云闪付", title: "支付成功", body: "金额：\(i + 1)元，支付方式：建行储蓄卡(1234)", receivedAt: start))
            let accepted = local.append(notice, from: .unionPay, now: start)
            #expect(accepted == (i < PaymentNoticePreview.maximumCount))
        }
        #expect(local.items.count == 64 && local.items.first?.notice.amountFen == 100 && local.overflow == [.unionPay])
        try local.persist(in: workspace)
        let expired = try PaymentNoticeJournal.read(in: workspace, now: start.addingTimeInterval(31 * 86400))
        #expect(expired.items.isEmpty && expired.sources == [.unionPay])
    }
}
