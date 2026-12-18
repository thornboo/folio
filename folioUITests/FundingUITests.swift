import XCTest

@MainActor
final class FundingUITests: LedgerAppTests {
    private func save(_ app: XCUIApplication) {
        let button = app.buttons["editor.save"]
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        tap(button)
        XCTAssertTrue(button.waitForNonExistence(timeout: 6))
    }

    private func reveal(_ item: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            if item.exists && item.isHittable && item.frame.maxY < app.frame.height - 105 { break }
            app.swipeUp()
        }
        XCTAssertTrue(item.isHittable)
    }

    private func setFloor(_ app: XCUIApplication) {
        let option = app.segmentedControls.buttons["按天"]
        if !option.isHittable { app.swipeUp() }
        tap(option)
        input("50", in: app.textFields["plan.living"])
        save(app)
    }

    func testMissingFloorAndDailyTrialUseTheCurrentLedger() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        openTab("tab.plan", in: app)
        tap(app.buttons["plan.personal"])
        expectText("还缺一项生活费设置", for: app.staticTexts["funding.title"])
        XCTAssertFalse(app.staticTexts["funding.amount"].exists)
        capture(app, "J01-Needs")
        tap(app.buttons["funding.setFloor"])
        setFloor(app)
        XCTAssertTrue(app.buttons["funding.close"].waitForNonExistence(timeout: 6))
        tap(app.buttons["plan.personal"])
        let mode = app.segmentedControls["funding.mode"]
        tap(mode.buttons["存款上限"])
        let result = app.staticTexts["funding.amount"]
        expectText("¥3,500.00", for: result)
        capture(app, "J02-Ceiling")
        tap(mode.buttons["每天花"])
        XCTAssertTrue(result.waitForNonExistence(timeout: 4))
        let field = app.textFields["funding.input"]
        input("80", in: field)
        expectText("¥2,600.00", for: result)
        let done = app.toolbars.buttons["完成"].firstMatch
        if done.exists && done.isHittable { tap(done) }
        capture(app, "J03-Daily")
        tap(mode.buttons["想多存"])
        input("4000", in: field)
        expectText("距离试算目标还差", for: app.staticTexts["funding.title"])
        expectText("¥500.00", for: result)
        field.typeText(".001")
        XCTAssertTrue(result.waitForNonExistence(timeout: 4))
        tap(app.buttons["funding.close"])
        expectText("¥5,000.00", for: app.staticTexts["plan.discretionary"])
        openTab("tab.home", in: app)
        expectCash("¥5,000.00", in: app)
    }

    func testChatCarriesOverOneTrialAndClearsItWhenAmountsAreHidden() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        openTab("tab.plan", in: app)
        tap(app.buttons["plan.settings"])
        setFloor(app)
        financeBill(app, name: "房租", amount: "2000", payer: "工资卡")
        openTab("tab.home", in: app)
        expectText("¥3,000.00", for: app.staticTexts["home.discretionary"])
        tap(app.buttons["home.questions"])
        ask("再存500元，每天能花多少？", in: app)
        expectText("¥83.33", for: app.staticTexts["questions.amount"])
        ask("那改成300呢？", in: app)
        expectText("¥90.00", for: app.staticTexts["questions.amount"])
        let link = app.buttons["questions.plan"]
        reveal(link, in: app)
        capture(app, "J04-Conversation")
        tap(link)
        expectText("¥90.00", for: app.staticTexts["funding.amount"])
        XCTAssertEqual(app.textFields["funding.input"].value as? String, "300.00")
        capture(app, "J05-Save")
        app.swipeUp()
        capture(app, "J06-Bills")
        tap(app.buttons["funding.close"])
        tap(app.buttons["credit.mask"])
        XCTAssertTrue(app.buttons["privacy.reveal"].waitForExistence(timeout: 6))
        XCTAssertFalse(link.exists)
        tap(app.buttons["privacy.reveal"])
        XCTAssertTrue(app.buttons["questions.try.funding"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["questions.amount"].exists)
        tap(app.navigationBars.buttons.firstMatch)
        expectText("¥3,000.00", for: app.staticTexts["home.discretionary"])
    }
}
