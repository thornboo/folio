import XCTest

@MainActor
final class ImportUITests: LedgerAppTests {
    private var header: String { "交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号" }
    private var coffee: String { "\(today) 00:00:01,云朵咖啡,支出,16.80,工资卡,交易成功,DEMO-ALI-001" }
    private var mixed: String {
        """
        \(header)
        \(coffee)
        \(today) 00:00:02,地铁出行,支出,3.20,工资卡,交易成功,DEMO-ALI-002
        \(today) 00:00:03,转账,支出,30.00,工资卡,交易成功,DEMO-ALI-003
        \(coffee)
        \(today) 00:00:04,示例商店,支出,99.00,工资卡,失败,DEMO-ALI-004
        """
    }

    private func show(_ id: String, in app: XCUIApplication) -> XCUIElement {
        let element = app.descendants(matching: .any)[id].firstMatch
        for _ in 0..<4 {
            if element.waitForExistence(timeout: 1) && element.isHittable { break }
            app.swipeUp()
        }
        return element
    }

    private func preview(_ app: XCUIApplication) {
        let choose = show("imports.choose", in: app)
        tap(choose)
        XCTAssertTrue(app.navigationBars["导入预览"].waitForExistence(timeout: 10))
    }

    private func confirm(_ app: XCUIApplication) {
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 8))
    }

    private func leaveImports(_ app: XCUIApplication) {
        tap(app.navigationBars.buttons.firstMatch)
        openTab("tab.home", in: app)
    }

    func testDailyReportOpensPrioritizedInbox() {
        let revised = coffee.replacingOccurrences(of: "16.80", with: "18.80")
        let app = launch(statement: mixed + "\n" + revised)
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        preview(app)
        confirm(app)
        leaveImports(app)
        let pending = app.buttons["home.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 5))
        // Both versions of the disputed order need review. Only the subway charge is posted.
        XCTAssertTrue(pending.label.contains("3 项待处理"), pending.label)
        capture(app, "8H-Home")
        let report = app.buttons["home.dailyReport"]
        XCTAssertLessThan(report.frame.maxY, pending.frame.minY, "\(report.frame) versus \(pending.frame)")
        tap(report)
        expectText("¥3.20", for: app.staticTexts["daily.net"])
        for id in ["daily.duplicates", "daily.skipped"] {
            let item = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 4))
            XCTAssertTrue(item.label.contains("1 条"), item.label)
        }
        tap(app.buttons["daily.inbox"])
        let conflicts = app.buttons.matching(identifier: "imports.review.云朵咖啡")
        let conflict = conflicts.firstMatch
        let transfer = app.buttons["imports.review.转账"]
        XCTAssertTrue(conflict.waitForExistence(timeout: 5))
        XCTAssertEqual(conflicts.count, 2)
        XCTAssertTrue(transfer.exists && conflict.frame.minY < transfer.frame.minY)
        capture(app, "8H-Inbox")
        tap(app.buttons["tasks.filter"].firstMatch)
        tap(
            app.buttons.matching(NSPredicate(format: "identifier == 'tasks.filter.重复与冲突' OR label BEGINSWITH '重复与冲突'"))
                .firstMatch)
        XCTAssertTrue(transfer.waitForNonExistence(timeout: 4))
        XCTAssertTrue(conflict.exists)
        tap(app.buttons["credit.mask"])
        XCTAssertFalse(app.buttons["posting.todayReport"].exists)
        XCTAssertFalse(conflict.exists)
        XCTAssertFalse(app.buttons["imports.review.hidden"].firstMatch.isEnabled)
        leaveImports(app)
        XCTAssertFalse(pending.exists || app.buttons["home.dailyReport"].exists)
    }

    func testMixedStatementRelaunchReplayAndUndo() {
        let app = launch(statement: mixed)
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        XCTAssertTrue(app.buttons["imports.choose"].waitForExistence(timeout: 5))
        capture(app, "40-ImportCenter")
        preview(app)
        expectText("¥20.00", for: app.staticTexts["preview.amount.新增支出"])
        expectText("重复 1 · 跳过 1", for: app.staticTexts["preview.skipped"])
        capture(app, "41-Preview")
        confirm(app)
        XCTAssertTrue(app.buttons["imports.review.转账"].waitForExistence(timeout: 5))
        capture(app, "42-Pending")
        leaveImports(app)
        expectText("¥20.00", for: app.staticTexts["home.spent"])
        expectCash("¥4,980.00", in: app)
        capture(app, "43-ImportHome")
        app.terminate()
        app.launch()
        tap(app.buttons["home.pending"])
        preview(app)
        XCTAssertTrue(app.staticTexts["preview.noChanges"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["preview.confirm"].isEnabled)
        capture(app, "44-Replay")
        tap(app.buttons["preview.cancel"])
        tap(app.buttons["imports.review.转账"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForExistence(timeout: 5))
        capture(app, "45-ReviewTransfer")
        tap(show("review.ignore", in: app))
        tap(app.buttons["确认忽略"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForNonExistence(timeout: 6))
        tap(show("imports.batch.alipay", in: app))
        tap(show("imports.undo", in: app))
        tap(app.buttons["确认撤销"])
        leaveImports(app)
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        expectCash("¥5,000.00", in: app)
        XCTAssertFalse(app.buttons["home.pending"].exists)
    }

    func testMaskMappingCancelAndReview() {
        let row = coffee.replacingOccurrences(of: "工资卡", with: "储蓄卡(1234)")
        let app = launch(statement: header + "\n" + row)
        addAccount(app, name: "工资卡", balance: "5000")
        tap(app.buttons["home.mask"])
        openImports(in: app)
        XCTAssertTrue(app.buttons["imports.choose"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["imports.choose"].isEnabled)
        capture(app, "46-Masked")
        tap(app.buttons["credit.mask"])
        preview(app)
        expectText("¥0.00", for: app.staticTexts["preview.amount.新增支出"])
        tap(app.buttons["preview.account.储蓄卡(1234)"])
        tap(app.buttons["工资卡"])
        expectText("¥16.80", for: app.staticTexts["preview.amount.新增支出"])
        tap(show("preview.row.2", in: app))
        tap(app.buttons["preview.category"])
        tap(app.buttons["购物"])
        capture(app, "47-Row")
        tap(app.buttons["preview.done"])
        tap(app.buttons["preview.cancel"])
        leaveImports(app)
        expectCash("¥5,000.00", in: app)
        openImports(in: app)
        preview(app)
        confirm(app)
        tap(app.buttons["credit.mask"])
        XCTAssertTrue(app.buttons["imports.review.hidden"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["imports.review.hidden"].isEnabled)
        tap(app.buttons["credit.mask"])
        tap(app.buttons["imports.review.云朵咖啡"])
        tap(app.buttons["review.account"])
        tap(app.buttons["工资卡"])
        capture(app, "48-ReviewExpense")
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForNonExistence(timeout: 6))
        leaveImports(app)
        expectText("¥16.80", for: app.staticTexts["home.spent"])
        expectCash("¥4,983.20", in: app)
        tap(app.buttons["home.mask"])
        tap(app.buttons["entry.active"])
        let edit = app.buttons["detail.edit"]
        expectText("改分类", for: edit)
        XCTAssertFalse(edit.isEnabled)
        tap(app.navigationBars.buttons["完成"].firstMatch)
        tap(app.buttons["home.mask"])
        tap(app.buttons["entry.active"])
        tap(edit)
        XCTAssertFalse(app.staticTexts["entry.amount"].exists)
        tap(app.buttons["entry.category.购物"])
        tap(app.buttons["editor.save"])
        tap(app.buttons["entry.active"])
        expectField("分类", "购物", in: app)
        tap(app.navigationBars.buttons["完成"].firstMatch)
        expectCash("¥4,983.20", in: app)
    }
}

extension ImportUITests {
    func testBankEvidenceAndWalletPurchaseShareOneExpense() {
        let app = launch(statement: header + "\n" + coffee)
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        preview(app)
        confirm(app)
        app.terminate()
        let bank = """
            交易时间,商户,收支,金额,支付方式,交易状态,流水号
            \(today) 00:00:21,云朵咖啡,支出,16.80,工资卡,已入账,DEMO-BANK-001
            """
        app.launchEnvironment["FOLIO_TEST_STATEMENT"] = Data(bank.utf8).base64EncodedString()
        app.launch()
        openImports(in: app)
        preview(app)
        expectText("¥0.00", for: app.staticTexts["preview.amount.新增支出"])
        capture(app, "49-BankMatch")
        confirm(app)
        leaveImports(app)
        expectText("¥16.80", for: app.staticTexts["home.spent"])
        expectCash("¥4,983.20", in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "entry.active").count, 1)
        tap(app.buttons["entry.active"].firstMatch)
        let unlink = show("detail.unlinkSource.bank", in: app)
        XCTAssertTrue(app.buttons["detail.unlinkSource.alipay"].exists)
        capture(app, "50-Linked")
        tap(unlink)
        tap(app.buttons["确认解除"])
        tap(app.buttons["home.pending"])
        tap(app.buttons["imports.review.云朵咖啡"])
        tap(show("review.entry", in: app))
        chooseCoffee(app)
        capture(app, "51-Relink")
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForNonExistence(timeout: 6))
        leaveImports(app)
        expectCash("¥4,983.20", in: app)
        XCTAssertFalse(app.buttons["home.pending"].exists)
    }

    private func chooseCoffee(_ app: XCUIApplication) {
        let coffee = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "云朵咖啡", "工资卡")
        )
        .firstMatch
        tap(coffee)
    }

    func testPartialRefundOffsetsSpendingAndReversesWithItsBatch() {
        let statement = """
            \(header)
            \(coffee)
            \(today) 00:00:05,咖啡退款,收入,6.80,工资卡,退款成功,DEMO-REFUND-001
            """
        let app = launch(statement: statement)
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        preview(app)
        confirm(app)
        tap(app.buttons["imports.review.咖啡退款"])
        tap(show("review.entry", in: app))
        chooseCoffee(app)
        capture(app, "52-Return")
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForNonExistence(timeout: 6))
        leaveImports(app)
        expectText("¥10.00", for: app.staticTexts["home.spent"])
        expectCash("¥4,990.00", in: app)
        capture(app, "53-RefundHome")
        openImports(in: app)
        tap(show("imports.batch.alipay", in: app))
        tap(show("imports.undo", in: app))
        tap(app.buttons["确认撤销"])
        leaveImports(app)
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        expectCash("¥5,000.00", in: app)
    }
}

