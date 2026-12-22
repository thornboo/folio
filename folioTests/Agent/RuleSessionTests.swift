import Foundation
import GRDB
import Testing

@testable import folio

/// The dates are historical fixtures. Device time is injected into the rule
/// gate only, never into the parser, the ledger amounts, or the provider code.
@MainActor
struct RulesFixture {
    let ledger: LedgerSession
    let file: URL

    init() async throws {
        file = URL.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "ledger.sqlite")
        ledger = LedgerSession(file: file)
        await ledger.load()
        try await ledger.save { store in
            let start = try #require(CreditCycle.date("2025-01-01"))
            _ = try await store.addAccount(name: "工资卡", kind: .bank, openingFen: 500_000, date: start)
            _ = try await store.addAccount(name: "备用卡", kind: .bank, openingFen: 0, date: start)
            try await store.queue.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO categories(id,name,kind,parent_id) VALUES
                            ('meal','餐饮','expense',NULL), ('trip','出差','expense',NULL),
                            ('tea','饮品','expense','meal'),('other','饮品','expense','trip');
                        """)
            }
            try await AgentTestLedger.load(
                ["2025-01-02 10:00:00,云朵小铺,支出,12.50,工资卡,成功,BASE-001"], into: store)
        }
        try setTime("2025-01-05 12:00:00")
    }

    func finish() {
        let closing = ledger.lock()
        let folder = file.deletingLastPathComponent()
        Task {
            await closing.value
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func setTime(_ value: String, reliable: Bool = true) throws {
        let date = try #require(StatementValues.date(value, excel: false)?.time)
        ledger.ruleClock.fixture = { RuleClock.Reading(seconds: Int64(date.timeIntervalSince1970), reliable: reliable) }
    }

    var data: LedgerSnapshot {
        get throws {
            guard case .ready(let snapshot) = ledger.state else { throw AgentFailure.stale }
            return snapshot
        }
    }

    func plan(
        single: Int64 = 3000, monthly: Int64 = 3000, category: String = "tea", days: Int = 90, merchant: String = "云朵小铺"
    ) async throws -> RulePreview {
        let book = try await ledger.ruleBook()
        let source = try #require(book.sources.first { $0.merchant == merchant && $0.accountName == "工资卡" })
        let target = try #require(book.categories.first { $0.id == category })
        return try book.preview(
            RuleDraft(source: source, category: target, singleFen: single, monthlyFen: monthly, days: days))
    }

    func activate() async throws {
        try await ledger.enableRule(plan())
        try setTime("2025-01-08 12:00:00")
    }

    func bill(
        _ key: String, _ cost: String, at time: String = "2025-01-07 12:00:00",
        account: String = "工资卡", merchant: String = "云朵小铺"
    ) -> String { "\(time),\(merchant),支出,\(cost),\(account),成功,\(key)" }

    func preview(
        _ lines: [String], source: StatementSource = .wechat, alias: String = "", options: ImportOptions = .init()
    ) async throws -> ImportPreview {
        let text = (["交易时间,商户,收支,金额,支付方式,交易状态,流水号"] + lines).joined(separator: "\n")
        let document = try StatementReader.decode(Data(text.utf8), format: "csv", preferredSource: source, alias: alias)
        return try await ledger.previewImport(document, options: options)
    }

    func post(_ lines: [String]) async throws {
        try await ledger.commitImport(preview(lines))
    }

    func undo(_ receipt: AgentReceipt) async throws {
        let decisions = AgentDecisionSession()
        try await decisions.load(from: ledger)
        try decisions.prepareUndo([receipt.id], in: ledger)
        try await decisions.confirm(#require(decisions.preview?.id), in: ledger)
    }
}

@MainActor
struct RuleSessionTests {
    @Test func enablingIsProspectiveAndRevisingSharesTheMonthlyAllowance() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        let plan = try await f.plan()
        #expect(plan.hits == 1 && plan.samples.count == 1)
        #expect(try await f.preview([f.bill("NO-1", "16.80")]).automaticCount == 0)
        try await ledger.enableRule(plan)
        await #expect(throws: AgentFailure.stale) { try await ledger.enableRule(plan) }
        #expect(try f.data.entries.first?.category == nil)
        try f.setTime("2025-01-08 12:00:00")
        let first = try await f.preview([f.bill("TEA-1", "16.80")])
        #expect(first.automaticCount == 1)
        #expect(try await ledger.actionBook().history.isEmpty)
        try await ledger.commitImport(first)
        let posted = try #require(try f.data.entries.first { $0.amountFen == 1680 })
        #expect(posted.category == "餐饮 / 饮品" && posted.classification?.categoryID == "tea")
        #expect(posted.classification?.locked == false && posted.classification?.agentAssigned == true)
        #expect(try f.data.cashFen == 497_070)

        let revision = try await f.plan(category: "other")
        #expect(revision.remainingFen == 1320 && revision.previous?.revision == 1)
        try await ledger.enableRule(revision)
        try f.setTime("2025-01-12 12:00:00")
        let next = try await f.preview([
            f.bill("TEA-2", "13.21", at: "2025-01-09 10:00:00"),
            f.bill("TEA-3", "13.20", at: "2025-01-10 10:00:00"),
            f.bill("TEA-4", "0.01", at: "2025-01-11 10:00:00"),
        ])
        #expect(next.automaticCount == 1)
        try await ledger.commitImport(next)
        let data = try f.data
        #expect(data.entries.first { $0.amountFen == 1320 }?.category == "出差 / 饮品")
        #expect(data.entries.filter { $0.category == nil }.count == 3)
        let book = try await ledger.ruleBook()
        #expect(book.versions.count == 1 && book.versions.first?.usedFen == 3000)
        #expect(book.versions.first?.revision == 2)
        #expect(try await ledger.actionBook().history.count == 2)
        #expect(data.cashFen == 494_428 && data.creditDebtFen == 0)
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func undoReimportAndReactivationNeverReturnQuotaOrReapplyTheSameSource() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        let ledger = f.ledger
        let purchase = [f.bill("ONE-1", "16.80")]
        try await f.post(purchase)
        let receipt = try #require(try await ledger.actionBook().history.first)
        #expect(receipt.rule?.revision == 1 && receipt.rule?.merchant == "云朵小铺")
        let book = try await ledger.ruleBook()
        try await ledger.pauseRule(#require(book.versions.first), in: book)
        try await f.undo(receipt)
        let undone = try f.data
        #expect(undone.entries.allSatisfy { $0.category == nil } && undone.cashFen == 497_070)
        let batch = try #require(undone.imports.linked[receipt.transactionID]?.first?.batchID)
        try await ledger.save { try await $0.undoImport(batch) }
        #expect(try f.data.cashFen == 498_750)
        try await ledger.enableRule(f.plan())
        try f.setTime("2025-01-10 12:00:00")
        let fresh = try await f.preview(purchase)
        #expect(fresh.newCount == 1 && fresh.automaticCount == 0)
        try await ledger.commitImport(fresh)
        #expect(try await ledger.ruleBook().versions.first?.usedFen == 1680)
        #expect(try await ledger.actionBook().history.first?.undone == true)
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func differentScopesHintsHistoricalDatesAndExplicitClearsAreExcluded() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        let match = [f.bill("PROBE-1", "1")]
        #expect(try await f.preview(match).automaticCount == 1)
        #expect(try await f.preview(match, source: .alipay).automaticCount == 0)
        #expect(try await f.preview(match, alias: "家庭").automaticCount == 0)
        let rows = [
            f.bill("A-1", "1", account: "备用卡"), f.bill("A-2", "1", merchant: "云朵小铺二店"),
            f.bill("A-3", "30.01"), f.bill("A-4", "1", at: "2025-01-05 12:00:00"),
            f.bill("A-5", "1", at: "2025-01-05 11:59:59"), f.bill("A-6", "1", at: "2025-01-05"),
            f.bill("A-7", "1", at: "2025-01-09 12:00:00"), f.bill("A-8", "1", merchant: "云朵小铺••••"),
        ]
        #expect(try await f.preview(rows).automaticCount == 0)
        let row = try #require(try await f.preview(match).items.first?.line.row)
        var options = ImportOptions()
        options.categories[row] = "餐饮"
        #expect(try await f.preview(match, options: options).automaticCount == 0)
        options.categories[row] = ""
        let clear = try await f.preview(match, options: options)
        #expect(clear.automaticCount == 0)
        try await f.ledger.commitImport(clear)
        let entry = try #require(try f.data.entries.first { $0.amountFen == 100 })
        #expect(entry.category == nil && entry.classification?.locked == true)
        #expect(try await f.ledger.actionBook().history.isEmpty)
    }

    @Test func crossingMonthOrExpiryRequiresFreshImportConsent() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        try await f.activate()
        try await f.post([f.bill("JAN-1", "16.80")])
        let pending = try await f.preview([f.bill("JAN-2", "8.20")])
        #expect(pending.automaticCount == 1)
        try f.setTime("2025-02-02 12:00:00")
        await #expect(throws: ImportError.stale) { try await ledger.commitImport(pending) }
        #expect(try f.data.entries.count == 2)
        let fresh = try await f.preview([f.bill("JAN-3", "30.00")])
        #expect(fresh.automaticCount == 1)
        try await ledger.commitImport(fresh)
        let history = try await ledger.actionBook().history
        #expect(Set(history.compactMap { $0.rule?.cycleStart }) == ["2025-01-01", "2025-02-01"])
        #expect(try await ledger.ruleBook().versions.first?.usedFen == 3000)
        try f.setTime("2025-04-04 12:00:00")
        let almost = try await f.preview([f.bill("APR-1", "2.70", at: "2025-04-02 15:00:00")])
        #expect(almost.automaticCount == 1)
        try f.setTime("2025-04-06 12:00:00")
        await #expect(throws: ImportError.stale) { try await ledger.commitImport(almost) }
        let expired = try await ledger.ruleBook()
        #expect(expired.status(try #require(expired.versions.first)) == .expired)
        #expect(try await f.preview([f.bill("APR-1", "2.70")]).automaticCount == 0)
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func interruptedPreviewsCannotWriteAndMaskingDoesNotPreventManualImport() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        let stale = try await f.plan()
        ledger.invalidateRules()
        await #expect(throws: AgentFailure.stale) { try await ledger.enableRule(stale) }
        let old = try await f.plan()
        try f.setTime("2025-01-05 12:05:00")
        await #expect(throws: AgentFailure.stale) { try await ledger.enableRule(old) }
        try await f.activate()
        let bills = [f.bill("LOCK-1", "3.30")]
        let first = try await f.preview(bills)
        await ledger.lock().value
        await ledger.load()
        await #expect(throws: ImportError.stale) { try await ledger.commitImport(first) }
        let second = try await f.preview(bills)
        #expect(second.automaticCount == 1)
        ledger.preferences.set(true, forKey: "maskAmounts")
        defer { ledger.preferences.set(false, forKey: "maskAmounts") }
        await #expect(throws: ImportError.stale) { try await ledger.commitImport(second) }
        await #expect(throws: AgentFailure.stale) { _ = try await ledger.ruleBook() }
        let manual = try await f.preview(bills)
        #expect(manual.automaticCount == 0 && manual.newCount == 1)
        try await ledger.commitImport(manual)
        #expect(try f.data.entries.allSatisfy { $0.category == nil })
    }

    @Test func suspiciousClockDisablesExecutionButAllowsRevocation() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        let ledger = f.ledger
        let bills = [f.bill("CLOCK-1", "3.30")]
        let pending = try await f.preview(bills)
        try f.setTime("2025-01-08 12:00:00", reliable: false)
        await #expect(throws: ImportError.stale) { try await ledger.commitImport(pending) }
        #expect(try await f.preview(bills).automaticCount == 0)
        try f.setTime("2025-01-01 12:00:00")
        let paused = try await ledger.ruleBook()
        let version = try #require(paused.versions.first)
        #expect(!paused.trusted && paused.status(version) == .clock)
        try await ledger.pauseRule(version, in: paused)
        try f.setTime("2025-01-10 12:00:00")
        let stopped = try await ledger.ruleBook()
        #expect(stopped.status(try #require(stopped.versions.first)) == .paused)
        #expect(try await f.preview(bills).automaticCount == 0)
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func failureToRecordOneReceiptRollsBackTheWholeBatch() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        try await f.activate()
        try await ledger.save { store in
            try await store.queue.write { db in
                try db.execute(
                    sql: """
                        CREATE TEMP TRIGGER fail_second BEFORE INSERT ON agent_rule_receipts
                        WHEN NEW.amount_minor=810 BEGIN SELECT RAISE(ABORT,'fixture'); END;
                        """)
            }
        }
        let lines = [f.bill("ROLL-1", "1.50"), f.bill("ROLL-2", "8.10")]
        let shown = try await f.preview(lines)
        #expect(shown.automaticCount == 2)
        await #expect(throws: DatabaseError.self) { try await ledger.commitImport(shown) }
        #expect(try await f.preview(lines).automaticCount == 2)
        #expect(try await ledger.actionBook().history.isEmpty)
        #expect(try await ledger.ruleBook().versions.first?.usedFen == 0)
        try await ledger.save { store in
            try await store.queue.write { db in try db.execute(sql: "DROP TRIGGER fail_second") }
        }
        #expect(try f.data.entries.count == 1 && f.data.cashFen == 498_750)
        try await f.post(lines)
        #expect(try f.data.cashFen == 497_790)
        #expect(try await ledger.actionBook().history.count == 2)
    }

    @Test func restoredRulesRequireReauthorizationAndKeepHistoryAndQuota() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        try await f.activate()
        try await f.post([f.bill("COPY-1", "16.80")])
        let password = UUID().uuidString
        let bytes = try await ledger.exportBackup(password: password)
        let pending = try await f.preview([f.bill("COPY-2", "10")])
        #expect(pending.automaticCount == 1)
        let review = try await ledger.reviewBackup(bytes, password: password)
        try await ledger.restoreBackup(review, password: password)
        await #expect(throws: ImportError.stale) { try await ledger.commitImport(pending) }
        let restored = try await ledger.ruleBook()
        let grant = try #require(restored.versions.first)
        #expect(restored.status(grant) == .unbound && grant.usedFen == 1680)
        #expect(try await f.preview([f.bill("COPY-2", "10")]).automaticCount == 0)
        let receipt = try #require(try await ledger.actionBook().history.first)
        try await f.undo(receipt)
        #expect(try f.data.cashFen == 497_070)
        let again = try await f.plan()
        #expect(again.remainingFen == 1320)
        try await ledger.enableRule(again)
        try f.setTime("2025-01-10 12:00:00")
        try await f.post([
            f.bill("COPY-2", "13.21", at: "2025-01-09 12:00:00"),
            f.bill("COPY-3", "13.20", at: "2025-01-09 12:01:00"),
        ])
        let new = try await ledger.ruleBook()
        let latest = try #require(new.versions.first)
        #expect(latest.ruleID == grant.ruleID && latest.revision == 2 && latest.usedFen == 3000)
        #expect(try f.data.entries.first { $0.amountFen == 1321 }?.category == nil)
        #expect(try f.data.entries.first { $0.amountFen == 1320 }?.category == "餐饮 / 饮品")
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func summariesProductsAndMaskedNamesProvideNeitherSourcesNorPermission() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        for (index, label) in ["商品名称", "摘要", "交易描述", "交易场所", "商户,摘要"].enumerated() {
            let field = label.contains(",") ? ",云朵小铺" : "云朵小铺"
            let statement = """
                交易时间,\(label),收支,金额,支付方式,交易状态,流水号
                2025-01-07 11:00:00,\(field),支出,1.20,工资卡,成功,SUM-\(index)
                """
            let input = try StatementReader.decode(
                Data(statement.utf8), format: "csv", preferredSource: .wechat, alias: "")
            let shown = try await f.ledger.previewImport(input, options: .init())
            #expect(shown.newCount == 1 && shown.automaticCount == 0)
            #expect(shown.items.first?.line.identifiedMerchant == false)
            try await f.ledger.commitImport(shown)
        }
        try await f.post([
            f.bill("MASK-1", "2", merchant: "云朵*铺"),
            f.bill("MASK-2", "2", merchant: "云朵＊铺"),
            f.bill("MASK-3", "2", merchant: "云•小铺"),
        ])
        let book = try await f.ledger.ruleBook()
        #expect(book.sources.map(\.merchant) == ["云朵小铺"])
        #expect(try await f.plan().samples.count == 1)
        #expect(try await f.ledger.actionBook().history.isEmpty)
    }

    @Test func merchantRuleNeverOverridesAnImportSuggestion() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        let csv = """
            交易时间,商户,商品说明,收支,金额,支付方式,交易状态,流水号
            2025-01-07 10:00:00,云朵小铺,早餐,支出,3.20,工资卡,成功,HINT-1
            2025-01-07 10:00:30,云朵小铺,日常,支出,5.50,工资卡,成功,HINT-2
            """
        let doc = try StatementReader.decode(Data(csv.utf8), format: "csv", preferredSource: .wechat)
        let preview = try await f.ledger.previewImport(doc, options: .init())
        #expect(preview.newCount == 2 && preview.automaticCount == 1)
        let row = try #require(preview.items.first)
        #expect(row.category == "餐饮" && preview.ruleNotices[row.id]?.exclusion == "已有分类")
        try await f.ledger.commitImport(preview)
        let data = try f.data
        #expect(data.entries.first { $0.amountFen == 320 }?.category == "餐饮")
        #expect(data.entries.first { $0.amountFen == 550 }?.category == "餐饮 / 饮品")
        #expect(try await f.ledger.ruleBook().versions.first?.usedFen == 550)
    }

    @Test func explicitRulesDisplaceMerchantGuessesWithoutFallingBackAfterQuotaOrPause() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let shop = "南风咖啡"
        let seed = f.bill("SHOP-1", "9.95", at: "2025-01-03 11:30:00", merchant: shop)
        try await f.ledger.commitImport(f.preview([seed], options: .init(categories: [2: "出差"])))
        let mirror = f.bill("BANK-1", "9.95", at: "2025-01-03 11:30:30", merchant: shop)
        let linked = try await f.preview([mirror], source: .bank)
        #expect(linked.matchedCount == 1)
        try await f.ledger.commitImport(linked)
        let next = f.bill("SHOP-2", "11.25", merchant: shop)
        let previous = try await f.preview([next])
        #expect(previous.items.first?.line.category == "餐饮")
        #expect(previous.items.first?.category == "出差")
        let otherCard = f.bill("SHOP-3", "11.25", account: "备用卡", merchant: shop)
        #expect(try await f.preview([otherCard]).items.first?.category == "餐饮")
        #expect(try await f.preview([next], alias: "工作").items.first?.category == "餐饮")
        #expect(try await f.preview([next], source: .alipay).items.first?.category == "餐饮")
        #expect(try await f.preview([next], source: .bank).items.first?.category == "餐饮")

        try await f.ledger.enableRule(f.plan(single: 2000, monthly: 2000, merchant: shop))
        try f.setTime("2025-01-08 12:00:00")
        await #expect(throws: ImportError.stale) { try await f.ledger.commitImport(previous) }
        let lines = [next, f.bill("SHOP-4", "8.76", merchant: shop), f.bill("SHOP-5", "20.01", merchant: shop)]
        let explicit = try await f.preview(lines, options: .init(categories: [2: "出差", 3: "", 4: "餐饮"]))
        #expect(explicit.ruleNotices.isEmpty && explicit.items.map(\.category) == ["出差", nil, "餐饮"])
        let preview = try await f.preview(lines)
        #expect(preview.items.first?.line.id == previous.items.first?.line.id)
        #expect(preview.automaticCount == 1 && preview.items.allSatisfy { $0.category == nil })
        #expect(preview.ruleNotices[3]?.exclusion == "超过本月可用额度")
        #expect(preview.ruleNotices[4]?.exclusion == "超过单笔上限")
        try await f.ledger.commitImport(preview)
        let entries = try f.data.entries
        #expect(entries.first { $0.amountFen == 1125 }?.classification?.categoryID == "tea")
        #expect(entries.first { $0.amountFen == 995 }?.category == "出差")
        #expect(entries.filter { $0.category == nil }.count == 3)
        let updated = try await f.ledger.ruleBook()
        let version = try #require(updated.versions.first)
        #expect(version.usedFen == 1125)
        try await f.ledger.pauseRule(version, in: updated)
        let paused = try await f.preview([f.bill("SHOP-6", "1.20", merchant: shop)])
        #expect(paused.automaticCount == 0 && paused.items.first?.category == nil)
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func productAndTradeCluesSurviveAConflictingMerchantNameAndRule() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.post([f.bill("CLUE-1", "6.00", at: "2025-01-03 10:00:00", merchant: "南风咖啡")])
        try await f.ledger.enableRule(f.plan(days: 5, merchant: "南风咖啡"))
        try f.setTime("2025-01-08 12:00:00")
        let csv = """
            交易时间,商户,交易分类,商品说明,收支,金额,支付方式,交易状态,流水号
            2025-01-07 10:00:00,南风咖啡,,地铁票,支出,3.20,工资卡,成功,CLUE-2
            2025-01-07 10:00:10,南风咖啡,购物,,支出,4.00,工资卡,成功,CLUE-3
            2025-01-07 10:00:20,南风咖啡,,日常,支出,5.50,工资卡,成功,CLUE-4
            """
        let doc = try StatementReader.decode(Data(csv.utf8), format: "csv", preferredSource: .wechat)
        let preview = try await f.ledger.previewImport(doc, options: .init())
        #expect(preview.items.map(\.category) == ["交通", "购物", nil])
        #expect(preview.automaticCount == 1 && preview.ruleNotices[4]?.applies == true)
        try await f.ledger.commitImport(preview)
        #expect(try await f.ledger.ruleBook().versions.first?.usedFen == 550)
        try f.setTime("2025-01-12 12:00:00")
        let next = f.bill("CLUE-5", "2.80", at: "2025-01-11 10:00:00", merchant: "南风咖啡")
        let expired = try await f.preview([next])
        #expect(expired.automaticCount == 0 && expired.items.first?.category == nil)
    }

    @Test func twoApprovalsCompeteForOneRemainingAllowance() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        let ledger = f.ledger
        let first = try await f.preview([f.bill("RACE-1", "16.80")])
        let second = try await f.preview([f.bill("RACE-2", "18.10")])
        #expect(first.automaticCount == 1 && second.automaticCount == 1)
        let tasks = [first, second].map { shown in
            Task { @MainActor in
                do {
                    try await ledger.commitImport(shown)
                    return true
                } catch ImportError.stale { return false }
            }
        }
        let results = try await [tasks[0].value, tasks[1].value]
        #expect(results.filter { $0 }.count == 1)
        let cost: Int64 = results[0] ? 1680 : 1810
        #expect(try await ledger.ruleBook().versions.first?.usedFen == cost)
        #expect(try f.data.cashFen == 498_750 - cost)
        #expect(try await ledger.actionBook().history.count == 1)
        let retry = results[0] ? second : first
        let updated = try await ledger.previewImport(retry.document, options: retry.options)
        #expect(updated.newCount == 1 && updated.automaticCount == 0)
    }

    @Test func classifyingAPayLaterPurchaseAndUndoingItPreservesTheDebt() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        let ledger = f.ledger
        let bank = try #require(try f.data.accounts.first { $0.name == "工资卡" })
        try await ledger.save { store in
            let start = try #require(CreditCycle.date("2025-01-01"))
            _ = try await store.addCreditAccount(
                name: "花呗", kind: .payLater, statementDay: 1, paymentDay: 10, payFromID: bank.id,
                date: start)
        }
        try await f.post([f.bill("CREDIT-1", "12.00", at: "2025-01-02 14:30:00", account: "花呗")])
        let book = try await ledger.ruleBook()
        let source = try #require(book.sources.first { $0.accountName == "花呗" })
        let meal = try #require(book.categories.first { $0.id == "meal" })
        let plan = try book.preview(
            RuleDraft(source: source, category: meal, singleFen: 3000, monthlyFen: 3000, days: 30))
        try await ledger.enableRule(plan)
        try f.setTime("2025-01-08 12:00:00")
        #expect(try await f.preview([f.bill("DEBIT-1", "16.80")]).automaticCount == 0)
        try await f.post([f.bill("CREDIT-2", "16.80", account: "花呗")])
        let receipt = try #require(try await ledger.actionBook().history.first)
        let data = try f.data
        #expect(data.creditDebtFen == 2880 && data.cashFen == 498_750)
        #expect(data.entries.first { $0.id == receipt.transactionID }?.category == "餐饮")
        let request = UUID()
        try await ledger.save { store in
            try await store.addProject(name: "旅行", assigningTo: receipt.transactionID, requestID: request)
        }
        try await f.undo(receipt)
        let undone = try f.data
        #expect(undone.creditDebtFen == 2880 && undone.cashFen == data.cashFen)
        let purchase = try #require(undone.entries.first { $0.id == receipt.transactionID })
        #expect(purchase.category == nil && purchase.classification?.projectID == request.uuidString)
        #expect(try BackupValidation.inspect(f.file) == LedgerStore.migrations.count)
    }

    @Test func duplicateRequestMustDescribeTheSameAutomaticEffects() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        let shown = try await f.preview([f.bill("RETRY-1", "1.50")])
        let request = UUID()
        try await f.ledger.commitImport(shown, requestID: request)
        try await f.ledger.save { store in
            let previous = try await store.commitImport(shown, requestID: request)
            #expect(previous == request.uuidString)
            var different = shown
            different.ruleNotices = [:]
            different.ruleScope = nil
            await #expect(throws: LedgerError.mismatchedRetry) {
                _ = try await store.commitImport(different, requestID: request)
            }
        }
        #expect(try await f.ledger.ruleBook().versions.first?.usedFen == 150)
        #expect(try f.data.entries.count == 2)
    }

    @Test func authorityIsCheckedAgainBeforeTheImportCommits() async throws {
        let f = try await RulesFixture()
        defer { f.finish() }
        try await f.activate()
        let ledger = f.ledger
        let lines = [f.bill("EXIT-1", "6"), f.bill("EXIT-2", "3")]
        let pending = try await f.preview(lines)
        #expect(pending.automaticCount == 2)
        let clock = InterruptedClock(start: ledger.ruleClock.read())
        ledger.ruleClock.fixture = { clock.read() }
        await #expect(throws: ImportError.stale) { try await ledger.commitImport(pending) }
        try f.setTime("2025-01-08 12:00:00")
        #expect(try await f.preview(lines).newCount == 2)
        #expect(try await ledger.actionBook().history.isEmpty)
        #expect(try await ledger.ruleBook().versions.first?.usedFen == 0)
    }
}

private final class InterruptedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var start: RuleClock.Reading

    init(start: RuleClock.Reading) { self.start = start }

    func read() -> RuleClock.Reading {
        lock.withLock {
            defer { start = .init(seconds: start.seconds, reliable: false) }
            return start
        }
    }
}
