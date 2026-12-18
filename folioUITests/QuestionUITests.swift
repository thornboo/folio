import XCTest

extension LedgerAppTests {
    func questionInput(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "questions.input").firstMatch
    }

    func typeQuestion(_ text: String, in app: XCUIApplication) {
        let field = questionInput(app)
        input(text, in: field)
        XCTAssertTrue(app.buttons["questions.send"].isEnabled)
    }

    func ask(_ text: String, in app: XCUIApplication) {
        typeQuestion(text, in: app)
        tap(app.buttons["questions.send"])
        expectText(text, for: app.staticTexts["questions.text"])
    }
}

@MainActor
final class QuestionUITests: LedgerAppTests {
    private func purchase(_ amount: String, memo: String, channel: String, in app: XCUIApplication) {
        tap(app.buttons["home.newEntry"])
        tapKeypad(amount, in: app)
        tap(app.buttons["entry.category.餐饮"])
        input(memo, in: app.textFields["entry.memo"])
        let done = app.toolbars.buttons["完成"].firstMatch
        if done.exists && done.isHittable { tap(done) }
        tap(app.buttons["entry.channel"])
        tap(app.buttons[channel])
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.buttons["editor.save"].waitForNonExistence(timeout: 6))
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            if element.waitForExistence(timeout: 1) && element.isHittable && element.frame.maxY < app.frame.height - 124
            {
                break
            }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

