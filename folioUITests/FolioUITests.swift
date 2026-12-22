import XCTest

@MainActor
class LedgerAppTests: XCTestCase {
    var today: String {
        let now = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", now.year ?? 2000, now.month ?? 1, now.day ?? 1)
    }

    func launch(statement: String? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        let fixture = UUID().uuidString
        app.launchEnvironment["FOLIO_TEST_LEDGER"] = fixture
        if let statement { app.launchEnvironment["FOLIO_TEST_STATEMENT"] = Data(statement.utf8).base64EncodedString() }
        app.launch()
        // No test may enter credentials or write to a normal installation if
        // a launch configuration drops the isolated ledger and mock transport.
        let marker = app.buttons["home.backup"]
        guard marker.waitForExistence(timeout: 8), marker.value as? String == fixture else {
            app.terminate()
            XCTFail("Refusing to operate outside the isolated test ledger")
            return app
        }
        return app
    }

    func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            element.exists || element.waitForExistence(timeout: 6), "Missing \(element)", file: file, line: line)
        element.tap()
    }

    func input(_ text: String, in field: XCUIElement) {
        tap(field)
        field.typeText(text)
    }

    func tapKeypad(_ text: String, in app: XCUIApplication) {
        for ch in text {
            switch ch {
            case ".": tap(app.buttons["key.dot"])
            case "+": tap(app.buttons["key.plus"])
            case "-": tap(app.buttons["key.minus"])
            default: tap(app.buttons["key.\(ch)"])
            }
        }
    }

    func expectText(
        _ text: String, for element: XCUIElement, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(element.exists || element.waitForExistence(timeout: 6), file: file, line: line)
        XCTAssertTrue(
            element.wait(for: \.label, toEqual: text, timeout: 6), "Found \(element.label)", file: file, line: line)
    }

    func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func expectField(
        _ name: String, _ value: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let matching = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", name, value)
        XCTAssertTrue(
            app.staticTexts.matching(matching).firstMatch.waitForExistence(timeout: 5),
            "Missing \(name) \(value)", file: file, line: line)
    }

    func openTab(_ id: String, in app: XCUIApplication) {
        let title: String
        switch id {
        case "tab.home": title = "总览"
        case "tab.activity": title = "账单"
        case "tab.plan": title = "规划"
        case "tab.wallet": title = "资产"
        default: title = id
        }
        tap(app.tabBars.buttons[title].firstMatch)
    }

    func expectCash(_ value: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        openTab("tab.wallet", in: app)
        expectText(value, for: app.staticTexts["wallet.cash"], file: file, line: line)
        openTab("tab.home", in: app)
    }

    func expectDebt(_ value: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        openTab("tab.wallet", in: app)
        expectText(value, for: app.staticTexts["wallet.debt"], file: file, line: line)
        openTab("tab.home", in: app)
    }

    func openImports(in app: XCUIApplication) {
        openTab("tab.activity", in: app)
        tap(app.buttons["history.imports"])
    }

    func addAccount(
        _ app: XCUIApplication, name: String, balance: String, first: Bool = true, fromMidnight: Bool = false
    ) {
        if first {
            tap(app.buttons["home.firstAccount"])
        } else {
            openTab("tab.wallet", in: app)
            tap(app.buttons["home.addAccount"])
        }
        if fromMidnight {
            tap(app.buttons["account.openingBasis"].firstMatch)
            tap(app.buttons.matching(NSPredicate(format: "label == '当天零点'")).firstMatch)
        }
        input(name, in: app.textFields["account.name"])
        input(balance, in: app.textFields["account.balance"])
        tap(app.buttons["editor.save"])
        if !first {
            XCTAssertTrue(app.buttons["account.\(name)"].waitForExistence(timeout: 6))
            openTab("tab.home", in: app)
        } else {
            XCTAssertTrue(app.staticTexts["home.discretionary"].waitForExistence(timeout: 6))
        }
    }
}