extension ImportUITests {
    func testImportedSmallExpensesUseHistoryAndRememberTheSelectedLimit() throws {
        let calendar = Calendar(identifier: .gregorian)
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: Date()))
        let parts = calendar.dateComponents([.year, .month, .day], from: yesterday)
        let date = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        let earlier = (0..<18).map { index in
            "\(date) 10:\(String(format: "%02d", index)):00,云朵咖啡,支出,15.90,工资卡,交易成功,DEMO-COFFEE-\(index)"
        }
        let statement =
            ([header] + earlier + [
                "\(today) 00:00:01,云朵面馆,支出,12.50,工资卡,交易成功,DEMO-MEAL-01",
                "\(today) 00:00:02,地铁出行,支出,12.50,工资卡,交易成功,DEMO-RAIL-01",
            ]).joined(separator: "\n")
        let app = launch(statement: statement)
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        preview(app)
        expectText("¥25.00", for: app.staticTexts["preview.amount.新增支出"])
        let history = app.switches["preview.history"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        history.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        expectText("¥311.20", for: app.staticTexts["preview.amount.新增支出"])
        capture(app, "54-History")
        confirm(app)
        tap(app.navigationBars.buttons.firstMatch)
        XCTAssertTrue(show("home.small", in: app).label.contains("311.20"))
        capture(app, "55-SmallHome")
        tap(show("home.small", in: app))
        expectText("¥311.20", for: app.staticTexts["small.total"])
        capture(app, "56-Merchant")
        tap(app.buttons["credit.mask"])
        expectText("••••", for: app.staticTexts["small.total"])
        tap(app.buttons["small.limit"])
        XCTAssertTrue(app.buttons["privacy.cancel"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["small.amount"].exists)
        tap(app.buttons["privacy.cancel"])
        tap(app.buttons["credit.mask"])
        tap(app.buttons["small.limit"])
        let field = app.textFields["small.amount"]
        tap(field)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "13")
        tap(app.buttons["small.save"])
        expectText("¥25.00", for: app.staticTexts["small.total"])
        capture(app, "57-Limit")
        app.terminate()
        app.launch()
        openTab("tab.activity", in: app)
        tap(show("home.small", in: app))
        expectText("¥25.00", for: app.staticTexts["small.total"])
        tap(app.navigationBars.buttons.firstMatch)
        expectCash("¥4,975.00", in: app)
    }
}

