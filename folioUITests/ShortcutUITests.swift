import XCTest

@MainActor
final class ShortcutUITests: LedgerAppTests {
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