@MainActor
final class FolioUITests: LedgerAppTests {
    func testFirstLaunchExplainsPrivacyAndPreservesBalanceWhenVisitingMigration() {
        let app = launch()
        let policy = app.descendants(matching: .any)["privacy.section.0"].firstMatch
        tap(app.buttons["home.privacy"])
        XCTAssertTrue(policy.waitForExistence(timeout: 5))
        tap(app.navigationBars.buttons.firstMatch)

        tap(app.buttons["home.openingGuide"])
        let next = app.buttons["opening.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertFalse(next.isEnabled)
        tap(app.buttons["opening.add.bank"])
        input("测试卡", in: app.textFields["account.name"])
        input("5000", in: app.textFields["account.balance"])
        tap(app.buttons["editor.save"])
        XCTAssertTrue(next.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        for _ in 0..<3 { tap(next) }
        tap(app.buttons["opening.migrate"])
        XCTAssertTrue(app.buttons["migration.pick"].waitForExistence(timeout: 5))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["opening.finish"])
        expectText("¥5,000.00", for: app.staticTexts["home.discretionary"])

        openTab("tab.wallet", in: app)
        tap(app.buttons["wallet.settings"])
        tap(app.buttons["settings.openingGuide"])
        XCTAssertTrue(next.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["settings.privacy"])
        XCTAssertTrue(policy.waitForExistence(timeout: 5))
    }

    func testUnfinishedEntryResumesOnceAfterRelaunch() {
        let app = launch()
        addAccount(app, name: "测试卡", balance: "5000")
        tap(app.buttons["home.newEntry"])
        tapKeypad("16.80", in: app)
        tap(app.buttons["entry.category.餐饮"])
        app.terminate()
        app.launch()
        tap(app.buttons["home.newEntry"])
        tap(app.buttons["继续填写"])
        tap(app.buttons["editor.save"])
        expectText("¥16.80", for: app.staticTexts["home.spent"])
        tap(app.buttons["home.newEntry"])
        tap(app.buttons["entry.cancel"])
        expectText("¥16.80", for: app.staticTexts["home.spent"])
    }

    func testMaskedEntryAndTrialRequireVisibleAmounts() {
        let app = launch()
        addAccount(app, name: "日用卡", balance: "5000")
        let spent = app.staticTexts["home.spent"]
        tap(app.buttons["home.mask"])
        tap(app.buttons["home.newEntry"])
        tapKeypad("31.47", in: app)
        tap(app.buttons["entry.category.餐饮"])
        tap(app.buttons["editor.save"])
        expectText("••••", for: spent)

        let row = app.buttons["entry.active"]
        tap(row)
        let edit = app.buttons["detail.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        capture(app, "P01-MaskedEntry")
        XCTAssertFalse(edit.isEnabled)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '31.47'")).firstMatch.exists)
        tap(app.navigationBars.buttons["完成"].firstMatch)

        for tab in ["tab.home", "tab.activity"] {
            openTab(tab, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.press(forDuration: 0.8)
            let details = app.buttons["查看详情"]
            XCTAssertTrue(details.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["编辑账单"].exists)
            tap(details)
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            XCTAssertFalse(edit.isEnabled)
            tap(app.navigationBars.buttons["完成"].firstMatch)
        }

        openTab("tab.home", in: app)
        tap(app.buttons["home.trial"])
        XCTAssertTrue(app.buttons["privacy.cancel"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["trial.amount"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '4,968.53'")).firstMatch.exists)
        capture(app, "P02-MaskedTrial")
        tap(app.buttons["privacy.cancel"])
        expectText("••••", for: spent)
        tap(app.buttons["home.trial"])
        tap(app.buttons["privacy.reveal"])
        XCTAssertTrue(app.textFields["trial.amount"].waitForExistence(timeout: 5))
        tap(app.buttons["trial.done"])
        expectText("¥31.47", for: spent)
        row.press(forDuration: 0.8)
        tap(app.buttons["编辑账单"])
        expectText("31.47", for: app.staticTexts["entry.amount"])
        tap(app.buttons["entry.cancel"])
    }

    func testExpenseEditSurvivesRelaunchAndUndo() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["folio"].waitForExistence(timeout: 6))
        capture(app, "01-Start")
        addAccount(app, name: "招商银行卡", balance: "10000")
        let spent = app.staticTexts["home.spent"]
        expectCash("¥10,000.00", in: app)
        tap(app.buttons["home.newEntry"])
        tapKeypad("10+6.80", in: app)
        tap(app.buttons["key.equals"])
        tap(app.buttons["entry.category.餐饮"])
        input("瑞幸咖啡", in: app.textFields["entry.memo"])
        finishEditing(app)
        tap(app.buttons["entry.channel"])
        tap(app.buttons["支付宝"])
        capture(app, "02-Expense")
        tap(app.buttons["editor.save"])
        expectText("¥16.80", for: spent)
        expectCash("¥9,983.20", in: app)
        app.terminate()
        app.launch()
        expectText("¥16.80", for: spent)
        XCTAssertEqual(app.buttons.matching(identifier: "entry.active").count, 1)
        capture(app, "03-Home")
        XCTAssertTrue(app.buttons["home.smallSpending"].waitForExistence(timeout: 4))
        tap(app.buttons["home.mask"])
        expectText("••••", for: spent)
        XCTAssertFalse(app.buttons["home.smallSpending"].exists)
        XCTAssertFalse(app.buttons["home.dailyReport"].exists)
        capture(app, "03-HomeMasked")
        app.terminate()
        app.launch()
        expectText("••••", for: spent)
        expectCash("••••••", in: app)
        tap(app.buttons["home.mask"])
        expectCash("¥9,983.20", in: app)
        tap(app.buttons["entry.active"])
        expectField("渠道", "支付宝", in: app)
        expectField("账户", "招商银行卡", in: app)
        expectField("分类", "餐饮", in: app)
        expectField("交易时间", ":", in: app)
        expectField("备注", "瑞幸咖啡", in: app)
        capture(app, "04-Detail")
        // Direct in-place category edit
        tap(app.buttons["detail.edit"])
        tap(app.buttons["entry.category.购物"])
        save(app)
        tap(app.buttons["entry.active"])
        expectField("分类", "购物", in: app)
        // Undo
        tapDetailAction("detail.undo", in: app)
        tap(app.buttons["确认撤销"])
        expectText("¥0.00", for: spent)
        expectCash("¥10,000.00", in: app)
        app.terminate()
        app.launch()
        expectText("¥0.00", for: spent)
        XCTAssertFalse(app.buttons["entry.active"].exists)
        openTab("tab.activity", in: app)
        tap(app.buttons["activity.reversedChip"])
        XCTAssertTrue(app.buttons["entry.reversed"].waitForExistence(timeout: 5))
        tap(app.buttons["entry.reversed"])
        XCTAssertTrue(app.staticTexts["已撤销"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["detail.undo"].exists)
    }

    func testQuickSaveAndSearchAcrossMonthsRespectSettingsMask() {
        let app = launch()
        addAccount(app, name: "日常开销", balance: "800")
        openTab("tab.activity", in: app)
        tap(app.buttons["activity.record"])
        tapKeypad("40+2.58", in: app)
        input("Coffee", in: app.textFields["entry.memo"])
        tap(app.buttons["entry.keyboardSave"])
        XCTAssertTrue(app.buttons["entry.active"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["entry.active"].label.contains("−¥42.58"))
        capture(app, "P03-Activity")
        openTab("tab.home", in: app)
        expectText("¥42.58", for: app.staticTexts["home.spent"])
        expectCash("¥757.42", in: app)

        openTab("tab.wallet", in: app)
        tap(app.buttons["wallet.settings"])
        let mask = app.switches["settings.mask"].firstMatch
        XCTAssertTrue(mask.waitForExistence(timeout: 5))
        mask.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        tap(app.buttons["settings.smallLimit"])
        tap(app.buttons["privacy.cancel"])
        tap(app.navigationBars.buttons.firstMatch)
        expectText("••••••", for: app.staticTexts["wallet.cash"])

        openTab("tab.activity", in: app)
        let row = app.buttons["entry.active"]
        let next = app.buttons["activity.nextMonth"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(next.isEnabled)
        tap(app.buttons["activity.prevMonth"])
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        XCTAssertTrue(next.isEnabled)
        input("coffee", in: app.textFields["activity.search"])
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Coffee"))
        XCTAssertTrue(app.staticTexts["activity.scope"].label.contains("跨月搜索"))
        XCTAssertFalse(row.label.contains("42.58"))
        capture(app, "P03-MaskedSearch")
        tap(app.buttons["清除搜索"])
        finishEditing(app)
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        tap(next)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        tap(app.buttons["收入"])
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        tap(app.buttons["支出"])
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        openTab("tab.home", in: app)
        tap(app.buttons["home.mask"])
        expectText("¥42.58", for: app.staticTexts["home.spent"])
    }

    func testIncomeAndTransferStayBalanced() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "0")
        addAccount(app, name: "储蓄卡", balance: "500", first: false)
        expectCash("¥500.00", in: app)
        tap(app.buttons["home.newEntry"])
        tap(app.segmentedControls.buttons["收入"])
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        tapKeypad("1000", in: app)
        tap(app.buttons["editor.save"])
        expectCash("¥1,500.00", in: app)
        tap(app.buttons["home.newEntry"])
        tap(app.segmentedControls.buttons["转账"])
        tap(app.buttons["entry.channel"])
        tap(app.buttons["云闪付"])
        tapKeypad("300", in: app)
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.buttons["editor.save"].waitForNonExistence(timeout: 6))
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        openTab("tab.wallet", in: app)
        expectText("¥1,500.00", for: app.staticTexts["wallet.cash"])
        expectText("¥1,500.00", for: app.staticTexts["wallet.net"])
        XCTAssertTrue(app.buttons["account.工资卡"].label.contains("¥700.00"))
        XCTAssertTrue(app.buttons["account.储蓄卡"].label.contains("¥800.00"))
        capture(app, "06-Transfer")
        tap(app.buttons["account.储蓄卡"])
        expectText("当前余额", for: app.staticTexts["account.currentBalance.title"])
        expectText("¥800.00", for: app.staticTexts["account.currentBalance"])
        capture(app, "06a-CashAccount")
        XCTAssertEqual(app.buttons.matching(identifier: "entry.active").count, 1)
        let search = app.searchFields.firstMatch
        if !search.exists || !search.isHittable { app.swipeDown() }
        input("云闪付", in: search)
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
        openTab("tab.wallet", in: app)
        tap(app.buttons["home.addCredit"])
        input("2000", in: app.textFields["account.limit"])
        finishEditing(app)
        capture(app, "07-HuabeiSetup")
        save(app)
        tap(app.buttons["credit.花呗"])
        tap(app.buttons["credit.purchase"])
        tapKeypad("68.40", in: app)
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
        tap(app.navigationBars.buttons.firstMatch)
        expectText("¥48.40", for: app.staticTexts["credit.total"])
        app.terminate()
        app.launch()
        expectText("¥9,931.60", for: app.staticTexts["home.discretionary"])
        expectText("¥68.40", for: app.staticTexts["home.spent"])
        capture(app, "13-CreditHome")
        openTab("tab.wallet", in: app)
        expectText("¥9,980.00", for: app.staticTexts["wallet.cash"])
        expectText("¥9,931.60", for: app.staticTexts["wallet.net"])
        XCTAssertTrue(app.buttons["wallet.nextPayment"].label.contains("¥48.40"))
        capture(app, "13a-Assets")
        tap(app.buttons["wallet.mask"])
        expectText("••••••", for: app.staticTexts["wallet.net"])
        XCTAssertFalse(app.buttons["wallet.nextPayment"].exists)
        XCTAssertFalse(app.buttons["credit.花呗"].label.contains("48.40"))
        capture(app, "13b-Hidden")
        tap(app.buttons["wallet.mask"])
        tap(app.buttons["wallet.nextPayment"])
        expectText("¥48.40", for: app.staticTexts["statement.remaining"])
        tap(app.buttons["statement.repay"])
        tap(app.buttons["payment.full"])
        save(app)
        expectText("¥0.00", for: app.staticTexts["statement.remaining"])
        XCTAssertFalse(app.buttons["statement.repay"].exists)
        capture(app, "14-Settled")
        app.terminate()
        app.launch()
        expectText("¥9,931.60", for: app.staticTexts["home.discretionary"])
        expectText("¥68.40", for: app.staticTexts["home.spent"])
        openTab("tab.wallet", in: app)
        expectText("¥9,931.60", for: app.staticTexts["wallet.cash"])
        expectText("¥9,931.60", for: app.staticTexts["wallet.net"])
        XCTAssertFalse(app.buttons["wallet.nextPayment"].exists)
        tap(app.buttons["credit.花呗"])
        XCTAssertTrue(app.buttons["statement.paid"].waitForExistence(timeout: 6))
        expectText("¥0.00", for: app.staticTexts["credit.total"])
    }

    func testCreditCardStatementCorrectionAndPaymentUndo() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "3000")
        openTab("tab.wallet", in: app)
        tap(app.buttons["home.addCredit"])
        tap(app.buttons["account.kind"])
        tap(app.buttons["信用卡"])
        input("招行信用卡", in: app.textFields["account.name"])
        save(app)
        openTab("tab.home", in: app)
        tap(app.buttons["home.newEntry"])
        tap(app.buttons["entry.account.招行信用卡"])
        tapKeypad("128", in: app)
        save(app)
        expectText("¥128.00", for: app.staticTexts["home.spent"])
        openTab("tab.wallet", in: app)
        expectText("¥3,000.00", for: app.staticTexts["wallet.cash"])
        XCTAssertTrue(app.buttons["wallet.nextPayment"].label.contains("预计还款"))
        capture(app, "14a-Estimated")
        tap(app.buttons["wallet.nextPayment"])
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
        tapDetailAction("detail.undo", in: app)
        tap(app.buttons["确认撤销"])
        expectText("¥128.00", for: app.staticTexts["statement.remaining"])
        XCTAssertFalse(app.buttons["statement.withdraw"].exists)
        capture(app, "15-UndoPayment")
        app.terminate()
        app.launch()
        expectText("¥128.00", for: app.staticTexts["home.spent"])
        openTab("tab.wallet", in: app)
        expectText("¥3,000.00", for: app.staticTexts["wallet.cash"])
        tap(app.buttons["credit.招行信用卡"])
        expectText("¥128.00", for: app.staticTexts["credit.total"])
        capture(app, "16-CardOverview")
    }

    func testSameAmountAcrossChannelsAndMixedBalances() {
        let app = launch()
        addAccount(app, name: "储蓄卡", balance: "5000")
        openTab("tab.wallet", in: app)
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
            tapKeypad("16.80", in: app)
            save(app)
        }
        expectText("¥33.60", for: app.staticTexts["credit.total"])
        tap(app.buttons["credit.mask"])
        expectText("••••••", for: app.staticTexts["credit.total"])
        tap(app.buttons["credit.close"])
        XCTAssertTrue(app.buttons["privacy.reveal"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["statement.item"].firstMatch.exists)
        tap(app.buttons["privacy.reveal"])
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
        XCTAssertFalse(app.buttons["credit.close"].isEnabled)
        tap(app.buttons["credit.settings"])
        tap(app.buttons["privacy.cancel"])
        tap(app.buttons["statement.open"])
        tap(app.buttons["statement.repay"])
        XCTAssertTrue(app.buttons["privacy.cancel"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["payment.full"].exists)
        tap(app.buttons["privacy.cancel"])
        expectText("••••••", for: app.staticTexts["statement.remaining"])
        app.terminate()
        app.launch()
        expectText("••••••", for: app.staticTexts["home.discretionary"])
        tap(app.buttons["home.mask"])
        expectText("¥33.60", for: app.staticTexts["home.spent"])
        openTab("tab.wallet", in: app)
        expectText("¥5,000.00", for: app.staticTexts["wallet.cash"])
        let card = app.buttons["credit.消费卡"].label
        XCTAssertTrue(card.contains("16.80") && card.contains("33.60"))
        capture(app, "19-MixedHome")
    }

    func testOpeningDebtBeforeAddingRepaymentAccount() {
        let app = launch()
        tap(app.buttons["start.pay_later"])
        input("125.50", in: app.textFields["account.balance"])
        save(app)
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        openTab("tab.wallet", in: app)
        expectText("未添加", for: app.staticTexts["wallet.cash"])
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
        expectText("记一笔还款", for: app.buttons["statement.repay"])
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
        expectText("−¥25.50", for: app.staticTexts["home.discretionary"])
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        openTab("tab.wallet", in: app)
        expectText("¥0.00", for: app.staticTexts["wallet.cash"])
        tap(app.buttons["credit.花呗"])
        expectText("¥25.50", for: app.staticTexts["credit.total"])
        expectField("可用额度", "¥974.50", in: app)
        capture(app, "22-OpeningAccount")
    }

    private func addRent(_ app: XCUIApplication, monthly: Bool = false) {
        let button = app.buttons["plan.addBill"]
        for _ in 0..<3 {
            if button.exists && button.isHittable && button.frame.maxY < app.frame.height - 120 { break }
            app.swipeUp()
        }
        tap(button)
        input("房租", in: app.textFields["bill.name"])
        input("5000", in: app.textFields["bill.amount"])
        finishEditing(app)
        if monthly { tap(app.switches["bill.monthly"].switches.firstMatch) }
        save(app)
    }

    private func tapDetailAction(_ identifier: String, in app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["账单详情"].waitForExistence(timeout: 5))
        let action = app.buttons[identifier]
        if !action.exists || !action.isHittable { app.swipeUp() }
        tap(action)
    }

    func testPlanTrialAndRecurringBill() throws {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "10000")
        openTab("tab.wallet", in: app)
        tap(app.buttons["home.addCredit"])
        save(app)
        openTab("tab.plan", in: app)
        tap(app.buttons["plan.settings"])
        tap(app.buttons["每月固定"])
        let calendar = Calendar(identifier: .gregorian)
        let payday = try XCTUnwrap(calendar.date(byAdding: .day, value: 25, to: Date()))
        input(String(calendar.component(.day, from: payday)), in: app.textFields["plan.day"])
        input("3000", in: app.textFields["plan.emergency"])
        finishEditing(app)
        tap(app.buttons["按天"])
        input("70", in: app.textFields["plan.living"])
        finishEditing(app)
        capture(app, "23-PlanSettings")
        save(app)
        addRent(app, monthly: true)
        expectText("¥2,000.00", for: app.staticTexts["plan.discretionary"])
        XCTAssertTrue(app.staticTexts["plan.projected"].label.contains("¥5,000.00"))
        capture(app, "24-PlanBreakdown")
        tap(app.buttons["plan.breakdown"])
        XCTAssertTrue(app.navigationBars["可支配金额明细"].waitForExistence(timeout: 5))
        capture(app, "24a-Calculation")
        tap(app.buttons["plan.calculation.done"])
        openTab("tab.home", in: app)
        let free = app.staticTexts["home.discretionary"]
        expectText("¥2,000.00", for: free)
        expectText("¥5,000.00", for: app.staticTexts["home.projected"])
        XCTAssertTrue(app.staticTexts["home.daily"].label.contains("¥80.00"))
        XCTAssertTrue(app.buttons["home.next"].label.contains("房租"))
        capture(app, "25-PlanHome")
        tap(app.buttons["home.trial"])
        input("500", in: app.textFields["trial.amount"])
        expectText("¥1,500.00", for: app.staticTexts["trial.left"])
        expectText("¥2,000.00", for: app.staticTexts["trial.before"])
        expectText("¥80.00", for: app.staticTexts["trial.beforeDaily"])
        XCTAssertTrue(app.staticTexts["trial.daily"].label.contains("¥60.00"))
        let keyboard = app.buttons["trial.keyboard"]
        if keyboard.exists && keyboard.isHittable { tap(keyboard) }
        XCTAssertTrue(app.staticTexts["基本生活费还差 ¥250.00。"].waitForExistence(timeout: 5))
        tap(app.buttons["trial.method"])
        tap(app.buttons["花呗"])
        expectText("¥1,500.00", for: app.staticTexts["trial.left"])
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "预计还款日")).firstMatch.waitForExistence(
                timeout: 5))
        capture(app, "26-Trial")
        tap(app.buttons["trial.done"])
        expectText("¥2,000.00", for: free)
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        tap(app.buttons["home.mask"])
        expectText("••••••", for: free)
        expectText("••••", for: app.staticTexts["home.projected"])
        XCTAssertFalse(app.buttons["home.next"].label.contains("5,000"))
        tap(app.buttons["home.next"])
        tap(app.buttons["privacy.cancel"])
        expectText("••••••", for: free)
        openTab("tab.plan", in: app)
        expectText("••••••", for: app.staticTexts["plan.discretionary"])
        XCTAssertTrue(app.buttons["plan.settings"].isEnabled)
        XCTAssertFalse(app.staticTexts["plan.projected"].label.contains("5,000"))
        XCTAssertFalse(app.buttons["plan.personal"].exists)
        capture(app, "27-PlanMasked")
        tap(app.buttons["plan.settings"])
        XCTAssertTrue(app.buttons["privacy.cancel"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["plan.emergency"].exists)
        tap(app.buttons["privacy.cancel"])
        expectText("••••••", for: app.staticTexts["plan.discretionary"])
        app.terminate()
        app.launch()
        expectText("••••••", for: free)
        tap(app.buttons["home.mask"])
        expectText("¥2,000.00", for: free)
        tap(app.buttons["home.next"])
        capture(app, "28-RecordRent")
        save(app)
        XCTAssertFalse(app.buttons["home.next"].exists)
        expectText("¥5,000.00", for: app.staticTexts["home.spent"])
        expectText("¥2,000.00", for: free)
        expectCash("¥5,000.00", in: app)
        tap(app.buttons["entry.active"])
        tapDetailAction("detail.undo", in: app)
        tap(app.buttons["确认撤销"])
        expectText("¥2,000.00", for: free)
        expectCash("¥10,000.00", in: app)
        XCTAssertTrue(app.buttons["home.next"].waitForExistence(timeout: 5))
        openTab("tab.plan", in: app)
        let billRow = app.buttons.matching(identifier: "plan.bill.房租").firstMatch
        if !billRow.isHittable { app.swipeUp() }
        tap(billRow)
        tap(app.buttons["bill.cancel"])
        tap(app.buttons["仅跳过这一次"])
        expectText("¥7,000.00", for: app.staticTexts["plan.discretionary"])
    }

    func testLinkExistingExpenseWithoutDuplicate() {
        let app = launch()
        addAccount(app, name: "储蓄卡", balance: "9000")
        tap(app.buttons["home.newEntry"])
        tapKeypad("5000", in: app)
        input("本月房租", in: app.textFields["entry.memo"])
        finishEditing(app)
        save(app)
        openTab("tab.plan", in: app)
        addRent(app)
        expectText("−¥1,000.00", for: app.staticTexts["plan.discretionary"])
        let billRow = app.buttons["plan.bill.房租"]
        if !billRow.isHittable { app.swipeUp() }
        tap(billRow)
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        tap(app.buttons["bill.match"])
        capture(app, "29-ExistingExpense")
        save(app)
        expectText("¥4,000.00", for: app.staticTexts["plan.discretionary"])
        openTab("tab.home", in: app)
        expectText("¥5,000.00", for: app.staticTexts["home.spent"])
        XCTAssertEqual(app.buttons.matching(identifier: "entry.active").count, 1)
        tap(app.buttons["entry.active"])
        tapDetailAction("detail.unlink", in: app)
        tap(app.buttons["确认解除"])
        expectText("−¥1,000.00", for: app.staticTexts["home.discretionary"])
        expectCash("¥4,000.00", in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "entry.active").count, 1)
        capture(app, "30-Deficit")
    }

    func testScheduledPayerGapDoesNotReduceCombinedCashTwice() {
        let app = launch()
        addAccount(app, name: "日用卡", balance: "500")
        addAccount(app, name: "工资卡", balance: "9500", first: false)
        openTab("tab.plan", in: app)
        let addBtn = app.buttons["plan.addBill"]
        if !addBtn.isHittable { app.swipeUp() }
        tap(addBtn)
        input("物业费", in: app.textFields["bill.name"])
        input("700", in: app.textFields["bill.amount"])
        finishEditing(app)
        tap(app.buttons["bill.account"])
        tap(app.buttons["日用卡"])
        save(app)
        expectText("¥9,300.00", for: app.staticTexts["plan.discretionary"])
        openTab("tab.home", in: app)
        let warning = app.buttons["home.gap"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertTrue(warning.label.contains("日用卡") && warning.label.contains("¥200.00"))
        expectText("¥9,300.00", for: app.staticTexts["home.discretionary"])
        capture(app, "31-PayerGap")
        tap(app.buttons["home.mask"])
        XCTAssertFalse(warning.exists)
        tap(app.buttons["home.mask"])
        tap(app.buttons["home.next"])
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        tap(app.buttons["bill.payer"])
        tap(app.buttons["工资卡"])
        save(app)
        expectText("¥700.00", for: app.staticTexts["home.spent"])
        expectText("¥9,300.00", for: app.staticTexts["home.discretionary"])
        expectCash("¥9,300.00", in: app)
        XCTAssertFalse(warning.exists || app.buttons["home.next"].exists)
    }

    func testConfirmMatchingBillFromNormalEntry() {
        let app = launch()
        addAccount(app, name: "记账卡", balance: "8000")
        openTab("tab.plan", in: app)
        addRent(app)
        openTab("tab.home", in: app)
        expectText("¥3,000.00", for: app.staticTexts["home.discretionary"])
        tap(app.buttons["home.newEntry"])
        tapKeypad("5000", in: app)
        // Selecting the match scrolls the memo behind the navigation bar on compact screens.
        input("本月租金", in: app.textFields["entry.memo"])
        finishEditing(app)
        let match = app.buttons["entry.bill.房租"]
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        XCTAssertFalse(match.isSelected)
        tap(match)
        XCTAssertTrue(match.isSelected)
        capture(app, "32-ConfirmMatch")
        save(app)
        expectText("¥3,000.00", for: app.staticTexts["home.discretionary"])
        expectText("¥5,000.00", for: app.staticTexts["home.spent"])
        expectCash("¥3,000.00", in: app)
        XCTAssertFalse(app.buttons["home.next"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "entry.active").count, 1)
        tap(app.buttons["entry.active"])
        expectField("已关联待付", "房租", in: app)
        expectField("备注", "本月租金", in: app)
    }
}
