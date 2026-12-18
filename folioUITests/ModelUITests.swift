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

    private func liveRoute(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'models.open.'")).firstMatch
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
        XCTAssertFalse(liveRoute(app).exists)
        tap(app.buttons["models.close"])
        tap(app.buttons["models.example"])
        XCTAssertTrue(app.buttons["models.send"].waitForExistence(timeout: 6))
        capture(app, "M05-Example")
        tap(app.buttons["models.send"])
        expectText("建议优先查看", for: app.staticTexts["models.success"])
        XCTAssertFalse(liveRoute(app).exists)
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
        XCTAssertFalse(liveRoute(app).exists)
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

    func testQuestionKeywordsRequireANewPreviewAndNeverLeakTheLocalQuestion() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "1200")
        tap(app.buttons["home.newEntry"])
        tapKeypad("23.50", in: app)
        tap(app.buttons["entry.category.餐饮"])
        tap(app.buttons["editor.save"])
        expectText("¥23.50", for: app.staticTexts["home.spent"])
        tap(app.buttons["home.questions"])
        tap(show(app.buttons["questions.settings"], app))
        add(app)
        tap(profile(app))
        flip("models.enable", app)
        let grant = show(app.switches["models.question.enable"].firstMatch, app)
        XCTAssertEqual(grant.value as? String, "0")
        flip("models.question.enable", app)
        XCTAssertEqual(app.switches["models.finance.enable"].firstMatch.value as? String, "0")
        capture(app, "D17-Permission")
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)

        let question = "今天工资卡超过10元的消费"
        typeQuestion(question, in: app)
        let assist = app.buttons["questions.preview"]
        XCTAssertTrue(assist.waitForExistence(timeout: 6))
        capture(app, "D18-Composer")
        tap(assist)
        expectText("支出", for: app.staticTexts["questions.preview.words"])
        tap(app.buttons["questions.preview.close"])
        XCTAssertTrue(assist.waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["questions.amount"].exists)
        tap(assist)
        let send = app.buttons["questions.preview.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["本月已占用 0 / 30 次 · 本次可能计费"].exists)
        capture(app, "D19-Preview")
        tap(show(app.buttons["查看发送原文"], app))
        let payload = show(app.staticTexts["questions.preview.payload"], app).label
        XCTAssertTrue(payload.contains("expenses") && payload.contains("words"))
        for item in ["工资卡", "今天", "10元", "23.50", "餐饮", "¥", "test-only", today] {
            XCTAssertFalse(payload.contains(item))
        }
        tap(send)
        expectText("¥23.50", for: app.staticTexts["questions.amount"])
        XCTAssertTrue(app.staticTexts["questions.assisted"].exists)
        expectText(question, for: app.staticTexts["questions.text"])
        capture(app, "D20-Assisted")
        tap(app.buttons["questions.reset"])
        tap(show(app.buttons["questions.settings"], app))
        let attempts = show(app.staticTexts["models.attempts"], app)
        XCTAssertTrue(attempts.label.contains("1 / 30") || (attempts.value as? String)?.contains("1 / 30") == true)
    }

    func testFinancialRankingRequiresItsOwnGrantAndNeverSendsBalances() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "1200")
        openTab("tab.plan", in: app)
        financeBill(app, name: "本月房租", amount: "1500", payer: "工资卡")
        openTab("tab.home", in: app)
        tap(show(app.buttons["home.analysis"], app))
        tap(app.segmentedControls["finance.page"].buttons["小额消费"])
        expectText("¥0.00", for: app.staticTexts["finance.small.total"])
        tap(app.buttons["finance.rank"])
        tap(app.buttons["models.configure"])
        add(app)
        tap(profile(app))
        flip("models.enable", app)
        let grant = show(app.switches["models.finance.enable"].firstMatch, app)
        XCTAssertEqual(grant.value as? String, "0")
        if grant.frame.maxY > app.frame.maxY - 130 { app.swipeUp() }
        capture(app, "Q14-Grant")
        flip("models.finance.enable", app)
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        let send = app.buttons["models.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 6))
        XCTAssertTrue(send.isEnabled)
        XCTAssertFalse(app.staticTexts["models.success"].exists)
        capture(app, "Q15-Preview")
        flip("models.signal.payerGap", app)
        XCTAssertFalse(send.isEnabled)
        flip("models.signal.cashGap", app)
        XCTAssertTrue(app.staticTexts["models.noSelection"].waitForExistence(timeout: 5))
        XCTAssertFalse(send.exists || app.buttons["查看发送原文"].exists)
        XCTAssertEqual(app.switches["models.signal.payerGap"].firstMatch.value as? String, "0")
        capture(app, "Q21-NoSelection")
        flip("models.signal.cashGap", app)
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled)
        flip("models.signal.payerGap", app)
        tap(show(app.buttons["查看发送原文"], app))
        let payload = show(app.staticTexts["models.payload"], app).label
        XCTAssertTrue(payload.contains("cashGap") && payload.contains("payerGap"))
        for item in ["count", "工资卡", "本月房租", "¥", "test-only", today] {
            XCTAssertFalse(payload.contains(item))
        }
        tap(send)
        expectText("建议优先查看", for: app.staticTexts["models.success"])
        XCTAssertTrue(app.staticTexts["models.local.cashGap"].label.contains("¥300.00"))
        XCTAssertTrue(app.staticTexts["models.local.payerGap"].label.contains("工资卡"))
        XCTAssertFalse(liveRoute(app).exists)
        capture(app, "Q16-Ranked")
        tap(app.buttons["models.analysis.cashGap"])
        expectText("¥300.00", for: app.staticTexts["forecast.cash"])
        XCTAssertFalse(app.staticTexts["models.success"].exists)
        tap(app.navigationBars.buttons.firstMatch)
        expectCash("¥1,200.00", in: app)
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

    private func preview(_ lines: String, fields: [String] = [], captureSteps: Bool = false) -> XCUIApplication {
        let header = "交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号"
        let app = launch(statement: header + "\n" + lines)
        addAccount(app, name: "工资卡", balance: "5000")
        openTab("tab.wallet", in: app)
        tap(app.buttons["wallet.settings"])
        tap(show(app.buttons["settings.models"], app))
        add(app)
        tap(profile(app))
        flip("models.enable", app)
        for field in fields { flip("models.field.\(field)", app) }
        if captureSteps { capture(app, "M07-Privacy") }
        tap(app.navigationBars.buttons.firstMatch)
        expectText("每次发送前确认", for: app.staticTexts["models.status"])
        if captureSteps { capture(app, "M08-Enabled") }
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
        return app
    }

    func testPreviewCanNarrowSharingAndIsDiscardedOnBackgrounding() {
        let lines = """
            \(today) 00:00:01,虚构面馆,支出,28.50,工资卡,交易成功,PRIVATE-101
            \(today) 00:00:02,虚构面馆,收入,8.50,工资卡,退款成功,PRIVATE-102
            \(today) 00:00:03,虚构面馆,支出,12.80,工资卡,交易成功,PRIVATE-103
            """
        let app = preview(lines, fields: ["window", "groups", "band"], captureSteps: true)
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

    func testRankedRefundStillRequiresReceiptVerificationAndOffersScopedUndo() {
        let lines = """
            \(today) 00:00:01,云朵面馆,支出,28.50,工资卡,交易成功,LOCAL-101
            \(today) 00:00:02,云朵面馆,收入,8.50,工资卡,退款成功,LOCAL-102
            """
        let app = preview(lines)
        tap(app.buttons["models.send"])
        let openRefund = app.buttons["models.open.refund"]
        expectText("云朵面馆 · ¥8.50", for: app.staticTexts["models.local.refund"])
        capture(app, "F01-RankedRefund")
        tap(show(openRefund, app))
        expectField("确认后净支出", "¥20.00", in: app)
        let confirm = app.buttons["actions.confirm"]
        XCTAssertFalse(confirm.isEnabled)
        tap(app.buttons["actions.cancel"])
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertTrue(openRefund.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["models.send"].exists)

        tap(openRefund)
        let received = show(app.switches["actions.received"].firstMatch, app)
        XCTAssertFalse(confirm.isEnabled)
        if received.frame.maxY > confirm.frame.minY - 10 { app.swipeUp() }
        XCTAssertLessThanOrEqual(received.frame.maxY, confirm.frame.minY)
        received.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 4))
        capture(app, "F02-RefundEvidence")
        tap(confirm)
        expectText("已记录退款 ¥8.50", for: app.staticTexts["actions.result"])
        let undo = show(app.buttons["actions.undo.refund"], app)
        XCTAssertTrue(undo.isHittable)
        capture(app, "F03-RefundReceipt")
        tap(undo)
        expectField("冲销后净支出", "¥28.50", in: app)
        tap(confirm)
        expectText("已冲销退款，来源回到待核对", for: app.staticTexts["actions.result"])
        XCTAssertFalse(undo.exists)
        tap(app.buttons["actions.close"])
        expectText("1 笔待核对", for: app.staticTexts["agent.pending"])
        expectText("¥4,971.50", for: app.staticTexts["agent.cash"])
        XCTAssertFalse(app.buttons["models.send"].exists)
    }

    func testGroupedRefundRequiresChoosingTheMerchantAndManualReviewCanBeCancelled() {
        let lines = """
            \(today) 00:00:01,云朵面馆,支出,28.50,工资卡,交易成功,LOCAL-301
            \(today) 00:00:02,云朵面馆,收入,8.50,工资卡,退款成功,LOCAL-302
            \(today) 00:00:03,青禾小店,支出,18.00,工资卡,交易成功,LOCAL-303
            \(today) 00:00:04,青禾小店,收入,3.00,工资卡,退款成功,LOCAL-304
            \(today) 00:00:05,转账,支出,30.00,工资卡,交易成功,LOCAL-305
            """
        let app = preview(lines)
        tap(app.buttons["models.send"])
        tap(show(app.buttons["models.open.refund"], app))
        let items = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'focus.item.'"))
        XCTAssertTrue(items.element(boundBy: 1).waitForExistence(timeout: 6))
        XCTAssertEqual(items.count, 2)
        XCTAssertFalse(app.buttons["actions.confirm"].exists)
        capture(app, "F07-RefundChoices")
        let chosen = items.matching(NSPredicate(format: "label CONTAINS %@", "青禾小店")).firstMatch
        tap(chosen)
        expectField("确认后净支出", "¥15.00", in: app)
        XCTAssertFalse(app.buttons["actions.confirm"].isEnabled)
        tap(app.buttons["actions.cancel"])
        XCTAssertTrue(chosen.waitForExistence(timeout: 5))
        tap(app.buttons["actions.close"])
        XCTAssertTrue(app.buttons["actions.close"].waitForNonExistence(timeout: 5))

        let review = app.buttons["models.open.review"]
        tap(show(review, app))
        let form = app.navigationBars["核对流水"]
        XCTAssertTrue(form.waitForExistence(timeout: 5))
        let amount = NSPredicate(format: "label CONTAINS %@", "¥30.00")
        XCTAssertTrue(app.staticTexts.matching(amount).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["actions.confirm"].exists)
        capture(app, "F08-ManualReview")
        tap(form.buttons["取消"])
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        tap(app.buttons["models.close"])
        expectText("3 笔待核对", for: app.staticTexts["agent.pending"])
        expectText("¥4,953.50", for: app.staticTexts["agent.cash"])
    }

    func testEqualMerchantCountsKeepEachRankedGroupAndClassificationSeparate() {
        // The larger coffee purchase creates the 餐饮 category outside both small-spending groups.
        let lines = """
            \(today) 00:00:01,青禾面馆,支出,16.00,工资卡,交易成功,LOCAL-201
            \(today) 00:00:02,星月面馆,支出,7.00,工资卡,交易成功,LOCAL-202
            \(today) 00:00:03,青禾面馆,支出,12.00,工资卡,交易成功,LOCAL-203
            \(today) 00:00:04,星月面馆,支出,10.00,工资卡,交易成功,LOCAL-204
            \(today) 00:00:05,海岸咖啡,支出,51.00,工资卡,交易成功,LOCAL-205
            """
        let app = preview(lines, fields: ["groups"])
        tap(app.buttons["models.send"])
        expectText("本机合计 ¥45.00", for: app.staticTexts["models.local.small"])
        let details = app.staticTexts.matching(identifier: "models.local.repeated")
        var merchants = ["青禾面馆": "¥28.00", "星月面馆": "¥17.00"]
        for index in 0..<2 {
            let button = show(app.buttons["models.open.repeated.\(index)"], app)
            let label = details.element(boundBy: index).label
            guard let (name, total) = merchants.first(where: { label == "\($0.key) · \($0.value)" }) else {
                XCTFail("Unexpected or duplicate merchant group: \(label)")
                return
            }
            merchants.removeValue(forKey: name)
            if index == 0 { capture(app, "F04-EqualCounts") }
            tap(button)
            expectText(name, for: app.staticTexts["focus.merchant"])
            expectText(total, for: app.staticTexts["focus.total"])
            if index == 0 {
                tap(app.buttons["actions.close"])
                XCTAssertTrue(app.buttons["actions.close"].waitForNonExistence(timeout: 5))
                continue
            }
            capture(app, "F05-SelectedMerchant")
            tap(show(app.buttons["focus.classify"], app))
            tap(app.buttons["actions.selectSuggested"])
            let selected = app.buttons["actions.previewCategories"]
            XCTAssertTrue(selected.wait(for: \.label, toEqual: "预览 2 笔改动", timeout: 5))
            XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", name)).count, 2)
            XCTAssertFalse(app.staticTexts[name == "青禾面馆" ? "星月面馆" : "青禾面馆"].exists)
            capture(app, "F06-ScopedSelection")
            tap(selected)
            XCTAssertTrue(app.buttons["确认 2 笔分类"].waitForExistence(timeout: 6))
            tap(app.buttons["actions.cancel"])
            XCTAssertTrue(selected.waitForExistence(timeout: 5))
        }
    }
}
