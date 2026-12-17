import XCTest

extension LedgerAppTests {
    func financeBill(_ app: XCUIApplication, name: String, amount: String, payer: String? = nil) {
        let button = app.buttons["plan.addBill"]
        for _ in 0..<4 {
            if button.exists && button.isHittable && button.frame.maxY < app.frame.height - 100 { break }
            app.swipeUp()
        }
        tap(button)
        input(name, in: app.textFields["bill.name"])
        input(amount, in: app.textFields["bill.amount"])
        let done = app.toolbars.buttons["完成"].firstMatch
        if done.exists && done.isHittable { tap(done) }
        if let payer {
            tap(app.buttons["bill.account"])
            tap(app.buttons[payer])
        }
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.buttons["editor.save"].waitForNonExistence(timeout: 6))
    }
}

@MainActor
final class FinanceUITests: LedgerAppTests {
    private func offset(_ count: Int) throws -> String {
        let calendar = Calendar(identifier: .gregorian)
        let date = try XCTUnwrap(calendar.date(byAdding: .day, value: count, to: Date()))
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func find(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        for _ in 0..<5 {
            if element.waitForExistence(timeout: 1), element.isHittable, element.frame.maxY < app.frame.height - 40 {
                return element
            }
            app.swipeUp()
        }
        return element
    }

    private func done(_ app: XCUIApplication) {
        let button = app.toolbars.buttons["完成"].firstMatch
        if button.exists && button.isHittable { tap(button) }
    }

    private func save(_ app: XCUIApplication) {
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.buttons["editor.save"].waitForNonExistence(timeout: 6))
    }

