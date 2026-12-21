import Foundation
import Testing

@testable import folio

@MainActor
struct PaymentNoticePreviewTests {
    private func notice(
        _ app: String, _ title: String, _ body: String, after delay: TimeInterval = 0
    ) throws -> PaymentNotice {
        let time = try #require(StatementValues.date("2025-01-07 13:00:00", excel: false)?.time)
        return try #require(
            PaymentNoticeReader.read(app: app, title: title, body: body, receivedAt: time.addingTimeInterval(delay)))
    }

    @Test func threeWalletsPairWithBankInEitherOrderAndRecheckAgainstExports() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.ledger.save { store in
            let date = try #require(CreditCycle.date("2025-01-01"))
            _ = try await store.addAccount(name: "招行 1234", kind: .bank, openingFen: 500_000, date: date)
            _ = try await store.addAccount(name: "建行 1234", kind: .bank, openingFen: 0, date: date)
        }
        let snapshot = try f.data
        let id = try #require(snapshot.accounts.first { $0.name == "招行 1234" }?.id)
        let payments: [(StatementSource, String, String, String, String)] = [
            (.alipay, "支付宝", "支付宝", "云朵咖啡", "16.80"),
            (.wechat, "微信", "财付通-微信支付", "云朵公交", "3.20"),
            (.unionPay, "云闪付", "云闪付", "云朵超市", "28.00"),
        ]
        var signals = [PaymentNotice]()
        var exports = [StatementDocument]()
        for (i, payment) in payments.enumerated() {
            let (source, app, route, shop, amount) = payment
            let prefix = "2025-01-07 1\(i):00:"
            let body = "支付成功，付款金额：¥\(amount)，商户：\(shop)，支付方式：招商银行储蓄卡(1234)，交易时间：\(prefix)00，交易单号：WALLET-\(i)"
            let bank = "您尾号1234的储蓄卡于\(prefix)40消费人民币\(amount)元，商户：\(route)-\(shop)，银行流水号：BANK-\(i)"
            let title = source == .wechat ? "微信支付" : "支付通知"
            signals.append(try notice(app, title, body))
            signals.append(try notice("招商银行", "交易提醒", bank))
            signals.append(try notice(app, title, body, after: 90))
            exports.append(
                try await f.preview(
                    [
                        f.bill("WALLET-\(i)", amount, at: prefix + "00", account: "招行 1234", merchant: shop)
                    ], source: source
                ).document)
        }
        for order in [signals, Array(signals.reversed())] {
            let plan = try snapshot.previewPaymentNotices(order)
            #expect(plan.replays == 3 && plan.candidates.count == 3)
            #expect(
                plan.candidates.allSatisfy {
                    $0.notices.count == 2 && $0.accountID == id && $0.decision == .review(.manual)
                })
            #expect(Set(plan.candidates.compactMap { $0.notices.first?.category }) == ["餐饮", "交通", "购物"])
        }
        let afterPreview = try f.data
        #expect(afterPreview.revision == snapshot.revision && afterPreview.cashFen == snapshot.cashFen)

        let reconciliation = try await f.ledger.previewReconciliation(exports)
        try await f.ledger.commitReconciliation(reconciliation)
        let updated = try f.data
        let checked = try updated.previewPaymentNotices(signals)
        #expect(
            checked.candidates.count == 3
                && checked.candidates.allSatisfy {
                    if case .recorded(let id) = $0.decision { return updated.entries.contains { $0.id == id } }
                    return false
                })
        #expect(updated.cashFen == snapshot.cashFen.map { $0 - 4800 })
        let changed = try notice(
            "支付宝", "支付成功",
            "金额：18元，商户：云朵咖啡，付款方式：招行(1234)，交易时间：2025-01-07 10:00:00，交易号：WALLET-0")
        #expect(try updated.previewPaymentNotices([changed]).candidates.first?.decision == .review(.conflict))
        let afterCheck = try f.data
        #expect(afterCheck.revision == updated.revision && afterCheck.imports.pending.isEmpty)

        // Once confirmed, a second bank order cannot silently replace the first.
        let original = try await f.preview(
            [f.bill("BANK-0", "16.80", at: "2025-01-07 10:00:40", account: "招行 1234", merchant: "支付宝-云朵咖啡")],
            source: .bank)
        #expect(original.matchedCount == 1)
        try await f.ledger.commitImport(original)
        let different = try notice(
            "招商银行", "交易提醒",
            "您尾号1234的储蓄卡于2025-01-07 10:00:40消费人民币16.80元，商户：支付宝-云朵咖啡，银行流水号：BANK-NEW1")
        let disputed = try f.data.previewPaymentNotices([signals[0], different])
        #expect(disputed.candidates.count == 2 && disputed.candidates.allSatisfy { $0.decision == .review(.conflict) })
        #expect(try f.data.cashFen == updated.cashFen)
    }

    @Test func ambiguousAndIncompleteEvidenceNeverCollapsesTwoPurchases() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.ledger.save { store in
            let date = try #require(CreditCycle.date("2025-01-01"))
            _ = try await store.addAccount(name: "建行(0068)", kind: .bank, openingFen: 0, date: date)
            _ = try await store.addCreditAccount(
                name: "建设银行信用卡(0068)", kind: .creditCard, statementDay: 1, paymentDay: 9, date: date)
        }
        let snapshot = try f.data
        let body = "金额：8元，商户：小熊超市，付款方式：建行储蓄卡(0068)，交易时间：2025-01-07 12:00:00"
        let first = try notice("支付宝", "支付成功", body + "，交易号：BUY-001")
        let second = try notice("支付宝", "支付成功", body + "，交易号：BUY-002")
        let bank = try notice("中国建设银行", "消费成功", body + "，银行流水号：CARD-001")
        let both = try snapshot.previewPaymentNotices([first, second, bank])
        #expect(both.candidates.count == 3 && both.replays == 0)
        #expect(both.candidates.allSatisfy { $0.decision == .review(.candidate) })
        let noID = try notice("支付宝", "支付成功", body)
        let weak = try snapshot.previewPaymentNotices([noID, bank, noID])
        #expect(weak.candidates.count == 3 && weak.replays == 0)
        let copies = try snapshot.previewPaymentNotices([noID, noID])
        #expect(copies.candidates.count == 2 && copies.candidates.allSatisfy { $0.decision == .review(.candidate) })
        let masked = try notice("支付宝", "支付成功", body + "，交易号：****0068")
        let suffix = try notice("支付宝", "支付成功", body + "，交易号：0068")
        #expect(masked.externalID == nil && suffix.externalID == nil)
        #expect(try snapshot.previewPaymentNotices([masked, suffix, bank]).candidates.count == 3)
        let conflict = try notice("支付宝", "支付成功", body.replacingOccurrences(of: "8元", with: "9元") + "，交易号：BUY-001")
        let disputed = try snapshot.previewPaymentNotices([first, conflict, bank])
        #expect(disputed.candidates.count == 3)
        #expect(disputed.candidates.count { $0.decision == .review(.conflict) } == 2)
        let channelOnly = try notice(
            "建设银行", "消费成功",
            body.replacingOccurrences(of: "小熊超市", with: "支付宝") + "，银行流水号：CARD-002")
        let pair = try snapshot.previewPaymentNotices([first, channelOnly])
        #expect(pair.candidates.count == 2 && pair.candidates.allSatisfy { $0.decision == .review(.candidate) })
        let noTime = try notice("支付宝", "支付成功", "金额：8元，付款方式：建行借记卡(0068)，交易号：BUY-003")
        #expect(try snapshot.previewPaymentNotices([noTime]).candidates.first?.decision == .review(.uncertainDate))
        let noKind = try notice("支付宝", "支付成功", "金额：8元，付款方式：建行(0068)")
        #expect(try snapshot.previewPaymentNotices([noKind]).candidates.first?.decision == .review(.missingAccount))
        let credit = try notice("云闪付", "支付成功", "金额：8元，付款方式：建行信用卡(0068)")
        let card = try #require(snapshot.creditAccounts.first?.id)
        #expect(try snapshot.previewPaymentNotices([credit]).candidates.first?.accountID == card)
    }

    @Test func fundingHistoryIsScopedAndDebtPaymentsStaySeparate() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.ledger.save { store in
            let date = try #require(CreditCycle.date("2025-01-01"))
            _ = try await store.addCreditAccount(
                name: "我的花呗", kind: .payLater, statementDay: 1, paymentDay: 9, date: date)
        }
        let salary = try #require(f.data.accounts.first { $0.name == "工资卡" }?.id)
        let method = "工行储蓄卡(2345)"
        let history = try await f.preview(
            [f.bill("PAST-001", "12", account: method)], source: .alipay,
            options: .init(accounts: [method: salary]))
        try await f.ledger.commitImport(history)
        let snapshot = try f.data
        let notices = try [
            notice("支付宝", "支付成功", "金额：18元，付款方式：工商银行借记卡(2345)"),
            notice("云闪付", "支付成功", "金额：16元，付款方式：工行储蓄卡(2345)"),
            notice("支付宝", "支付成功", "金额：21元，付款方式：花呗"),
            notice("支付宝", "花呗还款成功", "还款金额：21元，付款方式：工行储蓄卡(2345)"),
            notice("支付宝", "退款到账", "退款金额：21元，退款单号：RET-100"),
            notice("微信", "微信支付", "转账成功，转账金额：21元，支付方式：零钱"),
        ]
        let rows = try snapshot.previewPaymentNotices(notices).candidates
        #expect(rows.count == 6)
        guard rows.count == 6 else { return }
        #expect(rows[0].accountID == salary && rows[1].decision == .review(.missingAccount))
        #expect(rows[2].accountID == snapshot.creditAccounts.first?.id)
        #expect(rows[3].decision == .review(.repayment) && rows[4].decision == .review(.refund))
        #expect(rows[5].decision == .review(.transfer))
        #expect(try f.data.revision == snapshot.revision)
        try await f.ledger.save { try await $0.undoImport(try #require(snapshot.imports.batches.first?.id)) }
        #expect(try f.data.previewPaymentNotices([notices[0]]).candidates.first?.accountID == nil)
    }
}
