import XCTest

@MainActor
final class FolioUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["FOLIO_TEST_LEDGER"] = UUID().uuidString
        app.launch()
        return app
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            element.exists || element.waitForExistence(timeout: 6), "Missing \(element)", file: file, line: line)
        element.tap()
    }

    private func input(_ text: String, in field: XCUIElement) {
        tap(field)
        field.typeText(text)
    }

    private func expectText(
        _ text: String, for element: XCUIElement, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(element.exists || element.waitForExistence(timeout: 6), file: file, line: line)
        XCTAssertTrue(
            element.wait(for: \.label, toEqual: text, timeout: 6), "Found \(element.label)", file: file, line: line)
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func expectField(
        _ name: String, _ value: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let matching = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", name, value)
        XCTAssertTrue(
            app.staticTexts.matching(matching).firstMatch.waitForExistence(timeout: 5),
            "Missing \(name) \(value)", file: file, line: line)
    }

    private func addAccount(_ app: XCUIApplication, name: String, balance: String, first: Bool = true) {
        tap(app.buttons[first ? "home.firstAccount" : "home.addAccount"])
        input(name, in: app.textFields["account.name"])
        input(balance, in: app.textFields["account.balance"])
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.buttons["account.\(name)"].waitForExistence(timeout: 6))
    }

    func testExpenseSurvivesRelaunchAndUndo() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["folio"].waitForExistence(timeout: 6))
        capture(app, "01-Start")
        addAccount(app, name: "招商银行卡", balance: "10000")
        let cash = app.staticTexts["home.cash"]
        let spent = app.staticTexts["home.spent"]
        expectText("¥10,000.00", for: cash)
        tap(app.buttons["home.newEntry"])
        input("16.80", in: app.textFields["entry.amount"])
        input("瑞幸咖啡", in: app.textFields["entry.memo"])
        let done = app.toolbars.buttons["完成"]
        if done.exists && done.isHittable { tap(done) }
        tap(app.buttons["entry.category"])
        tap(app.buttons["餐饮"])
        tap(app.buttons["entry.channel"])
        tap(app.buttons["支付宝"])
        capture(app, "02-Expense")
        tap(app.buttons["editor.save"])
        expectText("¥9,983.20", for: cash)
        expectText("¥16.80", for: spent)
        app.terminate()
        app.launch()
        expectText("¥9,983.20", for: cash)
        expectText("¥16.80", for: spent)
        XCTAssertEqual(app.buttons.matching(identifier: "entry.active").count, 1)
        capture(app, "03-Home")
        tap(app.buttons["home.mask"])
        expectText("••••••", for: cash)
        app.terminate()
        app.launch()
        expectText("••••••", for: cash)
        expectText("••••", for: spent)
        XCTAssertFalse(app.buttons["account.招商银行卡"].label.contains("9,983"))
        tap(app.buttons["home.mask"])
        expectText("¥9,983.20", for: cash)
        tap(app.buttons["entry.active"])
        expectField("渠道", "支付宝", in: app)
        expectField("账户", "招商银行卡", in: app)
        expectField("分类", "餐饮", in: app)
        expectField("交易时间", ":", in: app)
        expectField("备注", "瑞幸咖啡", in: app)
        capture(app, "04-Detail")
        tap(app.buttons["detail.undo"])
        tap(app.buttons["确认撤销"])
        expectText("¥10,000.00", for: cash)
        expectText("¥0.00", for: spent)
        app.terminate()
        app.launch()
        expectText("¥10,000.00", for: cash)
        expectText("¥0.00", for: spent)
        XCTAssertTrue(app.buttons["entry.reversed"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["entry.active"].exists)
        capture(app, "05-Reversed")
        tap(app.buttons["home.history"])
        tap(app.buttons["entry.reversed"])
        XCTAssertTrue(app.staticTexts["已撤销"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["detail.undo"].exists)
    }

    func testIncomeAndTransferStayBalanced() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "0")
        addAccount(app, name: "储蓄卡", balance: "500", first: false)
        let cash = app.staticTexts["home.cash"]
        expectText("¥500.00", for: cash)
        tap(app.buttons["home.newEntry"])
        tap(app.segmentedControls.buttons["收入"])
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        input("1000", in: app.textFields["entry.amount"])
        tap(app.buttons["editor.save"])
        expectText("¥1,500.00", for: cash)
        tap(app.buttons["home.newEntry"])
        tap(app.segmentedControls.buttons["转账"])
        tap(app.buttons["entry.channel"])
        tap(app.buttons["云闪付"])
        input("300", in: app.textFields["entry.amount"])
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.buttons["editor.save"].waitForNonExistence(timeout: 6))
        expectText("¥1,500.00", for: cash)
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        XCTAssertTrue(app.buttons["account.工资卡"].label.contains("¥700.00"))
        XCTAssertTrue(app.buttons["account.储蓄卡"].label.contains("¥800.00"))
        capture(app, "06-Transfer")
        tap(app.buttons["account.储蓄卡"])
        expectField("当前余额", "¥800.00", in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "entry.active").count, 1)
        input("云闪付", in: app.searchFields.firstMatch)
        XCTAssertTrue(app.buttons["entry.active"].waitForExistence(timeout: 5))
        tap(app.buttons["entry.active"])
        expectField("转出账户", "工资卡", in: app)
        expectField("转入账户", "储蓄卡", in: app)
        expectField("渠道", "云闪付", in: app)
    }

    private func finishEditing(_ app: XCUIApplication) {
        let done = app.toolbars.buttons["完成"]
        if done.exists && done.isHittable { tap(done) }
    }

    private func save(_ app: XCUIApplication) {
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.buttons["editor.save"].waitForNonExistence(timeout: 6))
    }

    func testHuabeiPurchaseStatementAndPayments() {
        let app = launch()
        addAccount(app, name: "招商银行卡", balance: "10000")
        tap(app.buttons["home.addCredit"])
        input("2000", in: app.textFields["account.limit"])
        finishEditing(app)
        capture(app, "07-HuabeiSetup")
        save(app)
        tap(app.buttons["credit.花呗"])
        tap(app.buttons["credit.purchase"])
        input("68.40", in: app.textFields["entry.amount"])
        input("便利店", in: app.textFields["entry.memo"])
        finishEditing(app)
        capture(app, "08-HuabeiPurchase")
        save(app)
        capture(app, "09-Unbilled")
        expectText("¥68.40", for: app.staticTexts["credit.total"])
        tap(app.buttons["credit.close"])
        capture(app, "10-ConfirmBill")
        input("68.40", in: app.textFields["statement.reported"])
        save(app)
        tap(app.buttons["statement.open"])
        expectText("¥68.40", for: app.staticTexts["statement.remaining"])
        tap(app.buttons["statement.repay"])
        input("20", in: app.textFields["payment.amount"])
        finishEditing(app)
        expectText("登记后本期剩余应还 ¥48.40", for: app.staticTexts["payment.preview"])
        capture(app, "11-Payment")
        save(app)
        expectText("¥48.40", for: app.staticTexts["statement.remaining"])
        capture(app, "12-Partial")
        app.terminate()
        app.launch()
        expectText("¥9,980.00", for: app.staticTexts["home.cash"])
        expectText("¥68.40", for: app.staticTexts["home.spent"])
        capture(app, "13-CreditHome")
        tap(app.buttons["credit.花呗"])
        expectText("¥48.40", for: app.staticTexts["credit.total"])
        tap(app.buttons["statement.open"])
        tap(app.buttons["statement.repay"])
        tap(app.buttons["payment.full"])
        save(app)
        expectText("¥0.00", for: app.staticTexts["statement.remaining"])
        XCTAssertFalse(app.buttons["statement.repay"].exists)
        capture(app, "14-Settled")
        app.terminate()
        app.launch()
        expectText("¥9,931.60", for: app.staticTexts["home.cash"])
        expectText("¥68.40", for: app.staticTexts["home.spent"])
        tap(app.buttons["credit.花呗"])
        XCTAssertTrue(app.buttons["statement.paid"].waitForExistence(timeout: 6))
        expectText("¥0.00", for: app.staticTexts["credit.total"])
    }

    func testCreditCardStatementCorrectionAndPaymentUndo() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "3000")
        tap(app.buttons["home.addCredit"])
        tap(app.buttons["account.kind"])
        tap(app.buttons["信用卡"])
        input("招行信用卡", in: app.textFields["account.name"])
        save(app)
        tap(app.buttons["home.newEntry"])
        tap(app.buttons["entry.account"])
        tap(app.buttons["招行信用卡"])
        input("128", in: app.textFields["entry.amount"])
        save(app)
        expectText("¥3,000.00", for: app.staticTexts["home.cash"])
        expectText("¥128.00", for: app.staticTexts["home.spent"])
        tap(app.buttons["credit.招行信用卡"])
        tap(app.buttons["credit.close"])
        save(app)
        tap(app.buttons["statement.open"])
        tap(app.buttons["statement.withdraw"])
        tap(app.buttons["确认撤回"])
        tap(app.buttons["credit.close"])
        save(app)
        tap(app.buttons["statement.open"])
        tap(app.buttons["statement.repay"])
        tap(app.buttons["payment.full"])
        save(app)
        expectText("¥0.00", for: app.staticTexts["statement.remaining"])
        tap(app.buttons.matching(identifier: "entry.active").firstMatch)
        tap(app.buttons["detail.undo"])
        tap(app.buttons["确认撤销"])
        expectText("¥128.00", for: app.staticTexts["statement.remaining"])
        XCTAssertFalse(app.buttons["statement.withdraw"].exists)
        capture(app, "15-UndoPayment")
        app.terminate()
        app.launch()
        expectText("¥3,000.00", for: app.staticTexts["home.cash"])
        expectText("¥128.00", for: app.staticTexts["home.spent"])
        tap(app.buttons["credit.招行信用卡"])
        expectText("¥128.00", for: app.staticTexts["credit.total"])
        capture(app, "16-CardOverview")
    }

    func testSameAmountAcrossChannelsAndMixedBalances() {
        let app = launch()
        addAccount(app, name: "储蓄卡", balance: "5000")
        tap(app.buttons["home.addCredit"])
        tap(app.buttons["account.kind"])
        tap(app.buttons["信用卡"])
        input("消费卡", in: app.textFields["account.name"])
        save(app)
        tap(app.buttons["credit.消费卡"])
        for channel in ["支付宝", "微信支付"] {
            tap(app.buttons["credit.purchase"])
            tap(app.buttons["entry.channel"])
            tap(app.buttons[channel])
            input("16.80", in: app.textFields["entry.amount"])
            save(app)
        }
        expectText("¥33.60", for: app.staticTexts["credit.total"])
        tap(app.buttons["credit.close"])
        input("16.80", in: app.textFields["statement.reported"])
        finishEditing(app)
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        let wx = app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "statement.item", "微信支付")
        ).firstMatch
        tap(wx)
        XCTAssertTrue(app.buttons["editor.save"].isEnabled)
        capture(app, "17-SelectItems")
        save(app)
        expectText("¥16.80", for: app.staticTexts["credit.total.left"])
        expectText("¥16.80", for: app.staticTexts["credit.total.right"])
        capture(app, "18-MixedAccount")
        tap(app.buttons["credit.mask"])
        expectText("••••••", for: app.staticTexts["credit.total"])
        app.terminate()
        app.launch()
        expectText("••••••", for: app.staticTexts["home.cash"])
        XCTAssertFalse(app.buttons["credit.消费卡"].label.contains("16.80"))
        XCTAssertFalse(app.buttons["credit.消费卡"].label.contains("33.60"))
        tap(app.buttons["home.mask"])
        expectText("¥5,000.00", for: app.staticTexts["home.cash"])
        expectText("¥33.60", for: app.staticTexts["home.spent"])
        let card = app.buttons["credit.消费卡"].label
        XCTAssertTrue(card.contains("16.80") && card.contains("33.60"))
        capture(app, "19-MixedHome")
    }

    func testOpeningDebtBeforeAddingRepaymentAccount() {
        let app = launch()
        tap(app.buttons["start.pay_later"])
        input("125.50", in: app.textFields["account.balance"])
        save(app)
        expectText("未添加", for: app.staticTexts["home.cash"])
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        tap(app.buttons["credit.花呗"])
        expectText("¥125.50", for: app.staticTexts["credit.total.left"])
        tap(app.buttons["credit.settings"])
        input("1000", in: app.textFields["account.limit"])
        finishEditing(app)
        save(app)
        expectField("可用额度", "¥874.50", in: app)
        tap(app.buttons["credit.close"])
        save(app)
        tap(app.buttons["statement.open"])
        expectText("¥125.50", for: app.staticTexts["statement.remaining"])
        expectText("添加还款账户", for: app.buttons["statement.repay"])
        capture(app, "20-OpeningDebt")
        tap(app.buttons["statement.repay"])
        input("还款卡", in: app.textFields["account.name"])
        input("100", in: app.textFields["account.balance"])
        save(app)
        expectText("记录还款", for: app.buttons["statement.repay"])
        tap(app.buttons["statement.repay"])
        tap(app.buttons["payment.full"])
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        XCTAssertTrue(app.staticTexts["还款账户余额不足。"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["payment.preview"].exists)
        capture(app, "21-Insufficient")
        tap(app.buttons["取消"])
        tap(app.buttons["statement.repay"])
        input("100", in: app.textFields["payment.amount"])
        save(app)
        expectText("¥25.50", for: app.staticTexts["statement.remaining"])
        app.terminate()
        app.launch()
        expectText("¥0.00", for: app.staticTexts["home.cash"])
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        tap(app.buttons["credit.花呗"])
        expectText("¥25.50", for: app.staticTexts["credit.total"])
        expectField("可用额度", "¥974.50", in: app)
        capture(app, "22-OpeningAccount")
    }
}
