import XCTest

@MainActor
final class AgentUITests: LedgerAppTests {
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        for _ in 0..<4 {
            if element.waitForExistence(timeout: 1) && element.isHittable { break }
            app.swipeUp()
        }
        return element
    }

    func testFourSampleFilesExplainThreeFindingsAndTrialLeavesAnEmptyLedger() {
        let app = launch()
        tap(reveal(app.buttons["agent.demo"], in: app))
        expectText("3 笔待核对", for: app.staticTexts["agent.pending"])
        capture(app, "A01-Demo")
        let details = app.descendants(matching: .any)["agent.breakdown"].firstMatch
        tap(details)
        expectField("重复 1", "跳过 1", in: app)
        capture(app, "A07-Breakdown")
        tap(details)
        for i in 0..<3 {
            tap(reveal(app.buttons["agent.item.\(i)"], in: app))
            XCTAssertTrue(app.navigationBars["查看依据"].waitForExistence(timeout: 5))
            if i == 0 {
                expectText("若确认这笔退款，净支出为 ¥20.00", for: app.staticTexts["agent.evidence.net"])
                capture(app, "A02-Refund")
            }
            XCTAssertFalse(app.buttons["review.ignore"].exists)
            tap(app.buttons["agent.evidence.done"])
        }
        expectText("¥16.80", for: reveal(app.staticTexts["agent.shared"], in: app))
        expectText("¥5,040.00", for: app.staticTexts["agent.cash"])
        expectText("¥60.00", for: app.staticTexts["agent.expense"])
        expectText("¥60.00", for: app.staticTexts["agent.small"])
        input("100", in: reveal(app.textFields["agent.trial.amount"], in: app))
        tap(reveal(app.buttons["agent.trial.run"], in: app))
        expectText("¥4,940.00", for: app.staticTexts["agent.trial.remaining"])
        expectText("¥5,040.00", for: app.staticTexts["agent.cash"])
        capture(app, "A03-Trial")
        tap(app.navigationBars.buttons.firstMatch)
        XCTAssertTrue(app.buttons["home.firstAccount"].waitForExistence(timeout: 4))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["home.firstAccount"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["agent.cash"].exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
    }

    func testOnlyExplicitNativeReviewChangesPendingItemsAfterRelaunch() {
        let csv = """
            交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号
            \(today) 00:00:01,云朵咖啡,支出,16.80,工资卡,交易成功,ALI-001
            \(today) 00:00:02,转账,支出,30.00,工资卡,交易成功,ALI-002
            """
        let app = launch(statement: csv)
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        tap(reveal(app.buttons["imports.choose"], in: app))
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.buttons["imports.review.转账"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons.firstMatch)
        capture(app, "A04-Activity")
        tap(app.buttons["agent.open"])
        expectText("1 笔待核对", for: app.staticTexts["agent.pending"])
        expectText("¥4,983.20", for: app.staticTexts["agent.cash"])
        capture(app, "A05-Review")
        tap(app.buttons["agent.item.0"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForExistence(timeout: 5))
        tap(app.navigationBars["核对流水"].buttons["取消"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        openTab("tab.activity", in: app)
        tap(app.buttons["agent.open"])
        expectText("1 笔待核对", for: app.staticTexts["agent.pending"])
        XCTAssertTrue(app.staticTexts["agent.resumed"].waitForExistence(timeout: 5))
        tap(reveal(app.buttons["agent.demo"], in: app))
        expectText("3 笔待核对", for: app.staticTexts["agent.pending"])
        tap(app.navigationBars.buttons.firstMatch)
        expectText("1 笔待核对", for: app.staticTexts["agent.pending"])
        expectText("¥4,983.20", for: app.staticTexts["agent.cash"])
        tap(app.buttons["agent.item.0"])
        tap(reveal(app.buttons["review.ignore"], in: app))
        tap(app.buttons["确认忽略"])
        XCTAssertTrue(app.navigationBars["核对流水"].waitForNonExistence(timeout: 6))
        expectText("没有待核对的流水", for: app.staticTexts["agent.pending"])
        XCTAssertFalse(app.buttons["agent.item.0"].exists)
        tap(app.navigationBars.buttons.firstMatch)
        openTab("tab.home", in: app)
        expectCash("¥4,983.20", in: app)
    }

    func testLocalShortcutsKeepManualReviewAvailableWithoutAProvider() {
        let csv = """
            交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号
            \(today) 00:00:01,百合面馆,支出,28.50,工资卡,交易成功,LOCAL-001
            \(today) 00:00:02,百合面馆,收入,8.50,工资卡,退款成功,LOCAL-002
            """
        let app = launch(statement: csv)
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        tap(reveal(app.buttons["imports.choose"], in: app))
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.buttons["imports.review.百合面馆"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["agent.open"])
        expectText("退款 1", for: app.staticTexts["agent.priorities"])
        capture(app, "F09-LocalReview")
        tap(reveal(app.buttons["agent.item.0"], in: app))
        expectField("确认后净支出", "¥20.00", in: app)
        let review = app.navigationBars.buttons["actions.reviewOriginal"]
        let confirm = app.buttons["actions.confirm"]
        XCTAssertFalse(confirm.isEnabled)
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertTrue(review.isHittable)
        XCTAssertLessThan(review.frame.maxY, confirm.frame.minY)
        capture(app, "F10-ManualAlternative")
        let received = reveal(app.switches["actions.received"].firstMatch, in: app)
        if received.frame.maxY > confirm.frame.minY - 10 { app.swipeUp() }
        XCTAssertLessThanOrEqual(received.frame.maxY, confirm.frame.minY)
        received.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 4))
        tap(review)
        tap(app.navigationBars["核对流水"].buttons["取消"])
        XCTAssertTrue(app.buttons["actions.cancel"].waitForExistence(timeout: 5))
        XCTAssertFalse(confirm.isEnabled)
        XCTAssertEqual(received.value as? String, "0")
        tap(app.buttons["actions.cancel"])
        XCTAssertTrue(app.buttons["actions.cancel"].waitForNonExistence(timeout: 5))
        tap(reveal(app.buttons["agent.openSmall"], in: app))
        expectText("¥28.50", for: app.staticTexts["focus.total"])
        tap(app.buttons["actions.close"])
        expectText("¥4,971.50", for: app.staticTexts["agent.cash"])
        expectText("1 笔待核对", for: app.staticTexts["agent.pending"])
    }

    func testMaskBlocksAmountsAndAccessibilityUntilExplicitReveal() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "1234.56")
        tap(app.buttons["home.mask"])
        openTab("tab.activity", in: app)
        tap(app.buttons["agent.open"])
        XCTAssertTrue(app.buttons["privacy.reveal"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["agent.available"].exists)
        let leaks = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "1,234.56", "1,234.56")
        XCTAssertFalse(app.descendants(matching: .any).matching(leaks).firstMatch.exists)
        capture(app, "A06-Privacy")
        tap(app.buttons["privacy.reveal"])
        expectText("¥1,234.56", for: app.staticTexts["agent.available"])
        tap(reveal(app.buttons["agent.demo"], in: app))
        expectText("3 笔待核对", for: app.staticTexts["agent.pending"])
        tap(app.navigationBars.buttons.firstMatch)
        expectText("¥1,234.56", for: app.staticTexts["agent.available"])
    }
}
