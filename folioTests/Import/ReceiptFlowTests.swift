import Foundation
import GRDB
import Testing

@testable import folio

@MainActor
struct ReceiptFlowTests {
    private func image(
        _ index: Int, platform: StatementSource = .alipay, merchant: String = "蓝湾咖啡", method: String = "工资卡",
        amount: Int64 = 2350, time: String = "09:42:15", reference: String? = nil,
        extra: [String] = [], day: String = "2025-01-07"
    ) -> ReceiptImage {
        let id = reference ?? "20250107012345678\(index)"
        let lines =
            [
                "支付成功", "支付平台 \(platform.name)", "商户 \(merchant)", "实付 ¥\(Yuan.input(amount))", "付款方式 \(method)",
                "付款时间 \(day) \(time)", "交易号 \(id)",
            ] + extra
        return ReceiptImage(
            id: UUID(), jpeg: Data([255, 216, UInt8(index), 255, 217]),
            fingerprint: StatementValues.digest(["receipt", String(index)]), text: lines, redactions: 1, inspected: true
        )
    }

    private func limits(_ fixture: RulesFixture, single: Int64 = 3000, total: Int64 = 10000) throws -> ReceiptLimits {
        let account = try #require(fixture.data.accounts.first { $0.name == "工资卡" })
        return ReceiptLimits(accounts: [account.id], singleFen: single, totalFen: total)
    }

    private func local(_ images: [ReceiptImage], fixture: RulesFixture, authorize: ReceiptLimits? = nil) async throws
        -> ReceiptSession
    {
        let flow = ReceiptSession()
        try flow.prepare(images, in: fixture.ledger, remote: false, limits: authorize)
        let id = try #require(flow.request?.id)
        try await flow.recognize(id, in: fixture.ledger)
        await #expect(throws: ImportError.stale) { try await flow.recognize(id, in: fixture.ledger) }
        return flow
    }