extension ImportUITests {
    func testBankReceiptCanBeCorrectedBeforeConfirmingTheOtherTransferLeg() {
        let bankHeader = "交易时间,商户,收支,金额,支付方式,交易状态,流水号\n"
        let app = launch(statement: bankHeader + "\(today) 00:00:01,本人,收入,500,储蓄卡,已入账,IN-005")
        addAccount(app, name: "工资卡", balance: "5000")
        addAccount(app, name: "储蓄卡", balance: "0", first: false)
        openImports(in: app)
        preview(app)
        confirm(app)
        leaveImports(app)
        expectCash("¥5,500.00", in: app)

        app.terminate()
        let outgoing = bankHeader + "\(today) 00:00:02,转账,支出,500,工资卡,已入账,OUT-005"
        app.launchEnvironment["FOLIO_TEST_STATEMENT"] = Data(outgoing.utf8).base64EncodedString()
        app.launch()
        openImports(in: app)
        preview(app)
        confirm(app)
        tap(app.buttons["imports.review.转账"])
        tap(app.buttons["review.destination"])
        tap(app.buttons["储蓄卡"])
        let original = show("review.bankLeg", in: app)
        XCTAssertTrue(original.exists)
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        capture(app, "S19-Review")
        tap(original)
        tap(show("detail.undo", in: app))
        tap(app.buttons["确认撤销"])
        XCTAssertTrue(app.navigationBars["账单详情"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.buttons["editor.save"].wait(for: \.isEnabled, toEqual: true, timeout: 6))
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForNonExistence(timeout: 6))
        tap(app.buttons["imports.review.本人"])
        tap(show("review.entry", in: app))
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "转账")).firstMatch)
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForNonExistence(timeout: 6))
        leaveImports(app)
        expectCash("¥5,000.00", in: app)
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        XCTAssertFalse(app.buttons["home.pending"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "entry.active").count, 1)
    }

    func testImportedHuabeiSettlementAndInternalTransfer() {
        let text = """
            \(header)
            \(today) 00:00:01,便利店,支出,68.40,花呗,交易成功,DEMO-HUABEI
            \(today) 00:00:02,花呗还款,支出,20.00,工资卡,交易成功,DEMO-PAY
            \(today) 00:00:03,转账,支出,100.00,工资卡,交易成功,DEMO-MOVE
            """
        let app = launch(statement: text)
        addAccount(app, name: "工资卡", balance: "5000")
        addAccount(app, name: "储蓄卡", balance: "0", first: false)
        openTab("tab.wallet", in: app)
        tap(show("home.addCredit", in: app))
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.buttons["editor.save"].waitForNonExistence(timeout: 6))
        openImports(in: app)
        preview(app)
        expectText("¥68.40", for: app.staticTexts["preview.amount.新增支出"])
        confirm(app)
        leaveImports(app)
        expectCash("¥5,000.00", in: app)
        expectDebt("¥68.40", in: app)
        openTab("tab.wallet", in: app)
        tap(app.buttons["credit.花呗"])
        tap(app.buttons["credit.close"])
        expectText("¥68.40", for: app.staticTexts["statement.sum"])
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.buttons["statement.open"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons.firstMatch)
        openTab("tab.home", in: app)
        tap(app.buttons["home.pending"])
        tap(app.buttons["imports.review.花呗还款"])
        tap(app.buttons["review.statement"])
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "应还")).firstMatch)
        capture(app, "58-Repay")
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForNonExistence(timeout: 6))
        tap(app.buttons["imports.review.转账"])
        tap(app.buttons["review.destination"])
        tap(app.buttons["储蓄卡"])
        capture(app, "59-Transfer")
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForNonExistence(timeout: 6))
        leaveImports(app)
        expectText("¥68.40", for: app.staticTexts["home.spent"])
        XCTAssertFalse(app.buttons["home.pending"].exists)
        openTab("tab.wallet", in: app)
        expectText("¥4,980.00", for: app.staticTexts["wallet.cash"])
        expectText("¥48.40", for: app.staticTexts["wallet.debt"])
        XCTAssertTrue(app.buttons["account.工资卡"].label.contains("¥4,880.00"))
        XCTAssertTrue(app.buttons["account.储蓄卡"].label.contains("¥100.00"))
        capture(app, "60-AfterSettlement")
    }
}
