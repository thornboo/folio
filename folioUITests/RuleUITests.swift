import XCTest

/// The app uses its real local writer and an isolated ledger. No service is configured.
@MainActor
final class RuleUITests: LedgerAppTests {
    private let header = "交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号"

    private func show(_ element: XCUIElement, _ app: XCUIApplication) -> XCUIElement {
        for _ in 0..<6 {
            if element.waitForExistence(timeout: 1), element.isHittable { break }
            app.swipeUp()
        }
        return element
    }

    private func prepare() -> XCUIApplication {
        let initial = """
            \(header)
            \(today) 00:00:01,云朵小铺,支出,12.50,工资卡,交易成功,LOCAL-001
            \(today) 00:00:02,云朵咖啡,支出,8.00,工资卡,交易成功,LOCAL-002
            """
        let app = launch(statement: initial)
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        tap(show(app.buttons["imports.choose"], app))
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["agent.open"])
        tap(show(app.buttons["agent.rules"], app))
        expectText("还没有启用的规则", for: app.staticTexts["rules.summary"])
        return app
    }

    private func launchNewStatement(_ app: XCUIApplication) {
        app.terminate()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let timestamp = formatter.string(from: .now)
        let next = """
            \(header)
            \(timestamp),云朵小铺,支出,16.80,工资卡,交易成功,LOCAL-003
            \(timestamp),云朵小铺,支出,30.01,工资卡,交易成功,LOCAL-004
            """
        app.launchEnvironment["FOLIO_TEST_STATEMENT"] = Data(next.utf8).base64EncodedString()
        app.launch()
        openImports(in: app)
        tap(show(app.buttons["imports.choose"], app))
        XCTAssertTrue(app.navigationBars["导入预览"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["preview.ruleCount"].firstMatch.waitForExistence(timeout: 6))
    }

    private func learnThreeChoices() -> XCUIApplication {
        let rows = """
            \(header)
            \(today) 00:00:01,云朵小铺,支出,12.50,工资卡,交易成功,HABIT-001
            \(today) 00:00:02,云朵小铺,支出,8.00,工资卡,交易成功,HABIT-002
            \(today) 00:00:03,云朵小铺,支出,16.80,工资卡,交易成功,HABIT-003
            \(today) 00:00:04,云朵咖啡,支出,60.00,工资卡,交易成功,HABIT-004
            """
        let app = launch(statement: rows)
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        tap(show(app.buttons["imports.choose"], app))
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["agent.open"])
        tap(show(app.buttons["agent.rules"], app))
        let toggle = show(app.switches["habits.learn"].firstMatch, app)
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(app.buttons["habits.draft"].exists)
        capture(app, "H01-Privacy")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["habits.empty"].waitForExistence(timeout: 5))
        tap(app.navigationBars.buttons.firstMatch)
        tap(show(app.buttons["agent.openSmall"], app))
        expectText("¥37.30", for: app.staticTexts["focus.total"])
        tap(show(app.buttons["focus.classify"], app))
        let choices = app.buttons.matching(identifier: "actions.pickCategory")
        for index in 0..<3 {
            let picker = show(choices.element(boundBy: index), app)
            tap(picker)
            tap(app.buttons["餐饮"].firstMatch)
            let next = app.buttons["actions.previewCategories"]
            XCTAssertTrue(next.wait(for: \.label, toEqual: "预览 \(index + 1) 笔改动", timeout: 5))
        }
        capture(app, "H02-Picked")
        tap(app.buttons["actions.previewCategories"])
        tap(app.buttons["actions.confirm"])
        expectText("已确认 3 笔分类", for: app.staticTexts["actions.result"])
        tap(app.buttons["actions.close"])
        XCTAssertTrue(app.buttons["actions.close"].waitForNonExistence(timeout: 5))
        tap(app.navigationBars.buttons.firstMatch)
        let entry = app.buttons["agent.open"]
        XCTAssertTrue(entry.waitForExistence(timeout: 6))
        XCTAssertTrue(entry.label.contains("1 条分类规则建议"), entry.label)
        capture(app, "H03-Activity")
        tap(entry)
        expectText("云朵小铺", for: show(app.staticTexts["habits.merchant"], app))
        expectText("近 90 天，3 次手动分类都选了「餐饮」。", for: app.staticTexts["habits.reason"])
        capture(app, "H04-Suggestion")
        return app
    }

    func testLearningOffersAReviewableDraftAndOnlyClassifiesNewPurchases() {
        let app = learnThreeChoices()
        tap(show(app.buttons["habits.draft"], app))
        XCTAssertTrue(app.navigationBars["规则草稿"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["rule.enable"].exists)
        capture(app, "H05-Draft")
        let evidence = app.descendants(matching: .any)["habits.evidence"].firstMatch
        tap(evidence)
        expectField(today, "¥16.80", in: app)
        expectField(today, "¥12.50", in: app)
        expectField(today, "¥8.00", in: app)
        capture(app, "H06-Evidence")
        tap(show(app.buttons["rule.preview"], app))
        XCTAssertTrue(app.buttons["rule.enable"].waitForExistence(timeout: 5))
        capture(app, "H07-Approval")
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["habits.skipExplanation"].waitForExistence(timeout: 5))
        expectField("可归类 0 笔", "跳过 3 笔", in: app)
        capture(app, "H08-Trial")
        tap(app.buttons["rule.enable"])
        XCTAssertTrue(app.buttons["rule.enable"].waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.buttons["habits.draft"].exists)
        tap(show(app.buttons["agent.rules"], app))
        expectText("1 条规则已启用", for: app.staticTexts["rules.summary"])
        expectText("已启用", for: show(app.staticTexts["rules.status"], app))
        capture(app, "H09-Enabled")
        launchNewStatement(app)
        expectText("¥46.81", for: app.staticTexts["preview.amount.新增支出"])
        capture(app, "H10-NextImport")
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 8))
        tap(app.navigationBars["账单导入"].buttons.firstMatch)
        openTab("tab.wallet", in: app)
        expectText("¥4,855.89", for: app.staticTexts["wallet.cash"])
        capture(app, "H15-Balance")
        tap(app.buttons["wallet.settings"])
        tap(show(app.buttons["settings.rules"], app))
        expectText("本月已分类 ¥16.80 / ¥300.00", for: show(app.staticTexts["rules.usage"], app))
        XCTAssertFalse(app.buttons["habits.draft"].exists)
        capture(app, "H11-Quota")
    }

    func testDismissalsMaskAndOptOutStaySeparateFromRulePermission() {
        let app = learnThreeChoices()
        let draft = app.buttons["habits.draft"]
        tap(show(draft, app))
        tap(app.buttons["rule.cancel"])
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        // Mask a live suggestion. A muted source would make these checks pass even without privacy gating.
        tap(app.navigationBars["账单整理"].buttons.firstMatch)
        openTab("tab.home", in: app)
        tap(app.buttons["home.mask"])
        openTab("tab.activity", in: app)
        XCTAssertFalse(app.buttons["agent.open"].label.contains("条分类规则建议"))
        tap(app.buttons["agent.open"])
        XCTAssertTrue(app.buttons["privacy.reveal"].waitForExistence(timeout: 6))
        XCTAssertFalse(draft.exists)
        XCTAssertFalse(app.staticTexts["habits.merchant"].exists)
        XCTAssertFalse(app.staticTexts["habits.reason"].exists)
        capture(app, "H13-Masked")
        tap(app.buttons["privacy.reveal"])
        XCTAssertTrue(show(draft, app).exists)
        tap(show(app.buttons["habits.options"], app))
        capture(app, "H12-Options")
        tap(app.buttons["下次手动分类后提醒"])
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
        tap(show(app.buttons["agent.rules"], app))
        expectText("还没有启用的规则", for: app.staticTexts["rules.summary"])
        let reset = app.buttons["habits.reset"]
        tap(show(reset, app))
        XCTAssertTrue(show(draft, app).exists)
        tap(app.buttons["habits.options"])
        tap(app.buttons["不再建议此来源"])
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        openTab("tab.activity", in: app)
        XCTAssertFalse(app.buttons["agent.open"].label.contains("条分类规则建议"))
        tap(app.buttons["agent.open"])
        tap(show(app.buttons["agent.rules"], app))
        XCTAssertTrue(show(reset, app).exists)
        XCTAssertFalse(draft.exists)
        capture(app, "H14-Ignored")
        tap(reset)
        XCTAssertTrue(show(draft, app).exists)
        let learn = app.switches["habits.learn"].firstMatch
        if !learn.isHittable { app.swipeDown() }
        XCTAssertEqual(learn.value as? String, "1")
        learn.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(draft.waitForNonExistence(timeout: 5))
        XCTAssertEqual(learn.value as? String, "0")
        app.terminate()
        app.launch()
        openTab("tab.activity", in: app)
        tap(app.buttons["agent.open"])
        expectText("¥4,902.70", for: show(app.staticTexts["agent.cash"], app))
        XCTAssertFalse(draft.exists)
        tap(show(app.buttons["agent.rules"], app))
        expectText("还没有启用的规则", for: app.staticTexts["rules.summary"])
        XCTAssertEqual(show(learn, app).value as? String, "0")
    }

    func testOnlyNewImportsAreClassifiedAndUndoPreservesCash() {
        let app = prepare()
        capture(app, "R01-Empty")
        tap(app.buttons["rules.add"])
        tap(app.buttons["rule.source"])
        XCTAssertTrue(app.navigationBars["选择商户"].waitForExistence(timeout: 5))
        capture(app, "R02-Merchants")
        let shop = app.buttons.matching(NSPredicate(format: "identifier == 'rule.merchant' AND label CONTAINS '云朵小铺'"))
            .firstMatch
        tap(shop)
        let preview = show(app.buttons["rule.preview"], app)
        XCTAssertTrue(preview.isEnabled)
        capture(app, "R03-Editor")
        tap(preview)
        XCTAssertTrue(app.buttons["rule.enable"].waitForExistence(timeout: 5))
        capture(app, "R04-Confirmation")
        app.swipeUp()
        XCTAssertTrue(app.descendants(matching: .any)["rule.samples"].firstMatch.waitForExistence(timeout: 4))
        capture(app, "R05-Samples")
        tap(app.buttons["rule.enable"])
        expectText("已启用", for: app.staticTexts["rules.status"])
        capture(app, "R06-Enabled")
        launchNewStatement(app)
        expectText("¥46.81", for: app.staticTexts["preview.amount.新增支出"])
        capture(app, "R07-Import")
        app.swipeUp()
        capture(app, "R08-Matched")
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        let posted = app.buttons.matching(
            NSPredicate(format: "identifier == 'entry.active' AND label CONTAINS '16.80'")
        ).firstMatch
        tap(show(posted, app))
        XCTAssertTrue(app.buttons["detail.rule"].waitForExistence(timeout: 5))
        capture(app, "R09-Detail")
        tap(app.buttons["detail.rule"])
        expectText("自动分类 · 规则第 1 版", for: app.staticTexts["actions.rule"])
        capture(app, "R15-DetailReceipt")
        tap(app.buttons["actions.close"])
        tap(app.navigationBars["账单详情"].buttons["完成"])
        expectCash("¥4,932.69", in: app)
        capture(app, "R16-Home")
        openTab("tab.wallet", in: app)
        tap(app.buttons["wallet.settings"])
        tap(show(app.buttons["settings.rules"], app))
        expectText("本月已分类 ¥16.80 / ¥300.00", for: app.staticTexts["rules.usage"])
        capture(app, "R10-Usage")
        tap(show(app.buttons["rules.pause"], app))
        tap(app.buttons["rules.confirmPause"].firstMatch)
        expectText("已停用", for: app.staticTexts["rules.status"])
        capture(app, "R11-Paused")
        tap(show(app.buttons["rules.history"], app))
        expectText("自动分类 · 规则第 1 版", for: app.staticTexts["actions.rule"])
        capture(app, "R12-Receipt")
        tap(show(app.buttons["actions.undo.classify"], app))
        XCTAssertTrue(app.buttons["actions.confirm"].waitForExistence(timeout: 6))
        capture(app, "R13-Undo")
        tap(app.buttons["actions.confirm"])
        expectText("已撤销 1 笔分类", for: app.staticTexts["actions.result"])
        capture(app, "R14-Result")
        tap(app.buttons["actions.close"])
        expectText("本月已分类 ¥16.80 / ¥300.00", for: app.staticTexts["rules.usage"])
        app.terminate()
        app.launch()
        expectCash("¥4,932.69", in: app)
        expectText("¥67.31", for: app.staticTexts["home.spent"])
    }

    private func prepareAutomaticPreview(_ app: XCUIApplication) {
        tap(app.buttons["rules.add"])
        tap(app.buttons["rule.source"])
        let shop = app.buttons.matching(NSPredicate(format: "identifier == 'rule.merchant' AND label CONTAINS '云朵小铺'"))
            .firstMatch
        tap(shop)
        tap(show(app.buttons["rule.preview"], app))
        tap(app.buttons["rule.enable"])
        expectText("已启用", for: app.staticTexts["rules.status"])
        launchNewStatement(app)
    }

    func testUndoFromDetailKeepsTheReceiptAndOverviewUsable() {
        let app = prepare()
        prepareAutomaticPreview(app)
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        let posted = app.buttons.matching(
            NSPredicate(format: "identifier == 'entry.active' AND label CONTAINS '16.80'")
        ).firstMatch
        tap(show(posted, app))
        tap(show(app.buttons["detail.rule"], app))
        tap(show(app.buttons["actions.undo.classify"], app))
        tap(app.buttons["actions.confirm"])
        expectText("已撤销 1 笔分类", for: app.staticTexts["actions.result"])
        XCTAssertTrue(app.staticTexts["actions.rule"].exists)
        tap(app.buttons["actions.close"])
        XCTAssertTrue(app.buttons["detail.rule"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["未分类"].waitForExistence(timeout: 6))
        capture(app, "R22-Restored")
        tap(app.navigationBars["账单详情"].buttons["完成"])
        for _ in 0..<2 {
            expectCash("¥4,932.69", in: app)
            expectText("¥67.31", for: app.staticTexts["home.spent"])
        }
    }

    func testSentenceIsOnlyADraftAndBackgroundingCancelsApproval() {
        let app = prepare()
        tap(app.buttons["rules.add"])
        tap(app.buttons["用一句话填写"])
        let sentence = app.descendants(matching: .any)["rule.sentence"].firstMatch
        input("工资卡 支付宝 云朵小铺 单笔15元 每月80元 归到餐饮", in: sentence)
        tap(show(app.buttons["rule.fill"], app))
        XCTAssertTrue(app.staticTexts["已填写，请继续核对金额和有效期。"].waitForExistence(timeout: 5))
        capture(app, "R17-Phrase")
        tap(show(app.buttons["rule.preview"], app))
        XCTAssertTrue(app.buttons["rule.enable"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '15.00'")).firstMatch.exists)
        capture(app, "R18-Draft")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["rule.enable"].waitForNonExistence(timeout: 6))
        expectText("还没有启用的规则", for: app.staticTexts["rules.summary"])
    }

    func testMaskAndExplicitSkipCannotGrantOrApplyRules() {
        let app = prepare()
        prepareAutomaticPreview(app)
        let row = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'preview.row.' AND label CONTAINS '16.80'")
        ).firstMatch
        tap(show(row, app))
        let skip = show(app.buttons["preview.skipRule"], app)
        XCTAssertTrue(skip.isHittable)
        capture(app, "R19-Skip")
        tap(skip)
        tap(app.buttons["preview.done"])
        XCTAssertTrue(app.descendants(matching: .any)["preview.ruleCount"].firstMatch.waitForNonExistence(timeout: 6))
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        app.terminate()
        app.launch()
        tap(app.buttons["home.mask"])
        openTab("tab.wallet", in: app)
        tap(app.buttons["wallet.settings"])
        tap(show(app.buttons["settings.rules"], app))
        XCTAssertTrue(app.buttons["privacy.reveal"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["rules.usage"].exists)
        XCTAssertFalse(app.staticTexts["云朵小铺"].exists)
        capture(app, "R20-Masked")
        tap(app.buttons["privacy.reveal"])
        expectText("本月已分类 ¥0.00 / ¥300.00", for: app.staticTexts["rules.usage"])
        tap(show(app.buttons["rules.edit"], app))
        tap(show(app.buttons["rule.preview"], app))
        XCTAssertTrue(app.buttons["确认替换并启用"].waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["手动选择已锁定"].waitForExistence(timeout: 5))
        capture(app, "R21-Edit")
        tap(app.buttons["rule.enable"])
        expectText("已启用", for: app.staticTexts["rules.status"])
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS '第 2 版'")).firstMatch.waitForExistence(
                timeout: 5))
    }
}
