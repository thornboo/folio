import XCTest

@MainActor
final class ShortcutUITests: LedgerAppTests {
    private func enableNoticeSources(_ app: XCUIApplication) {
        addAccount(app, name: "招行 1234", balance: "5000")
        openTab("tab.wallet", in: app)
        tap(app.buttons["wallet.settings"])
        let link = app.buttons["settings.shortcuts"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        if !link.isHittable { app.swipeUp() }
        tap(link)
        tap(app.buttons["shortcuts.notices"].firstMatch)
        for name in ["支付宝", "招商银行"] {
            let source = app.switches["notices.allow.\(name)"].firstMatch
            XCTAssertTrue(source.waitForExistence(timeout: 5))
            XCTAssertEqual(source.value as? String, "0")
            source.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
            tap(app.alerts.buttons["允许接收"])
            XCTAssertEqual(source.value as? String, "1")
        }
        XCTAssertEqual(app.switches["notices.allow.微信支付"].firstMatch.value as? String, "0")
    }

    func testPaymentNoticesStayInInboxUntilReviewed() {
        let app = launch()
        enableNoticeSources(app)
        capture(app, "8G2B-Sources")
        app.terminate()
        app.launchEnvironment["FOLIO_TEST_PAYMENT_NOTICES"] = "paired"
        app.launch()
        openImports(in: app)
        tap(app.buttons["imports.notices"])
        let details = app.staticTexts.matching(identifier: "notices.detail")
        XCTAssertTrue(details.firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(details.count, 1)
        let detail = details.firstMatch.label
        for field in ["云朵咖啡", "¥16.80", "支付宝", "招商银行", "招行 1234"] {
            XCTAssertTrue(detail.contains(field), detail)
        }
        capture(app, "8G2B-Inbox")
        tap(app.buttons["notices.remove"])
        XCTAssertTrue(app.alerts["移除这 2 条通知？"].waitForExistence(timeout: 4))
        tap(app.alerts.buttons["移除"])
        XCTAssertTrue(app.staticTexts["暂无支付通知"].waitForExistence(timeout: 5))
        tap(app.buttons["notices.done"])
        tap(app.navigationBars.buttons.firstMatch)
        expectCash("¥5,000.00", in: app)
    }

    func testNotificationRulePostsAndUndoesOneCharge() {
        let app = launch()
        enableNoticeSources(app)
        tap(app.buttons["notices.rules"].firstMatch)
        tap(app.buttons["posting.add"])
        let review = app.buttons["posting.review"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        if !review.isHittable { app.swipeUp() }
        capture(app, "8G2C-Rule")
        tap(review)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS '仅支付通知'")).firstMatch.exists)
        tap(
            alert.buttons.matching(NSPredicate(format: "identifier == 'posting.confirm' OR label == '确认启用'")).firstMatch
        )
        expectText("1 条规则已启用", for: app.staticTexts["posting.summary"].firstMatch)

        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        app.terminate()
        let first = format.string(from: .now)
        app.launchEnvironment["FOLIO_TEST_PAYMENT_NOTICES"] = "paired"
        app.launchEnvironment["FOLIO_TEST_NOTICE_DATE"] = first
        app.launch()
        openImports(in: app)
        tap(app.buttons["imports.notices"])
        XCTAssertTrue(app.staticTexts["首次遇到该商户，请核对"].waitForExistence(timeout: 5))
        capture(app, "8G2C-Review")
        tap(app.buttons["notices.confirm"])
        tap(app.alerts.buttons["确认入账"])
        XCTAssertTrue(app.buttons["notices.undo"].waitForExistence(timeout: 5))

        app.terminate()
        let bill = """
            交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号
            \(first),云朵咖啡,支出,16.80,招行 1234,交易成功,PAY-9001
            """
        app.launchEnvironment["FOLIO_TEST_STATEMENT"] = Data(bill.utf8).base64EncodedString()
        app.launchEnvironment["FOLIO_TEST_PAYMENT_NOTICES"] = "next"
        app.launchEnvironment["FOLIO_TEST_NOTICE_DATE"] = format.string(from: .now)
        app.launch()
        expectCash("¥4,970.70", in: app)
        openImports(in: app)
        let choose = app.buttons["imports.choose"].firstMatch
        for _ in 0..<3 where !choose.isHittable { app.swipeUp() }
        tap(choose)
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 6))
        let report = app.buttons["posting.todayReport"].firstMatch
        if !report.isHittable { app.swipeDown() }
        tap(report)
        expectText("¥29.30", for: app.staticTexts["daily.net"])
        let automatic = app.descendants(matching: .any)["daily.automatic"].firstMatch
        XCTAssertTrue(automatic.waitForExistence(timeout: 5))
        XCTAssertTrue(automatic.label.contains("¥12.50"), automatic.label)
        for id in ["daily.manual", "daily.linked", "daily.settled"] {
            let item = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            XCTAssertTrue(item.label.contains("1 笔"), item.label)
        }
        capture(app, "8H-Daily")
        tap(app.buttons["daily.done"])
        let notices = app.buttons["imports.notices"].firstMatch
        if !notices.isHittable { app.swipeDown() }
        tap(notices)
        XCTAssertTrue(app.staticTexts["支付宝账单已关联，未重复扣款"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "notices.undo").count, 1)
        capture(app, "8G2C-Posted")
        tap(app.buttons["notices.undo"])
        tap(app.alerts.buttons["确认撤销"])
        XCTAssertTrue(app.staticTexts["通知入账已撤销"].waitForExistence(timeout: 5))
        capture(app, "8G2C-Undone")
        tap(app.buttons["notices.done"])
        tap(app.navigationBars.buttons.firstMatch)
        expectCash("¥4,983.20", in: app)
        tap(app.buttons["home.dailyReport"])
        expectText("¥16.80", for: app.staticTexts["daily.net"])
        XCTAssertTrue(automatic.waitForExistence(timeout: 5))
        XCTAssertTrue(automatic.label.contains("0 笔"), automatic.label)
        tap(app.buttons["daily.history"])
        let history = app.staticTexts["导入记录"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertTrue(history.wait(for: \.isHittable, toEqual: true, timeout: 4))
        tap(app.descendants(matching: .any)["imports.batch.alipay"].firstMatch)
        XCTAssertTrue(app.buttons["imports.undo"].firstMatch.waitForExistence(timeout: 5))
    }

    func testSpokenExpenseWaitsForTheActualFundingAccount() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        addAccount(app, name: "储蓄卡", balance: "0", first: false)
        app.terminate()
        app.launchEnvironment["FOLIO_TEST_SPOKEN_EXPENSE"] = "支付宝买咖啡 19.9 元"
        app.launch()
        expectText("19.9", for: app.staticTexts["entry.amount"])
        XCTAssertEqual(app.textFields["entry.memo"].value as? String, "咖啡")
        XCTAssertTrue(app.buttons["entry.channel"].label.contains("支付宝"))
        let save = app.buttons["editor.save"]
        XCTAssertFalse(save.isEnabled)
        capture(app, "8E-Spoken")
        tap(app.buttons["entry.account.工资卡"])
        tap(save)
        expectText("¥19.90", for: app.staticTexts["home.spent"])
    }

    func testShortcutPermissionsAreIndependentAndRevocable() {
        let app = launch()
        addAccount(app, name: "测试卡", balance: "5000")
        openTab("tab.wallet", in: app)
        tap(app.buttons["wallet.settings"])
        let link = app.buttons["settings.shortcuts"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        if !link.isHittable { app.swipeUp() }
        capture(app, "8E-Settings")
        tap(link)
        let speech = app.switches["shortcuts.speak"].firstMatch
        let posting = app.switches["shortcuts.posting"].firstMatch
        XCTAssertTrue(speech.waitForExistence(timeout: 5))
        XCTAssertEqual(speech.value as? String, "0")
        XCTAssertEqual(posting.value as? String, "0")
        capture(app, "8E-Shortcuts")
        func toggle(_ control: XCUIElement) {
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        }
        toggle(speech)
        XCTAssertEqual(speech.value as? String, "1")
        XCTAssertEqual(posting.value as? String, "0")
        toggle(posting)
        tap(app.alerts.buttons["确认允许"])
        XCTAssertEqual(posting.value as? String, "1")
        toggle(posting)
        XCTAssertEqual(posting.value as? String, "0")
        XCTAssertEqual(speech.value as? String, "1")
        toggle(speech)
        XCTAssertEqual(speech.value as? String, "0")
    }
}