    func testHomeReadsCurrentEntriesAndCarriesOnlyTheRequestedFilters() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "3200")
        purchase("16.80", memo: "瑞幸咖啡", channel: "支付宝", in: app)
        purchase("79.20", memo: "晚餐", channel: "微信支付", in: app)
        expectText("¥96.00", for: app.staticTexts["home.spent"])
        capture(app, "D01-Overview")
        tap(app.buttons["home.questions"])
        XCTAssertTrue(app.buttons["questions.try.spending"].waitForExistence(timeout: 6))
        capture(app, "D02-Prompts")
        tap(app.buttons["questions.try.spending"])
        let amount = app.staticTexts["questions.amount"]
        expectText("¥96.00", for: amount)
        XCTAssertTrue(app.staticTexts["questions.insight"].label.contains("¥48.00"))
        XCTAssertTrue(app.staticTexts["questions.scope"].label.contains("2 笔"))
        capture(app, "D03-Spending")
        let evidence = app.buttons["questions.evidence.0"]
        reveal(evidence, in: app)
        tap(evidence)
        XCTAssertTrue(app.navigationBars["核对明细"].waitForExistence(timeout: 5))
        expectField("瑞幸咖啡", "¥16.80", in: app)
        expectField("晚餐", "¥79.20", in: app)
        XCTAssertFalse(app.buttons["detail.undo"].exists)
        capture(app, "D04-Evidence")
        tap(app.buttons["questions.evidence.close"])
        tap(app.buttons["questions.follow.按渠道看"])
        expectText("按渠道看", for: app.staticTexts["questions.text"])
        expectText("¥96.00", for: amount)
        let first = app.staticTexts["questions.row.0"].label
        let second = app.staticTexts["questions.row.1"].label
        XCTAssertTrue(first.contains("微信支付") && first.contains("¥79.20"))
        XCTAssertTrue(second.contains("支付宝") && second.contains("¥16.80"))
        capture(app, "D21-Channels")
        tap(app.buttons["questions.follow.只看支付宝"])
        expectText("¥16.80", for: amount)
        XCTAssertTrue(app.staticTexts["questions.scope"].label.contains("支付宝"))
        capture(app, "D05-Channel")
        tap(app.buttons["questions.follow.和上期比呢？"])
        expectText("和上期比呢？", for: app.staticTexts["questions.text"])
        XCTAssertTrue(app.staticTexts["questions.row.1"].label.contains("+¥16.80"))
        capture(app, "D06-Compare")
        tap(app.buttons["questions.follow.那上个月呢？"])
        expectText("¥0.00", for: amount)
        XCTAssertTrue(app.staticTexts["questions.scope"].label.contains("没有符合条件"))
        XCTAssertFalse(evidence.exists)
        capture(app, "D07-Previous")
        tap(app.buttons["questions.reset"])
        XCTAssertTrue(app.buttons["questions.try.available"].waitForExistence(timeout: 6))
        XCTAssertFalse(amount.exists)
        tap(app.navigationBars.buttons.firstMatch)
        expectText("¥96.00", for: app.staticTexts["home.spent"])
        expectCash("¥3,104.00", in: app)
    }

    func testTypedQuestionsRespectAmountsAndDeclineLedgerChanges() {
        let app = launch()
        addAccount(app, name: "生活卡", balance: "500")
        purchase("18.50", memo: "云朵咖啡", channel: "支付宝", in: app)
        tap(app.buttons["home.questions"])
        tap(app.buttons["questions.try.small"])
        let amount = app.staticTexts["questions.amount"]
        expectText("¥18.50", for: amount)
        capture(app, "D08-Small")
        ask("今天我用支付宝买咖啡花了多少", in: app)
        XCTAssertTrue(app.staticTexts["questions.scope"].label.contains("咖啡"))
        expectText("¥18.50", for: amount)
        capture(app, "D09-Keyword")
        ask("帮我删除这笔消费", in: app)
        XCTAssertTrue(app.staticTexts["questions.clarify"].label.contains("只能查账"))
        XCTAssertFalse(amount.exists)
        capture(app, "D10-ReadOnly")
        ask("本月超过20元的消费", in: app)
        expectText("¥0.00", for: amount)
        XCTAssertFalse(app.buttons["questions.preview"].exists)
        tap(app.navigationBars.buttons.firstMatch)
        expectText("¥18.50", for: app.staticTexts["home.spent"])
        expectCash("¥481.50", in: app)
    }

    func testUpcomingBillsAndDailyAmountLeadToTheSameForecast() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        openTab("tab.plan", in: app)
        financeBill(app, name: "房租", amount: "2000", payer: "工资卡")
        openTab("tab.home", in: app)
        expectText("¥3,000.00", for: app.staticTexts["home.discretionary"])
        tap(app.buttons["home.questions"])
        tap(app.buttons["questions.try.available"])
        let amount = app.staticTexts["questions.amount"]
        expectText("¥100.00", for: amount)
        expectText("日均可用", for: app.staticTexts["questions.title"])
        capture(app, "D11-Daily")
        let link = app.buttons["questions.open"]
        reveal(link, in: app)
        tap(link)
        XCTAssertTrue(app.navigationBars["财务分析"].waitForExistence(timeout: 6))
        capture(app, "D12-Forecast")
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["questions.try.due"])
        expectText("¥2,000.00", for: amount)
        XCTAssertTrue(app.staticTexts["questions.scope"].label.contains(today))
        capture(app, "D13-Due")
        ask("现在工资卡账户余额多少", in: app)
        expectText("¥5,000.00", for: amount)
        capture(app, "D14-Cash")
    }

    func testMaskAndBackgroundDropBothHistoryAndUnsentText() {
        let app = launch()
        addAccount(app, name: "本机卡", balance: "600")
        tap(app.buttons["home.questions"])
        ask("我手头有多少钱", in: app)
        expectText("¥600.00", for: app.staticTexts["questions.amount"])
        tap(app.buttons["credit.mask"])
        XCTAssertTrue(app.buttons["privacy.reveal"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["questions.text"].exists || questionInput(app).exists)
        capture(app, "D15-Masked")
        tap(app.buttons["privacy.reveal"])
        XCTAssertTrue(app.buttons["questions.try.spending"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["questions.amount"].exists)
        tap(app.buttons["questions.try.available"])
        expectText("¥20.00", for: app.staticTexts["questions.amount"])
        typeQuestion("这段草稿不应保留", in: app)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["questions.try.spending"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["questions.send"].isEnabled || app.staticTexts["questions.text"].exists)
        capture(app, "D16-Cleared")
    }
}
