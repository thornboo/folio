import XCTest

@MainActor
final class SavingsUITests: LedgerAppTests {
    private func save(_ app: XCUIApplication) {
        let button = app.buttons["editor.save"]
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        tap(button)
        XCTAssertTrue(button.waitForNonExistence(timeout: 6))
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            if element.waitForExistence(timeout: 1) && element.isHittable { break }
            app.swipeUp()
        }
    }

    private func back(_ app: XCUIApplication) {
        tap(app.navigationBars.buttons.firstMatch)
    }

    private func prepare(_ app: XCUIApplication, scheduled: Bool = false) {
        addAccount(app, name: "工资卡", balance: "5000")
        addAccount(app, name: "储蓄卡", balance: "0", first: false)
        openTab("tab.plan", in: app)
        tap(app.buttons["plan.settings"])
        input("3000", in: app.textFields["plan.emergency"])
        if scheduled {
            let done = app.toolbars.buttons["完成"].firstMatch
            if done.exists && done.isHittable { tap(done) }
            tap(app.segmentedControls.buttons["按天"])
            input("10", in: app.textFields["plan.living"])
        }
        save(app)
        tap(app.segmentedControls["plan.segment"].buttons["储蓄"])
        expectText("¥0.00", for: app.staticTexts["savings.total"])
        capture(app, "S01-Empty")
        tap(app.buttons["savings.add"])
        input("长期储蓄", in: app.textFields["savings.name"])
        if scheduled {
            input("700", in: app.textFields["savings.target"])
            let done = app.toolbars.buttons["完成"].firstMatch
            if done.exists && done.isHittable { tap(done) }
            tap(app.segmentedControls["savings.schedule"].buttons["固定金额"])
            input("500", in: app.textFields["savings.monthly"])
            if done.exists && done.isHittable { tap(done) }
            capture(app, "S14-Schedule")
        }
        save(app)
        tap(app.buttons["savings.row.长期储蓄"])
        expectText("¥0.00", for: app.staticTexts["savings.value"])
    }

    private func transfer(_ amount: String, in app: XCUIApplication, returning: Bool = false) {
        tap(app.buttons["home.newEntry"])
        tap(app.segmentedControls.buttons["转账"])
        if returning { tap(app.buttons["互换转出和转入账户"]) }
        tapKeypad(amount, in: app)
        save(app)
        expectText("¥0.00", for: app.staticTexts["home.spent"])
    }

    private func selectTransfer(in app: XCUIApplication) {
        tap(app.buttons["savings.pickTransfer"])
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "savings.candidate."))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(rows.count, 1)
        capture(app, "S04-Candidate")
        tap(rows.firstMatch)
        XCTAssertTrue(app.textFields["savings.amount"].waitForExistence(timeout: 5))
    }

    func testReserveThenLinkAndReturnKeepsOneDeduction() {
        let app = launch()
        prepare(app)
        tap(app.buttons["savings.reserve"])
        input("500", in: app.textFields["savings.amount"])
        capture(app, "S02-Reserve")
        save(app)
        expectText("¥500.00", for: app.staticTexts["savings.position.工资卡"])
        expectText("+¥500.00", for: app.staticTexts["savings.goalNet"])
        capture(app, "S03-Reserved")
        back(app)
        openTab("tab.home", in: app)
        expectText("¥1,500.00", for: app.staticTexts["home.discretionary"])
        transfer("500", in: app)
        expectText("¥1,500.00", for: app.staticTexts["home.discretionary"])
        openTab("tab.plan", in: app)
        tap(app.buttons["savings.row.长期储蓄"])
        tap(app.buttons["savings.transfer"])
        selectTransfer(in: app)
        expectField("操作后可支配", "¥1,500.00", in: app)
        scrollTo(app.staticTexts["savings.added"], in: app)
        expectField("已有预留转存", "¥500.00", in: app)
        expectField("新增储蓄", "¥0.00", in: app)
        capture(app, "S05-Preview")
        save(app)
        expectText("¥500.00", for: app.staticTexts["savings.position.储蓄卡"])
        expectText("+¥500.00", for: app.staticTexts["savings.goalNet"])
        XCTAssertFalse(app.staticTexts["savings.position.工资卡"].exists)
        capture(app, "S06-Moved")
        tap(app.buttons["credit.mask"])
        expectText("••••••", for: app.staticTexts["savings.value"])
        expectText("••••", for: app.staticTexts["savings.position.储蓄卡"])
        XCTAssertFalse(app.buttons["savings.reserve"].exists)
        XCTAssertFalse(app.buttons["savings.undo"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '500.00'")).firstMatch.exists)
        capture(app, "S07-Masked")
        tap(app.buttons["credit.mask"])
        back(app)
        openTab("tab.home", in: app)
        expectText("¥1,500.00", for: app.staticTexts["home.discretionary"])
        transfer("100", in: app, returning: true)
        expectText("¥1,500.00", for: app.staticTexts["home.discretionary"])
        openTab("tab.plan", in: app)
        tap(app.buttons["savings.row.长期储蓄"])
        tap(app.buttons["savings.withdraw"])
        selectTransfer(in: app)
        expectField("操作后可支配", "¥1,600.00", in: app)
        capture(app, "S08-Return")
        save(app)
        expectText("¥400.00", for: app.staticTexts["savings.value"])
        back(app)
        expectText("+¥400.00", for: app.staticTexts["savings.monthlyNet"])
        capture(app, "S09-Overview")
        tap(app.segmentedControls["plan.segment"].buttons["资金计划"])
        let row = app.staticTexts["储蓄预留"]
        scrollTo(row, in: app)
        XCTAssertTrue(row.exists)
        capture(app, "S10-Budget")
        app.terminate()
        app.launch()
        expectText("¥1,600.00", for: app.staticTexts["home.discretionary"])
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        openTab("tab.wallet", in: app)
        expectText("¥5,000.00", for: app.staticTexts["wallet.cash"])
        XCTAssertTrue(app.buttons["account.工资卡"].label.contains("¥4,600.00"))
        XCTAssertTrue(app.buttons["account.储蓄卡"].label.contains("¥400.00"))
    }

    func testMixedTransferUsesTheExistingReserveAndOnlyAddsTheDifference() {
        let app = launch()
        prepare(app, scheduled: true)
        let suggestion = app.buttons["savings.suggestion"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        capture(app, "S15-Suggestion")
        tap(app.buttons["savings.pause"])
        XCTAssertTrue(app.buttons["savings.resume"].waitForExistence(timeout: 5))
        XCTAssertFalse(suggestion.exists)
        tap(app.buttons["savings.resume"])
        scrollTo(suggestion, in: app)
        tap(suggestion)
        save(app)
        expectText("¥500.00", for: app.staticTexts["savings.value"])
        back(app)
        openTab("tab.home", in: app)
        transfer("800", in: app)
        expectText("¥1,500.00", for: app.staticTexts["home.discretionary"])
        openTab("tab.plan", in: app)
        tap(app.buttons["savings.row.长期储蓄"])
        tap(app.buttons["savings.transfer"])
        selectTransfer(in: app)
        tap(app.buttons["savings.maximum"])
        scrollTo(app.staticTexts["savings.remainder"], in: app)
        expectField("操作后可支配", "¥1,300.00", in: app)
        expectField("已有预留转存", "¥500.00", in: app)
        expectField("新增储蓄", "¥200.00", in: app)
        expectField("保留普通转账", "¥100.00", in: app)
        capture(app, "S16-Mixed")
        save(app)
        expectText("¥700.00", for: app.staticTexts["savings.value"])
        expectText("+¥700.00", for: app.staticTexts["savings.goalNet"])
        capture(app, "S17-Funded")
        let receipt = app.buttons["savings.receipt"].firstMatch
        scrollTo(receipt, in: app)
        tap(receipt)
        let ordinary = app.staticTexts["detail.ordinaryTransfer"]
        scrollTo(ordinary, in: app)
        expectField("保留普通转账", "¥100.00", in: app)
        capture(app, "S18-Partial")
        tap(app.navigationBars.buttons["完成"].firstMatch)
        back(app)
        openTab("tab.home", in: app)
        expectText("¥1,300.00", for: app.staticTexts["home.discretionary"])
        expectCash("¥5,000.00", in: app)
    }

    func testLinkFromLedgerThenDetachWithoutReversingCash() {
        let app = launch()
        prepare(app)
        back(app)
        openTab("tab.home", in: app)
        transfer("500", in: app)
        expectText("¥2,000.00", for: app.staticTexts["home.discretionary"])
        tap(app.buttons["entry.active"].firstMatch)
        let link = app.buttons["detail.linkSavings"]
        scrollTo(link, in: app)
        tap(link)
        tap(app.buttons["存入「长期储蓄」"])
        expectField("操作后可支配", "¥1,500.00", in: app)
        scrollTo(app.staticTexts["savings.added"], in: app)
        expectField("新增储蓄", "¥500.00", in: app)
        capture(app, "S11-Deposit")
        save(app)
        let goal = app.buttons["detail.savings.长期储蓄"]
        scrollTo(goal, in: app)
        XCTAssertFalse(app.buttons["detail.undo"].exists)
        XCTAssertFalse(app.buttons["detail.edit"].exists)
        capture(app, "S12-Linked")
        tap(goal)
        expectText("¥500.00", for: app.staticTexts["savings.value"])
        let undo = app.buttons["savings.undo"].firstMatch
        scrollTo(undo, in: app)
        tap(undo)
        XCTAssertTrue(app.buttons["确认撤销"].waitForExistence(timeout: 6))
        capture(app, "S13-Unlink")
        tap(app.buttons["确认撤销"])
        expectText("¥0.00", for: app.staticTexts["savings.value"])
        back(app)
        openTab("tab.home", in: app)
        expectText("¥2,000.00", for: app.staticTexts["home.discretionary"])
        openTab("tab.wallet", in: app)
        expectText("¥5,000.00", for: app.staticTexts["wallet.cash"])
        XCTAssertTrue(app.buttons["account.工资卡"].label.contains("¥4,500.00"))
        XCTAssertTrue(app.buttons["account.储蓄卡"].label.contains("¥500.00"))
    }
}