    private func analysis(_ app: XCUIApplication, containing text: String) {
        let entry = app.buttons["home.analysis"]
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: entry)
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 7), .completed)
        tap(find(entry, in: app))
        XCTAssertTrue(app.navigationBars["财务分析"].waitForExistence(timeout: 5))
    }

    func testCashWarningTimelineAndMaskStayInSyncAfterIncome() {
        let app = launch()
        addAccount(app, name: "日用卡", balance: "500")
        addAccount(app, name: "工资卡", balance: "700", first: false)
        openTab("tab.plan", in: app)
        financeBill(app, name: "房租", amount: "1500", payer: "日用卡")
        openTab("tab.home", in: app)
        expectText("−¥300.00", for: app.staticTexts["home.discretionary"])
        XCTAssertTrue(app.buttons["home.plan"].label.contains("可支配金额"))
        XCTAssertTrue(app.buttons["home.next"].label.contains("今天 待付"))
        XCTAssertFalse(app.buttons["home.next"].label.contains("即将到期"))
        XCTAssertTrue(app.buttons["home.gap"].label.contains("¥1,000.00"))
        capture(app, "Q01-Overview")
        analysis(app, containing: "¥300.00")
        expectText("¥300.00", for: app.staticTexts["forecast.cash"])
        expectText("¥1,200.00", for: app.staticTexts["forecast.opening"])
        expectText("¥1,500.00", for: app.staticTexts["forecast.due"])
        XCTAssertTrue(app.staticTexts["forecast.firstCash"].label.contains(today))
        capture(app, "Q02-Shortfall")
        app.swipeUp()
        expectField("本期预算缺口", "¥300.00", in: app)
        _ = find(app.buttons["finance.plan"], in: app)
        let timeline = app.otherElements["forecast.timeline"]
        XCTAssertTrue(timeline.staticTexts["房租"].exists)
        XCTAssertTrue(timeline.staticTexts["¥1,500.00"].exists)
        expectField("扣款后现金", "−¥300.00", in: app)
        capture(app, "Q03-Timeline")
        tap(app.buttons["credit.mask"])
        XCTAssertTrue(app.buttons["privacy.reveal"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["forecast.cash"].exists || app.buttons["finance.rank"].exists)
        capture(app, "Q13-Hidden")
        tap(app.buttons["privacy.reveal"])
        expectText("¥300.00", for: app.staticTexts["forecast.cash"])
        tap(find(app.buttons["finance.plan"], in: app))
        expectText("−¥300.00", for: app.staticTexts["plan.discretionary"])
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["home.mask"])
        XCTAssertFalse(app.buttons["home.analysis"].label.contains("300"))
        XCTAssertTrue(app.buttons["home.plan"].label.contains("还能花"))
        tap(app.buttons["home.mask"])
        expectCash("¥1,200.00", in: app)
        tap(app.buttons["home.newEntry"])
        tap(app.segmentedControls.buttons["收入"])
        tapKeypad("1000", in: app)
        save(app)
        expectText("¥700.00", for: app.staticTexts["home.discretionary"])
        analysis(app, containing: "财务分析")
        expectText("¥700.00", for: app.staticTexts["forecast.cash"])
        XCTAssertFalse(app.staticTexts["forecast.firstCash"].exists)
        capture(app, "Q20-Recovered")
    }

    func testPaydayLivingFloorAndManualLedgerWithoutImports() throws {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "1800")
        openTab("tab.plan", in: app)
        tap(app.buttons["plan.settings"])
        tap(app.buttons["每月固定"])
        let payday = try XCTUnwrap(Int(try offset(10).suffix(2)))
        input(String(payday), in: app.textFields["plan.day"])
        input("500", in: app.textFields["plan.emergency"])
        done(app)
        tap(app.buttons["按天"])
        input("80", in: app.textFields["plan.living"])
        done(app)
        save(app)
        financeBill(app, name: "房租", amount: "750")
        openTab("tab.home", in: app)
        expectText("¥550.00", for: app.staticTexts["home.discretionary"])
        analysis(app, containing: "生活费不足")
        expectText("¥1,050.00", for: app.staticTexts["forecast.cash"])
        XCTAssertFalse(app.staticTexts["forecast.firstCash"].exists)
        expectField("本期预算缺口", "¥250.00", in: app)
        let first = app.staticTexts["forecast.firstBudget"]
        XCTAssertTrue(first.label.contains(try offset(6)))
        capture(app, "Q04-Payday")
        tap(app.segmentedControls["finance.page"].buttons["小额消费"])
        expectText("¥0.00", for: app.staticTexts["finance.small.total"])
        expectText("前 30 天没有小额消费记录", for: app.staticTexts["finance.small.change"])
        tap(app.segmentedControls["finance.page"].buttons["心愿影响"])
        tap(app.buttons["impact.wishlist"])
        XCTAssertTrue(app.buttons["wishes.add"].waitForExistence(timeout: 6))
    }

    func testPayingAStatementEarlyMovesTheFirstShortDayWithoutCountingTheDebtTwice() throws {
        // Use the next of the two default payment days, always within the rolling window.
        let day = try XCTUnwrap(Int(today.suffix(2)))
        let useCard = (10..<25).contains(day)
        let name = useCard ? "日用信用卡" : "花呗"
        let dueDay = useCard ? 25 : 10
        let upcoming = try (1...17).map { try offset($0) }
        let due = try XCTUnwrap(upcoming.first { Int($0.suffix(2)) == dueDay })
        let app = launch()
        addAccount(app, name: "工资卡", balance: "3000")
        openTab("tab.wallet", in: app)
        tap(app.buttons["home.addCredit"])
        if useCard {
            tap(app.buttons["account.kind"])
            tap(app.buttons["信用卡"])
            input(name, in: app.textFields["account.name"])
        }
        input("1150", in: app.textFields["account.balance"])
        save(app)
        tap(app.buttons["credit.\(name)"])
        tap(app.buttons["credit.close"])
        save(app)
        tap(app.navigationBars.buttons.firstMatch)
        openTab("tab.plan", in: app)
        financeBill(app, name: "房租", amount: "2000")
        openTab("tab.home", in: app)
        expectText("−¥150.00", for: app.staticTexts["home.discretionary"])
        analysis(app, containing: "¥150.00")
        expectText("¥3,000.00", for: app.staticTexts["forecast.opening"])
        expectText("¥3,150.00", for: app.staticTexts["forecast.due"])
        expectText("¥150.00", for: app.staticTexts["forecast.cash"])
        XCTAssertTrue(app.staticTexts["forecast.firstCash"].label.contains(due))
        capture(app, "Q17-CreditSchedule")
        app.swipeUp()
        XCTAssertTrue(find(app.staticTexts[due], in: app).isHittable)
        capture(app, "Q18-CreditTimeline")
        tap(app.navigationBars.buttons.firstMatch)
        openTab("tab.wallet", in: app)
        tap(app.buttons["credit.\(name)"])
        tap(app.buttons["statement.open"])
        tap(app.buttons["statement.repay"])
        tap(app.buttons["payment.full"])
        save(app)
        expectText("¥0.00", for: app.staticTexts["statement.remaining"])
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        openTab("tab.activity", in: app)
        tap(app.buttons["agent.open"])
        tap(find(app.buttons["agent.analysis"], in: app))
        expectText("¥1,850.00", for: app.staticTexts["forecast.opening"])
        expectText("¥2,000.00", for: app.staticTexts["forecast.due"])
        expectText("¥150.00", for: app.staticTexts["forecast.cash"])
        XCTAssertTrue(app.staticTexts["forecast.firstCash"].label.contains(today))
        capture(app, "Q19-AfterRepayment")
    }

    func testSmallSpendingComparisonUsesHistoryAndOpensOnlyTheRepeatedGroup() throws {
        let old = try offset(-35)
        let past = try offset(-4)
        let lines = """
            交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号
            \(old) 09:00:00,云朵咖啡,支出,10.00,工资卡,交易成功,OLD-100
            \(past) 09:00:00,云朵咖啡,支出,15.90,工资卡,交易成功,NEW-101
            \(past) 14:00:00,云朵咖啡,支出,15.90,工资卡,交易成功,NEW-102
            \(today) 00:00:01,云朵咖啡,支出,15.90,工资卡,交易成功,NEW-103
            \(today) 00:00:02,地铁出行,支出,3.20,工资卡,交易成功,NEW-104
            \(today) 00:00:03,云朵面馆,支出,12.50,工资卡,交易成功,NEW-105
            """
        let app = launch(statement: lines)
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        tap(find(app.buttons["imports.choose"], in: app))
        let history = app.switches["preview.history"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 6))
        history.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        expectText("¥73.40", for: app.staticTexts["preview.amount.新增支出"])
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        openTab("tab.home", in: app)
        expectText("¥31.60", for: app.staticTexts["home.spent"])
        capture(app, "Q05-Increase")
        analysis(app, containing: "¥53.40")
        expectText("¥63.40", for: app.staticTexts["finance.small.total"])
        expectText("比前 30 天多 ¥53.40", for: app.staticTexts["finance.small.change"])
        let group = app.buttons["finance.small.group"]
        XCTAssertTrue(group.label.contains("云朵咖啡") && group.label.contains("¥47.70"))
        capture(app, "Q06-Comparison")
        tap(find(group, in: app))
        expectText("¥47.70", for: app.staticTexts["small.total"])
        capture(app, "Q07-Merchant")
        tap(app.navigationBars.buttons.firstMatch)
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["finance.small.driver"].waitForExistence(timeout: 6))
        capture(app, "Q08-Category")
        tap(find(app.buttons["finance.small.all"], in: app))
        expectText("¥63.40", for: app.staticTexts["small.total"])
    }
}
