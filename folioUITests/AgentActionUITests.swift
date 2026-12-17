import XCTest

@MainActor
final class AgentActionUITests: LedgerAppTests {
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        for _ in 0..<4 {
            if element.waitForExistence(timeout: 1) && element.isHittable { break }
            app.swipeUp()
        }
        return element
    }

    private func confirm(_ app: XCUIApplication) {
        let button = app.buttons["actions.confirm"]
        tap(button)
        XCTAssertTrue(button.waitForNonExistence(timeout: 6))
    }

    private func verifyReceipt(_ app: XCUIApplication) {
        let received = reveal(app.switches["actions.received"].firstMatch, in: app)
        let confirm = app.buttons["actions.confirm"]
        XCTAssertFalse(confirm.isEnabled)
        if received.frame.maxY > confirm.frame.minY - 10 { app.swipeUp() }
        XCTAssertLessThanOrEqual(received.frame.maxY, confirm.frame.minY)
        received.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 3))
    }

    private func openHistory(_ app: XCUIApplication) {
        let button = app.segmentedControls["actions.section"].buttons["操作记录"]
        if !button.isHittable { app.swipeDown() }
        tap(button)
    }

    func testPracticeRunsAndReversesAllThreeActionsWithoutChangingTheLedger() {
        let app = launch()
        let cash = app.staticTexts["actions.cash"]
        let pending = app.staticTexts["actions.pending"]
        tap(reveal(app.buttons["agent.demo"], in: app))
        expectText("3 笔待核对", for: app.staticTexts["agent.pending"])
        tap(reveal(app.buttons["agent.actions"], in: app))
        expectText("¥5,040.00", for: cash)
        expectText("4 笔待核对", for: pending)
        capture(app, "A11-Practice")

        tap(app.buttons["actions.categories"])
        tap(app.buttons["actions.selectSuggested"])
        XCTAssertTrue(app.buttons["预览 2 笔改动"].waitForExistence(timeout: 4))
        capture(app, "A12-Categories")
        tap(app.buttons["actions.previewCategories"])
        XCTAssertTrue(app.buttons["确认 2 笔分类"].waitForExistence(timeout: 4))
        capture(app, "A13-Preview")
        tap(app.buttons["actions.cancel"])
        tap(app.buttons["actions.previewCategories"])
        confirm(app)
        expectText("已确认 2 笔分类", for: app.staticTexts["actions.result"])
        expectText("¥5,040.00", for: cash)

        tap(reveal(app.buttons["actions.link"], in: app))
        XCTAssertTrue(app.buttons["确认是同一笔消费"].waitForExistence(timeout: 4))
        capture(app, "A14-Link")
        confirm(app)
        expectText("3 笔待核对", for: pending)
        expectText("¥5,040.00", for: cash)
        tap(reveal(app.buttons["actions.refund"], in: app))
        expectField("确认后净支出", "¥20.00", in: app)
        verifyReceipt(app)
        capture(app, "A15-Refund")
        confirm(app)
        expectText("¥5,048.50", for: cash)
        expectText("现金余额 · 当日净支出 ¥51.50", for: app.staticTexts["actions.spending"])
        expectText("2 笔待核对", for: pending)
        capture(app, "A16-After")

        openHistory(app)
        XCTAssertTrue(app.buttons["actions.undo.refund"].waitForExistence(timeout: 4))
        capture(app, "A17-History")
        tap(app.buttons["actions.undo.refund"])
        expectField("冲销后净支出", "¥28.50", in: app)
        capture(app, "A18-UndoRefund")
        confirm(app)
        expectText("¥5,040.00", for: cash)
        expectText("现金余额 · 当日净支出 ¥60.00", for: app.staticTexts["actions.spending"])
        tap(reveal(app.buttons["actions.undo.link"], in: app))
        confirm(app)
        expectText("4 笔待核对", for: pending)
        tap(reveal(app.buttons["actions.undo.classify"], in: app))
        tap(app.buttons["actions.selectUndo"])
        tap(app.buttons["actions.previewUndo"])
        confirm(app)
        expectText("已撤销 2 笔分类", for: app.staticTexts["actions.result"])
        expectText("¥5,040.00", for: cash)
        XCTAssertTrue(reveal(app.staticTexts["actions.reversed.classify"].firstMatch, in: app).exists)
        capture(app, "A19-Reversed")

        tap(app.buttons["actions.close"])
        expectText("3 笔待核对", for: app.staticTexts["agent.pending"])
        tap(app.navigationBars.buttons.firstMatch)
        XCTAssertTrue(app.buttons["home.firstAccount"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["home.firstAccount"].waitForExistence(timeout: 5))
    }

    private func importBills(_ lines: String, balance: String) -> XCUIApplication {
        let header = "交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号"
        let app = launch(statement: header + "\n" + lines)
        addAccount(app, name: "工资卡", balance: balance)
        openImports(in: app)
        tap(reveal(app.buttons["imports.choose"], in: app))
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["agent.open"])
        tap(reveal(app.buttons["agent.actions"], in: app))
        return app
    }

    func testRefundRequiresNewVerificationAfterBackgroundingAndCanBeUndoneAfterRelaunch() {
        let lines = """
            \(today) 00:00:01,云朵面馆,支出,28.50,工资卡,交易成功,DEMO-ALI-001
            \(today) 00:00:02,云朵面馆,收入,8.50,工资卡,退款成功,DEMO-REFUND-002
            """
        let app = importBills(lines, balance: "12345678.90")
        let cash = app.staticTexts["actions.cash"]
        expectText("¥12,345,650.40", for: cash)
        capture(app, "A21-Ledger")
        tap(reveal(app.buttons["actions.refund"], in: app))
        verifyReceipt(app)
        XCUIDevice.shared.press(.home)
        XCTAssertNotEqual(app.state, .notRunning)
        app.activate()
        XCTAssertTrue(app.buttons["actions.confirm"].waitForNonExistence(timeout: 6))
        expectText("1 笔待核对", for: app.staticTexts["agent.pending"])
        expectText("¥12,345,650.40", for: app.staticTexts["agent.cash"])
        tap(app.buttons["agent.actions"])
        expectText("¥12,345,650.40", for: cash)
        tap(reveal(app.buttons["actions.refund"], in: app))
        verifyReceipt(app)
        expectField("确认后净支出", "¥20.00", in: app)
        capture(app, "A22-Received")
        confirm(app)
        expectText("¥12,345,658.90", for: cash)
        expectText("0 笔待核对", for: app.staticTexts["actions.pending"])

        app.terminate()
        app.launch()
        openTab("tab.activity", in: app)
        tap(app.buttons["agent.open"])
        expectText("¥12,345,658.90", for: app.staticTexts["agent.cash"])
        tap(app.buttons["agent.actions"])
        expectText("¥12,345,658.90", for: cash)
        XCTAssertFalse(app.buttons["actions.refund"].exists)
        openHistory(app)
        XCTAssertTrue(app.buttons["actions.undo.refund"].waitForExistence(timeout: 5))
        capture(app, "A23-AfterRelaunch")
        tap(app.buttons["actions.undo.refund"])
        confirm(app)
        expectText("¥12,345,650.40", for: cash)
        expectText("1 笔待核对", for: app.staticTexts["actions.pending"])
        tap(app.buttons["actions.close"])
        expectText("1 笔待核对", for: app.staticTexts["agent.pending"])
        tap(app.navigationBars.buttons.firstMatch)
        expectCash("¥12,345,650.40", in: app)
    }

    func testUndoImportOpensOnlyItsClassificationsThenRestoresTheOriginalBalance() {
        let lines = """
            \(today) 00:00:01,云朵面馆,支出,28.50,工资卡,交易成功,DEMO-ALI-101
            \(today) 00:00:02,云朵咖啡,支出,16.80,工资卡,交易成功,DEMO-ALI-102
            """
        let app = importBills(lines, balance: "5000")
        expectText("¥4,954.70", for: app.staticTexts["actions.cash"])
        tap(app.buttons["actions.categories"])
        tap(app.buttons["actions.selectSuggested"])
        tap(app.buttons["actions.previewCategories"])
        confirm(app)
        expectText("已确认 1 笔分类", for: app.staticTexts["actions.result"])
        tap(app.buttons["actions.close"])
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["history.imports"])
        let batch = app.descendants(matching: .any)["imports.batch.alipay"].firstMatch
        tap(reveal(batch, in: app))
        let undo = app.buttons["imports.undoClassifications"]
        XCTAssertTrue(reveal(undo, in: app).isHittable)
        expectText("撤销后仍会保留 1 笔", for: app.staticTexts["imports.retained"])
        capture(app, "A24-Retention")
        tap(undo)
        XCTAssertTrue(app.navigationBars["本批分类"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["actions.categories"].exists)
        tap(reveal(app.buttons["actions.undo.classify"], in: app))
        XCTAssertTrue(app.buttons["确认撤销 1 笔分类"].waitForExistence(timeout: 6))
        capture(app, "A25-RestoreCategory")
        confirm(app)
        expectText("已撤销 1 笔分类", for: app.staticTexts["actions.result"])
        tap(app.buttons["actions.close"])
        XCTAssertTrue(undo.waitForNonExistence(timeout: 6))
        let reverse = reveal(app.buttons["imports.undo"], in: app)
        XCTAssertTrue(reverse.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        tap(reverse)
        tap(app.buttons["确认撤销"])
        XCTAssertTrue(app.staticTexts["这批导入已撤销。"].waitForExistence(timeout: 5))
        tap(app.navigationBars.buttons.firstMatch)
        expectCash("¥5,000.00", in: app)
    }
}