    @Test func aSingleManualPreviewDoesNotWriteCanBeCorrectedAndCannotBeReplayed() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let before = try f.data
        let flow = try await local([image(1)], fixture: f)
        let plan = try #require(flow.plan)
        #expect(plan.newCount == 1 && plan.expenseFen == 2350)
        #expect(plan.items.first?.category == "餐饮")
        #expect(!flow.saved)
        #expect(try f.data.revision == before.revision)
        var edit = try #require(plan.batch.rows.first)
        edit.accountID = try #require(before.accounts.first(where: { $0.name == "备用卡" })?.id)
        edit.category = "学习"
        try await flow.update(edit, in: f.ledger)
        await #expect(throws: ImportError.stale) { try await flow.confirm(plan.id, in: f.ledger) }
        let adjusted = try #require(flow.plan)
        try await flow.confirm(adjusted.id, in: f.ledger)
        #expect(flow.saved)
        let after = try f.data
        let actual = try #require(after.entries.first { $0.memo == "蓝湾咖啡" })
        #expect(actual.accountName == "备用卡" && actual.category == "学习")
        #expect(
            after.imports.batches.first?.fromImages == true && after.imports.batches.first?.authorizedImages == false)
        await #expect(throws: ImportError.stale) { try await flow.confirm(adjusted.id, in: f.ledger) }
    }

    @Test func automaticImportUsesSelectionOrderGlobalCapsAndOnlySelectedAccounts() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let before = try f.data
        let flow = try await local(
            [
                image(1, platform: .wechat, amount: 2500),
                image(2, platform: .alipay, amount: 1800),
                image(3, platform: .bank, amount: 3400),
                image(4, platform: .unionPay, method: "备用卡", amount: 300),
                image(5, platform: .unionPay, amount: 1500),
                image(6, method: "未登记卡", amount: 1200),
            ], fixture: f, authorize: limits(f, total: 4000))
        let plan = try #require(flow.plan)
        #expect(flow.saved && plan.expenseFen == 4000)
        #expect(
            plan.items.map(\.decision) == [
                .post, .review(.imageLimit), .review(.imageLimit), .review(.imageAccount), .post,
                .review(.missingAccount),
            ])
        let after = try f.data
        #expect(after.imports.pending.count == 4)
        #expect(after.imports.batches.filter(\.authorizedImages).count == 4)
        #expect(after.cashFen == before.cashFen.map { $0 - 4000 })
    }

    @Test func exactFileAndImageReplaysAreFreeAndUndoRequiresAnotherReview() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let before = try f.data
        let auto = try limits(f)
        let first = try await local([image(1)], fixture: f, authorize: auto)
        #expect(first.saved)
        let replay = try await local([image(1, amount: 1800)], fixture: f, authorize: auto)
        #expect(replay.plan?.duplicates == 1 && !replay.saved)
        let file = try await f.preview(
            [f.bill("202501070123456781", "23.50", at: "2025-01-07 09:42:15", merchant: "蓝湾咖啡")], source: .alipay)
        #expect(file.duplicates == 1 && file.importCount == 0)
        let batch = try #require(f.data.imports.batches.first { $0.fromImages })
        try await f.ledger.save { try await $0.undoImport(batch.id) }
        let reverted = try f.data
        #expect(reverted.cashFen == before.cashFen)
        let again = try await local([image(1)], fixture: f, authorize: auto)
        #expect(again.plan?.pendingCount == 1 && again.plan?.newCount == 0)
    }

    @Test func chargesWithoutProofAndSimilarSlipsWaitWithoutChangingMoney() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let before = try f.data
        let flow = try await local(
            [
                image(1, amount: 2000),
                image(2, platform: .bank, amount: 2000, time: "09:43:15"),
                image(3, amount: 123, reference: "商户自编号"),
                image(4, amount: 201, time: "10:31"),
                image(5, amount: 299, extra: ["待支付"]),
                image(6, amount: 100, extra: ["商品原价 ¥56.00", "支付失败"]),
            ], fixture: f, authorize: limits(f))
        let plan = try #require(flow.plan)
        #expect(plan.items.prefix(2).allSatisfy { $0.decision == .review(.candidate) })
        #expect(plan.newCount == 0 && plan.pendingCount == 5 && flow.failures.keys.sorted() == [6])
        #expect(try f.data.cashFen == before.cashFen)
    }

    @Test func aUserRuleWinsOverAGenericHintAndRecordsItsOwnUndoableReceipt() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        let flow = try await local([image(1, platform: .wechat, merchant: "云朵小铺")], fixture: f, authorize: limits(f))
        let rule = try #require(flow.plan?.notice(row: 1))
        let entry = try #require(f.data.entries.first { $0.amountFen == 2350 })
        #expect(rule.applies && entry.classification?.categoryID == "tea")
        let book = try await f.ledger.ruleBook()
        #expect(book.versions.first?.usedFen == 2350)
    }

    @Test func receiptImportsInvalidateAnswersPauseFundingOnExceptionsAndUndoCleanly() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.ledger.save { try await $0.savePlanning(.init(dailyFloorFen: 5000)) }
        try await f.activate()
        let permission = try limits(f)
        let chat = QuestionSession()
        func ask() async throws -> FundingPlan {
            await chat.ask("本期最多能存多少钱？", in: f.ledger)
            guard case .plan(let plan) = chat.history(in: f.ledger).last?.response else { throw AgentFailure.failed }
            return plan
        }
        let before = try await ask()
        let photo = image(1, platform: .wechat, merchant: "云朵小铺")
        let posted = try await local([photo], fixture: f, authorize: permission)
        #expect(posted.saved && posted.plan?.notice(row: 1)?.applies == true)
        #expect(chat.history(in: f.ledger).isEmpty)
        let batch = try #require(f.data.imports.batches.first { $0.fromImages })
        let after = try await ask()
        #expect(after.savingsFen == before.savingsFen - 2350)
        let replay = try await local([photo], fixture: f, authorize: permission)
        #expect(!replay.saved && replay.plan?.duplicates == 1)
        #expect(try await ask().savingsFen == after.savingsFen)
        let anomaly = image(2, amount: 1530, reference: "缺少平台单号")
        _ = try await local([anomaly], fixture: f, authorize: permission)
        let blocked = try await ask()
        #expect(!blocked.canAllocate && blocked.pendingCount == 1 && blocked.maximumFen == nil)
        let pending = try #require(f.data.imports.batches.first { $0.fromImages && $0.pending == 1 })
        try await f.ledger.save { try await $0.undoImport(pending.id) }
        #expect(try await ask().savingsFen == after.savingsFen)
        let active = try f.data
        let keep = try await f.ledger.retainedImportEntries(batch.id, revision: active.revision)
        #expect(keep.isEmpty)
        let request = UUID()
        for _ in 0..<2 {
            try await f.ledger.save { try await $0.undoImport(batch.id, requestID: request, expectedRetained: keep) }
        }
        let restored = try await ask()
        #expect(restored.savingsFen == before.savingsFen)
        #expect(try await f.ledger.actionBook().history.first?.undone == true)
        #expect(try await f.ledger.ruleBook().versions.first?.usedFen == 2350)
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func extraBankEvidenceStillProtectsThePurchaseAndItsAutomaticCategory() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        let photo = image(1, platform: .wechat, merchant: "云朵小铺")
        _ = try await local([photo], fixture: f, authorize: limits(f))
        let owner = try #require(f.data.imports.batches.first { $0.fromImages })
        let entry = try #require(f.data.entries.first { $0.amountFen == 2350 })
        let before = try f.data.cashFen
        _ = try await local([image(2, platform: .bank, merchant: "云朵小铺")], fixture: f, authorize: limits(f))
        let bank = try #require(f.data.imports.pending.first { $0.source == .bank })
        try await f.ledger.save { try await $0.resolveImport(bank, as: .match(entry.id)) }
        let protected = try await f.ledger.retainedImportEntries(owner.id, revision: f.data.revision)
        #expect(protected == [entry.id])
        await #expect(throws: ImportError.stale) {
            try await f.ledger.save { try await $0.undoImport(owner.id, expectedRetained: []) }
        }
        try await f.ledger.save { try await $0.undoImport(owner.id, expectedRetained: protected) }
        let after = try f.data
        #expect(
            after.cashFen == before && after.entries.first { $0.id == entry.id }?.classification?.categoryID == "tea")
        #expect(try await f.ledger.actionBook().history.first?.undone == false)
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func aFailedReceiptReversalKeepsTheCategoryAndTheChargeTogether() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        _ = try await local([image(1, platform: .wechat, merchant: "云朵小铺")], fixture: f, authorize: limits(f))
        let owner = try #require(f.data.imports.batches.first { $0.fromImages })
        let before = try f.data.cashFen
        try await f.ledger.save { store in
            try await store.queue.write { db in
                try db.execute(
                    sql: """
                        CREATE TEMP TRIGGER stop_image_undo BEFORE INSERT ON transactions WHEN NEW.kind='reversal'
                        BEGIN SELECT RAISE(ABORT,'injected reversal failure'); END;
                        """)
            }
        }
        await #expect(throws: DatabaseError.self) {
            try await f.ledger.save { try await $0.undoImport(owner.id, expectedRetained: []) }
        }
        await f.ledger.load()
        let after = try f.data
        #expect(after.imports.batches.first { $0.id == owner.id }?.undone == false)
        #expect(
            after.cashFen == before && after.entries.first { $0.amountFen == 2350 }?.classification?.categoryID == "tea"
        )
        #expect(try await f.ledger.actionBook().history.first?.undone == false)
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func independentlyClassifiedFileImportsKeepTheirExistingProtection() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        try await f.post([f.bill("FILE-RULE-01", "23.50")])
        let active = try f.data
        let entry = try #require(active.entries.first { $0.amountFen == 2350 })
        let batch = try #require(active.imports.linked[entry.id]?.first?.batchID)
        let protected = try await f.ledger.retainedImportEntries(batch, revision: active.revision)
        #expect(protected == [entry.id])
    }

    @Test func recentReceiptsTeachOnlyTheRecordedPaceAndNeverCountAReplayedPhoto() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.ledger.save { try await $0.savePlanning(.init(dailyFloorFen: 500)) }
        let now = Date()
        let photos = try [7, 4, 1].map { age in
            let date = try #require(Calendar.current.date(byAdding: .day, value: -age, to: now))
            return image(age, day: BusinessDay.local(date))
        }
        let execution = try await local(photos, fixture: f, authorize: limits(f))
        #expect(execution.plan?.newCount == 3 && execution.plan?.expenseFen == 7050)
        _ = try await local([photos[0]], fixture: f, authorize: limits(f))
        let basis = try await AgentCoordinator.funding(in: f.data, limitFen: 3000)
        #expect(basis.pace.dailyFen == 1008 && basis.pace.frequentMerchant == "蓝湾咖啡")
        #expect(basis.pace.merchantCount == 3 && basis.pace.merchantFen == 7050)
        let measured = try FundingPlan(.balanced, basis: basis)
        let maximum = try FundingPlan(.maximum, basis: basis)
        #expect(measured.spendingFen == 30 * 1008 && maximum.spendingFen == 30 * 500)
        #expect(maximum.savingsFen - measured.savingsFen == 30 * 508)
    }

    @Test func creditDrawsOnHuabeiWithoutDebitingTheBankOrExceedingTheLine() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.ledger.save { db in
            try await db.addCreditAccount(
                name: "我的花呗", kind: .payLater, limitFen: 3000, statementDay: 1, paymentDay: 10,
                date: CreditCycle.date("2025-01-01"))
        }
        let before = try f.data
        let card = try #require(before.creditAccounts.first)
        let policy = ReceiptLimits(accounts: [card.id], singleFen: 3000, totalFen: 8000)
        let flow = try await local(
            [
                image(1, method: "花呗", amount: 2100), image(2, platform: .unionPay, method: "花呗", amount: 1400),
            ], fixture: f, authorize: policy)
        let after = try f.data
        #expect(after.cashFen == before.cashFen && after.creditDebtFen == 2100)
        #expect(flow.plan?.items.last?.decision == .review(.overLimit))
    }

    @Test func invalidPermissionsStaleLedgerAndRepeatedSelectionDoNotWrite() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let flow = ReceiptSession()
        let invalid = ReceiptLimits(accounts: [], singleFen: 1, totalFen: 1)
        #expect(throws: ImportError.invalidChoice) {
            try flow.prepare([image(1)], in: f.ledger, remote: false, limits: invalid)
        }
        #expect(throws: ImportError.invalidChoice) {
            try flow.prepare([image(1), image(1)], in: f.ledger, remote: false)
        }
        try flow.prepare([image(1)], in: f.ledger, remote: false, limits: limits(f))
        let id = try #require(flow.request?.id)
        await f.ledger.load()
        await #expect(throws: ImportError.stale) { try await flow.recognize(id, in: f.ledger) }
        let another = try await local([image(1)], fixture: f)
        let preview = try #require(another.plan)
        f.ledger.invalidateRules()
        await #expect(throws: ImportError.stale) { try await another.confirm(preview.id, in: f.ledger) }
        #expect(try f.data.imports.batches.allSatisfy { !$0.fromImages })
    }

    @Test func failureInsideSecondProviderRollsBackTheFirstProvider() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.ledger.save { store in
            try await store.queue.write { db in
                try db.execute(
                    sql: """
                        CREATE TEMP TRIGGER fail_second BEFORE INSERT ON import_batches WHEN NEW.provider='wechat'
                        BEGIN SELECT RAISE(ABORT,'injected write failure'); END;
                        """)
            }
        }
        let before = try f.data
        await #expect(throws: (any Error).self) {
            try await local([image(1), image(2, platform: .wechat, amount: 1800)], fixture: f, authorize: limits(f))
        }
        await f.ledger.load()
        let after = try f.data
        #expect(before.cashFen == after.cashFen && before.imports.batches.count == after.imports.batches.count)
        #expect(after.entries.count == before.entries.count && after.imports.pending.isEmpty)
    }

    @Test func remoteOnlySuggestsAndNeverOverridesContradictoryLocalEvidence() async throws {
        let fixture = try ModelFixture()
        _ = try await fixture.add(key: "fixture-only")
        let ledger = LedgerSession(file: fixture.file, modelTransport: ModelUITestTransport())
        defer { fixture.finish(ledger) }
        await ledger.load()
        try await ledger.save { store in
            try await store.addAccount(
                name: "工资卡", kind: .bank, openingFen: 100000, date: CreditCycle.date("2025-01-01"))
        }
        guard case .ready(let data) = ledger.state else { throw ImportError.stale }
        let bank = try #require(data.accounts.first)
        try await ledger.models.reload()
        let service = try #require(ledger.models.settings?.profiles.first)
        let binding = try #require(ledger.modelBinding)
        try await ledger.models.edit(
            .permission(
                .init(
                    profileID: service.id, binding: binding, fields: .counts, allowsReceiptImages: true)))
        let limits = ReceiptLimits(accounts: [bank.id], singleFen: 3000, totalFen: 5000)
        let flow = ReceiptSession()
        func receipt(_ index: Int, amount: Int64) -> ReceiptImage {
            let original = image(index, amount: amount, time: "00:00:01")
            return ReceiptImage(
                id: original.id, jpeg: original.jpeg, fingerprint: original.fingerprint,
                text: original.text.map { $0.replacingOccurrences(of: "2025-01-07", with: BusinessDay.local(Date())) },
                redactions: 1, inspected: true)
        }
        try flow.prepare([receipt(1, amount: 9900)], in: ledger, remote: true, limits: limits)
        try await flow.recognize(#require(flow.request?.id), in: ledger)
        #expect(flow.plan?.items.first?.decision == .review(.imageCheck))
        guard case .ready(let waiting) = ledger.state else { throw ImportError.stale }
        #expect(waiting.cashFen == 100000 && waiting.imports.pending.count == 1)
        try await ledger.save { try await $0.resolveImport(waiting.imports.pending[0], as: .ignore) }
        try flow.prepare([receipt(2, amount: 2350)], in: ledger, remote: true, limits: limits)
        try await flow.recognize(#require(flow.request?.id), in: ledger)
        #expect(flow.saved && flow.plan?.newCount == 1)
        #expect(ledger.models.settings?.month.attempts == 2)
        guard case .ready(let posted) = ledger.state else { throw ImportError.stale }
        #expect(posted.cashFen == 97650)
        #expect(posted.entries.first?.category == "餐饮")
    }

    @Test func refundIsOnlyACandidateUntilLinkedToTheActualPurchase() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let initial = try f.data.cashFen
        let permission = try limits(f)
        _ = try await local([image(1)], fixture: f, authorize: permission)
        let refund = ReceiptImage(
            id: UUID(), jpeg: Data(), fingerprint: StatementValues.digest(["refund"]),
            text: [
                "退款成功", "支付平台 支付宝", "商户 蓝湾咖啡", "实际退款 ¥6.40", "原订单金额 ¥23.50", "退款去向 工资卡",
                "退款时间 2025-01-08 08:24:03", "退款单号 202501081234567890",
            ],
            redactions: 1, inspected: true)
        let flow = try await local([refund], fixture: f, authorize: permission)
        #expect(flow.plan?.items.first?.decision == .review(.refund))
        let pending = try f.data
        #expect(pending.cashFen == initial.map { $0 - 2350 })
        let row = try #require(pending.imports.pending.first)
        let expense = try #require(pending.entries.first { $0.amountFen == 2350 })
        try await f.ledger.save { try await $0.resolveImport(row, as: .refund(expense: expense.id)) }
        let paid = try f.data
        #expect(paid.cashFen == initial.map { $0 - 1710 })
        #expect(paid.imports.pending.isEmpty)
    }

    @Test func conflictingAccountsAndExplicitForeignCurrenciesCannotSpendAGrant() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let before = try f.data
        let flow = try await local(
            [
                image(1, amount: 1010, extra: ["支付账户 备用卡"]),
                image(2, amount: 1020, extra: ["交易币别 THB"]),
                image(3, amount: 1030, extra: ["货币 泰铢"]),
                image(4, amount: 1040, extra: ["交易账户 备用卡"]),
            ], fixture: f, authorize: limits(f))
        #expect(flow.plan?.newCount ?? 0 == 0)
        let after = try f.data
        #expect(after.cashFen == before.cashFen && after.entries.count == before.entries.count)
        #expect(flow.failures.count + (flow.plan?.pendingCount ?? 0) == 4)
    }

    @Test func extendedReviewWindowRequiresTheSameMerchantAndStopsAfterTenMinutes() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let csv = try await f.preview([f.bill("202501070123456782", "23.50", merchant: "蓝湾咖啡")])
        let row = try #require(csv.items.first?.line)
        #expect(row.nearReceipt(row.date.addingTimeInterval(120), merchant: "其他商家"))
        #expect(!row.nearReceipt(row.date.addingTimeInterval(121), merchant: "其他商家"))
        #expect(row.nearReceipt(row.date.addingTimeInterval(-600), merchant: "蓝湾咖啡"))
        #expect(!row.nearReceipt(row.date.addingTimeInterval(601), merchant: "蓝湾咖啡"))
    }

    @Test func delayedBankProofAcrossMidnightIsNotAnotherPurchaseInTheSameBatch() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let before = try f.data
        let flow = try await local(
            [
                image(1, time: "23:58:59"),
                image(2, platform: .bank, time: "00:01:00", day: "2025-01-08"),
            ], fixture: f, authorize: limits(f))
        #expect(flow.plan?.items.map(\.decision) == [.review(.candidate), .review(.candidate)])
        #expect(try f.data.cashFen == before.cashFen)
    }

    @Test(arguments: [true, false])
    func crossMidnightReceiptAndStatementRequireReviewInEitherOrder(photoFirst: Bool) async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let initial = try f.data
        let photo = image(1, platform: .bank, time: "00:01:00", day: "2025-01-08")
        let rows = [f.bill("202501070123456782", "23.50", at: "2025-01-07 23:58:59", merchant: "蓝湾咖啡")]
        if photoFirst {
            _ = try await local([photo], fixture: f, authorize: limits(f))
            let csv = try await f.preview(rows, source: .alipay)
            #expect(csv.items.first?.decision == .review(.candidate))
            try await f.ledger.commitImport(csv)
        } else {
            try await f.ledger.commitImport(f.preview(rows, source: .alipay))
            let result = try await local([photo], fixture: f, authorize: limits(f))
            #expect(result.plan?.items.first?.decision == .review(.candidate))
        }
        let after = try f.data
        #expect(after.cashFen == initial.cashFen.map { $0 - 2350 })
        #expect(after.entries.count == initial.entries.count + 1 && after.imports.pending.count == 1)
    }

    @Test func aLaterStatementMustNotChargeAnImageWithOneDifferentDigitAgain() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        _ = try await local([image(1)], fixture: f, authorize: limits(f))
        let before = try f.data
        let csv = try await f.preview(
            [f.bill("202501070123456782", "23.50", at: "2025-01-07 09:42:15", merchant: "蓝湾咖啡")], source: .alipay)
        #expect(csv.items.first?.decision == .review(.candidate))
        try await f.ledger.commitImport(csv)
        let after = try f.data
        #expect(after.cashFen == before.cashFen && after.entries.count == before.entries.count)
        #expect(after.imports.pending.count == 1)
    }

    @Test func aPastCorrectionCannotOverrideThePrintedAccountInAutomaticMode() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let other = try #require(f.data.accounts.first(where: { $0.name == "备用卡" })?.id)
        let manual = try await local([image(1)], fixture: f)
        var row = try #require(manual.plan?.batch.rows.first)
        row.accountID = other
        try await manual.update(row, in: f.ledger)
        try await manual.confirm(try #require(manual.plan?.id), in: f.ledger)
        let before = try f.data
        let permission = ReceiptLimits(accounts: [other], singleFen: 3000, totalFen: 3000)
        let flow = try await local([image(2, amount: 1800)], fixture: f, authorize: permission)
        #expect(flow.plan?.pendingCount == 1)
        #expect(try f.data.cashFen == before.cashFen)
    }

    @Test func originalStatementAndChangedPhotoIDsCannotProduceTwoCharges() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ref = "202501070123456781"
        let csv = try await f.preview(
            [f.bill(ref, "23.50", at: "2025-01-07 09:42:15", merchant: "蓝湾咖啡")], source: .alipay)
        try await f.ledger.commitImport(csv)
        let before = try f.data
        let flow = try await local([image(1), image(2, time: "09:42:25")], fixture: f, authorize: limits(f))
        #expect(flow.plan?.duplicates == 1)
        #expect(flow.plan?.items.last?.decision == .review(.candidate))
        let after = try f.data
        #expect(after.cashFen == before.cashFen && after.entries.count == before.entries.count)
        #expect(after.imports.pending.count == 1)
    }
}
