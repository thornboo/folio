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
}
