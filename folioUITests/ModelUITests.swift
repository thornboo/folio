import XCTest

/// launch() always supplies an isolated ledger. Its injected transport cannot
/// use URLSession, even when the user-facing official preset is selected.
@MainActor
final class ModelUITests: LedgerAppTests {
    private func show(_ element: XCUIElement, _ app: XCUIApplication) -> XCUIElement {
        for _ in 0..<5 {
            if element.waitForExistence(timeout: 1), element.isHittable { break }
            app.swipeUp()
        }
        return element
    }

    private func profile(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'models.profile.'")).firstMatch
    }

    private func add(_ app: XCUIApplication, captureSteps: Bool = false) {
        tap(app.buttons["models.add"])
        tap(app.buttons["models.preset"])
        tap(app.buttons["DeepSeek"])
        let secret = app.secureTextFields["models.key"]
        input("test-only", in: secret)
        XCTAssertFalse(app.staticTexts["test-only"].exists)
        expectText("https://api.deepseek.com/chat/completions", for: app.staticTexts["models.destination"])
        if captureSteps { capture(app, "M02-Editor") }
        tap(app.buttons["models.save"])
        XCTAssertTrue(profile(app).waitForExistence(timeout: 6))
    }

    private func open(_ app: XCUIApplication) {
        tap(show(app.buttons["home.models"], app))
        XCTAssertTrue(app.navigationBars["AI 与隐私"].waitForExistence(timeout: 6))
    }

