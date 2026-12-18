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

    func testSettingLivingCostsFromChatDismissesTheEditorBeforeReturningToAFreshQuestion() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "2000")
        tap(app.buttons["home.questions"])
        ask("帮我做个资金计划", in: app)
        let link = app.buttons["questions.plan"]
        reveal(link, in: app)
        tap(link)
        tap(app.buttons["funding.setFloor"])
        setFloor(app)
        XCTAssertTrue(app.buttons["funding.close"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.buttons["questions.try.funding"].waitForExistence(timeout: 6))
        XCTAssertFalse(link.exists)
        XCTAssertFalse(app.staticTexts["questions.text"].exists)
        ask("本期最多能存多少钱？", in: app)
        expectText("¥500.00", for: app.staticTexts["questions.amount"])
        tap(app.navigationBars.buttons.firstMatch)
        expectCash("¥2,000.00", in: app)
    }

    func testOneSavingsConfirmationKeepsCashAndRecomputesTheNextPlan() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        openTab("tab.plan", in: app)
        tap(app.buttons["plan.settings"])
        setFloor(app)
        let segment = app.segmentedControls["plan.segment"]
        tap(segment.buttons["储蓄"])
        tap(app.buttons["savings.add"])
        input("旅行基金", in: app.textFields["savings.name"])
        let done = app.toolbars.buttons["完成"].firstMatch
        if done.exists && done.isHittable { tap(done) }
        tap(app.segmentedControls["savings.schedule"].buttons["固定金额"])
        input("500", in: app.textFields["savings.monthly"])
        save(app)
        tap(segment.buttons["资金计划"])
        capture(app, "J07-Entry")
        tap(app.buttons["plan.personal"])
        expectText("¥500.00", for: app.staticTexts["funding.amount"])
        let reserve = app.buttons["funding.savings.旅行基金"]
        reveal(reserve, in: app)
        capture(app, "J08-Goals")
        tap(reserve)
        let value = app.textFields["savings.amount"]
        XCTAssertTrue(value.waitForExistence(timeout: 6))
        XCTAssertEqual(value.value as? String, "500.00")
        expectField("操作后可支配", "¥4,500.00", in: app)
        capture(app, "J09-Reserve")
        tap(app.buttons["取消"].firstMatch)
        XCTAssertTrue(value.waitForNonExistence(timeout: 5))
        expectText("¥500.00", for: app.staticTexts["funding.amount"])
        tap(reserve)
        save(app)
        XCTAssertTrue(app.buttons["funding.close"].waitForNonExistence(timeout: 6))
        expectText("¥4,500.00", for: app.staticTexts["plan.discretionary"])
        tap(app.buttons["plan.personal"])
        expectText("¥150.00", for: app.staticTexts["funding.amount"])
        XCTAssertFalse(reserve.exists)
        tap(app.buttons["funding.close"])
        tap(segment.buttons["储蓄"])
        expectText("¥500.00", for: app.staticTexts["savings.total"])
        openTab("tab.home", in: app)
        expectCash("¥5,000.00", in: app)
        expectText("¥4,500.00", for: app.staticTexts["home.discretionary"])
    }

    func testAnActiveWishRequiresConfirmationOfItsShare() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "2000")
        openTab("tab.plan", in: app)
        tap(app.buttons["plan.settings"])
        setFloor(app)
        let segment = app.segmentedControls["plan.segment"]
        tap(segment.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "心愿单")).firstMatch)
        tap(app.buttons["wishes.add"])
        input("耳机", in: app.textFields["wish.name"])
        input("800", in: app.textFields["wish.amount"])
        save(app)
        let row = app.buttons["wish.row.耳机"]
        reveal(row, in: app)
        tap(row)
        tap(app.buttons["wish.start"])
        XCTAssertTrue(app.buttons["wish.save"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons.firstMatch)
        tap(segment.buttons["资金计划"])
        tap(app.buttons["plan.personal"])
        expectText("¥500.00", for: app.staticTexts["funding.amount"])
        let button = app.buttons["funding.wish.耳机"]
        reveal(button, in: app)
        capture(app, "J10-Wish")
        tap(button)
        let amount = app.textFields["wish.money"]
        XCTAssertTrue(amount.waitForExistence(timeout: 6))
        XCTAssertEqual(amount.value as? String, "500.00")
        capture(app, "J11-WishConfirm")
        save(app)
        XCTAssertTrue(app.buttons["funding.close"].waitForNonExistence(timeout: 6))
        expectText("¥1,500.00", for: app.staticTexts["plan.discretionary"])
        openTab("tab.home", in: app)
        expectCash("¥2,000.00", in: app)
    }

    func testUnassignedTrialCanCreateAGoalWithoutReservingMoney() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "2000")
        openTab("tab.plan", in: app)
        tap(app.buttons["plan.settings"])
        setFloor(app)
        tap(app.buttons["plan.personal"])
        tap(app.segmentedControls["funding.mode"].buttons["存款上限"])
        expectText("¥500.00", for: app.staticTexts["funding.amount"])
        let add = app.buttons["funding.newGoal"]
        reveal(add, in: app)
        tap(add)
        let target = app.textFields["savings.target"]
        XCTAssertTrue(target.waitForExistence(timeout: 6))
        XCTAssertEqual(target.value as? String, "500.00")
        // Save with a live text focus, including when the keyboard has not been dismissed.
        input("备用资金", in: app.textFields["savings.name"])
        save(app)
        XCTAssertTrue(app.buttons["funding.close"].waitForNonExistence(timeout: 6))
        expectText("¥2,000.00", for: app.staticTexts["plan.discretionary"])
        tap(app.buttons["plan.personal"])
        tap(app.segmentedControls["funding.mode"].buttons["存款上限"])
        let choose = app.buttons["funding.choose"]
        reveal(choose, in: app)
        tap(choose)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "备用资金")).firstMatch)
        let amount = app.textFields["savings.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 6))
        XCTAssertEqual(amount.value as? String, "500.00")
        save(app)
        XCTAssertTrue(app.buttons["funding.close"].waitForNonExistence(timeout: 6))
        expectText("¥1,500.00", for: app.staticTexts["plan.discretionary"])
    }
}
