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