    func testServicePersistsButProbesAndExamplesNeedTheirOwnConfirmation() {
        let app = launch()
        open(app)
        expectText("仅在本机整理", for: app.staticTexts["models.status"])
        capture(app, "M01-Local")
        add(app, captureSteps: true)
        app.terminate()
        app.launch()
        open(app)
        tap(profile(app))
        let enabled = app.switches["models.enable"].firstMatch
        XCTAssertTrue(enabled.waitForExistence(timeout: 6))
        XCTAssertEqual(enabled.value as? String, "0")
        capture(app, "M03-Profile")
        tap(app.buttons["models.probe"])
        XCTAssertTrue(app.buttons["models.send"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["models.success"].exists)
        capture(app, "M04-Connection")
        tap(app.buttons["models.send"])
        expectText("连接成功", for: app.staticTexts["models.success"])
        tap(app.buttons["models.close"])
        tap(app.buttons["models.example"])
        XCTAssertTrue(app.buttons["models.send"].waitForExistence(timeout: 6))
        capture(app, "M05-Example")
        tap(app.buttons["models.send"])
        expectText("建议优先查看", for: app.staticTexts["models.success"])
        capture(app, "M06-Result")
        tap(app.buttons["models.close"])
        XCTAssertEqual(enabled.value as? String, "0")
        tap(show(app.buttons["models.delete"], app))
        tap(app.buttons["确认删除"].firstMatch)
        XCTAssertTrue(app.buttons["models.add"].waitForExistence(timeout: 6))
        XCTAssertFalse(profile(app).exists)
    }

    func testPresetsAndManualProtocolChangesUpdateDestinationAndClearTheDraftKey() {
        let app = launch()
        open(app)
        tap(app.buttons["models.add"])
        let preset = app.buttons["models.preset"]
        let model = app.textFields["models.name"]
        let destination = app.staticTexts["models.destination"]
        let save = app.buttons["models.save"]
        for (provider, url) in [
            ("OpenAI", "https://api.openai.com/v1/responses"),
            ("Anthropic", "https://api.anthropic.com/v1/messages"),
            ("Google Gemini", "https://generativelanguage.googleapis.com/v1beta/models/trial:generateContent"),
        ] {
            tap(preset)
            tap(app.buttons[provider].firstMatch)
            input("trial", in: model)
            expectText(url, for: destination)
            XCTAssertFalse(save.isEnabled)
        }
        input("test-only", in: app.secureTextFields["models.key"])
        // With a compact keyboard viewport the Form lazily unloads its first section.
        let picker = app.buttons["models.protocol"].firstMatch
        if !picker.exists || !picker.isHittable {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.86))
            start.press(forDuration: 0.1, thenDragTo: end)
        }
        XCTAssertTrue(save.isEnabled)
        tap(picker)
        tap(app.buttons["OpenAI 兼容 · Chat Completions"].firstMatch)
        expectText("https://generativelanguage.googleapis.com/v1beta/chat/completions", for: show(destination, app))
        XCTAssertFalse(save.isEnabled)
    }

    func testBackgroundKeepsCustomDestinationButDropsDraftKeyAndRejectsUnsafeReplies() {
        let app = launch()
        open(app)
        tap(app.buttons["models.add"])
        let address = app.textFields["models.address"]
        let model = app.textFields["models.name"]
        let secret = app.secureTextFields["models.key"]
        let save = app.buttons["models.save"]
        input("https://gateway.invalid/team", in: address)
        input("invalid-reply", in: model)
        input("test-only", in: secret)
        XCTAssertTrue(save.isEnabled)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(save.waitForExistence(timeout: 6))
        XCTAssertEqual(address.value as? String, "https://gateway.invalid/team")
        XCTAssertEqual(model.value as? String, "invalid-reply")
        XCTAssertFalse(save.isEnabled)
        input("test-only", in: secret)
        tap(save)
        tap(profile(app))
        tap(app.buttons["models.probe"])
        tap(app.buttons["models.send"])
        let message = app.staticTexts["models.request.error"]
        XCTAssertTrue(message.waitForExistence(timeout: 6))
        XCTAssertTrue(message.label.contains("JSON"))
        XCTAssertFalse(app.staticTexts["Untrusted response. Should not be displayed."].exists)
        XCTAssertFalse(app.buttons["models.send"].exists)
        capture(app, "M12-Rejected")
        tap(app.buttons["models.refresh"])
        XCTAssertTrue(app.buttons["models.send"].waitForExistence(timeout: 6))
        tap(app.buttons["models.close"])
        tap(app.buttons["models.edit"])
        XCTAssertTrue(save.waitForExistence(timeout: 6))
        XCTAssertTrue(save.isEnabled)
        input("/other", in: address)
        XCTAssertFalse(save.isEnabled)
    }

    private func flip(_ id: String, _ app: XCUIApplication) {
        let item = app.switches[id].firstMatch
        // A partly clipped switch can be hittable even when its center sits
        // beyond the screen edge or behind the fixed send button.
        let bottom = app.frame.maxY - (app.buttons["models.send"].exists ? 122 : 8)
        for _ in 0..<4 {
            if item.waitForExistence(timeout: 1), item.isHittable, item.frame.maxY <= bottom { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.65))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.39))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(item.isHittable)
        XCTAssertLessThanOrEqual(item.frame.midY, bottom)
        let previous = item.value as? String
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let condition = NSPredicate(format: "value == %@", previous == "1" ? "0" : "1")
        let change = XCTNSPredicateExpectation(predicate: condition, object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 5), .completed)
    }

    func testReviewStartsLocallyAndRevocationKeepsTheSavedProfile() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        openTab("tab.activity", in: app)
        tap(app.buttons["agent.open"])
        XCTAssertTrue(app.buttons["agent.actions"].waitForExistence(timeout: 8))
        tap(app.buttons["agent.ai"])
        XCTAssertTrue(app.buttons["models.configure"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["models.send"].exists)
        tap(app.buttons["models.configure"])
        add(app)
        tap(profile(app))
        flip("models.enable", app)
        tap(app.navigationBars.buttons.firstMatch)
        expectText("每次发送前确认", for: app.staticTexts["models.status"])
        tap(app.buttons["models.disable"])
        expectText("仅在本机整理", for: app.staticTexts["models.status"])
        tap(profile(app))
        let permission = app.switches["models.enable"].firstMatch
        XCTAssertTrue(permission.waitForExistence(timeout: 6))
        XCTAssertEqual(permission.value as? String, "0")
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        XCTAssertTrue(app.buttons["models.configure"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["models.send"].exists)
    }

    func testPreviewCanNarrowSharingAndIsDiscardedOnBackgrounding() {
        let lines = """
            交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号
            \(today) 00:00:01,虚构面馆,支出,28.50,工资卡,交易成功,PRIVATE-101
            \(today) 00:00:02,虚构面馆,收入,8.50,工资卡,退款成功,PRIVATE-102
            \(today) 00:00:03,虚构面馆,支出,12.80,工资卡,交易成功,PRIVATE-103
            """
        let app = launch(statement: lines)
        addAccount(app, name: "工资卡", balance: "5000")
        openTab("tab.wallet", in: app)
        tap(app.buttons["wallet.settings"])
        tap(show(app.buttons["settings.models"], app))
        add(app)
        tap(profile(app))
        flip("models.enable", app)
        flip("models.field.window", app)
        flip("models.field.groups", app)
        flip("models.field.band", app)
        capture(app, "M07-Privacy")
        tap(app.navigationBars.buttons.firstMatch)
        expectText("每次发送前确认", for: app.staticTexts["models.status"])
        capture(app, "M08-Enabled")
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        openImports(in: app)
        tap(show(app.buttons["imports.choose"], app))
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["agent.open"])
        XCTAssertTrue(app.buttons["agent.actions"].waitForExistence(timeout: 8))
        tap(app.buttons["agent.ai"])
        XCTAssertTrue(app.buttons["models.send"].waitForExistence(timeout: 6))
        capture(app, "M09-Review")
        flip("models.field.groups", app)
        flip("models.field.band", app)
        tap(show(app.buttons["查看发送原文"], app))
        let payload = show(app.staticTexts["models.payload"], app)
        XCTAssertTrue(payload.waitForExistence(timeout: 3))
        XCTAssertTrue(payload.label.contains("last_30_days"))
        for value in ["PRIVATE", "虚构面馆", "工资卡", "28.50", "repeated", "band", "test-only"] {
            XCTAssertFalse(payload.label.contains(value))
        }
        capture(app, "M10-Payload")
        XCUIDevice.shared.press(.home)
        XCTAssertNotEqual(app.state, .notRunning)
        app.activate()
        XCTAssertTrue(app.buttons["models.send"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.buttons["models.refresh"].waitForExistence(timeout: 6))
        tap(app.buttons["models.refresh"])
        XCTAssertTrue(app.buttons["models.send"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.switches["models.field.groups"].firstMatch.value as? String, "0")
        XCTAssertEqual(app.switches["models.field.band"].firstMatch.value as? String, "0")
        tap(app.buttons["models.send"])
        expectText("建议优先查看", for: app.staticTexts["models.success"])
        expectText("虚构面馆 · ¥8.50", for: app.staticTexts["models.local.refund"])
        expectText("本机合计 ¥41.30", for: app.staticTexts["models.local.small"])
        XCTAssertFalse(app.staticTexts["models.local.repeated"].exists)
        capture(app, "M11-Checked")
        tap(app.buttons["models.close"])
        expectText("¥4,958.70", for: app.staticTexts["agent.cash"])
    }
}
