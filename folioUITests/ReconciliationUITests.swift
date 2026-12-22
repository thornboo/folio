import XCTest

@MainActor
final class ReconciliationUITests: LedgerAppTests {
    func testUnlockExportAndReviewBothSources() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "06-wallet-bank", withExtension: "zip"))
        let files = ["zip:" + (try Data(contentsOf: url)).base64EncodedString()]
        let app = launch(statement: String(decoding: try JSONEncoder().encode(files), as: UTF8.self))
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        tap(app.buttons["imports.reconcile"])
        tap(app.buttons["reconciliation.choose"])
        let password = app.secureTextFields["reconciliation.password"].firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["reconciliation.review"].exists)
        capture(app, "8G1-Unlock")
        input("123456", in: password)
        tap(app.buttons["reconciliation.unlock"].firstMatch)
        XCTAssertTrue(app.buttons["reconciliation.review"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(password.exists)
        capture(app, "8G1-Review")
    }

    func testOptionalMailboxSyncAndReviewQueue() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        tap(app.buttons["imports.reconcile"])
        tap(app.buttons["reconciliation.mail"])
        tap(app.buttons["mail.mailbox"])
        tap(app.buttons["mailbox.add"])
        input("demo@qq.com", in: app.textFields["mailbox.login"])
        input("offline", in: app.secureTextFields["mailbox.secret"])
        input("bills@example.invalid", in: app.textFields["mailbox.sender"])
        tap(app.buttons["mailbox.save"])
        tap(app.buttons["mailbox.syncSettings"].firstMatch)
        let toggle = app.switches["mail.sync.enabled"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["mail.sync.now"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["mail.sync.now"].wait(for: \.isEnabled, toEqual: true, timeout: 6))
        capture(app, "8F3-Sync")
        let source = app.switches["mail.sync.source.alipay"].firstMatch
        XCTAssertEqual(source.value as? String, "0")
        source.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let allow = app.alerts.firstMatch.buttons["mail.sync.confirm"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 5))
        capture(app, "8F3-Permission")
        tap(allow)
        XCTAssertEqual(source.value as? String, "1")
        tap(app.navigationBars["邮箱同步"].buttons.firstMatch)
        tap(app.buttons["mailbox.back"])
        let summary = app.buttons["mail.pending.42"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["mail.pending.41"].exists)
        XCTAssertFalse(app.buttons["mail.pending.43"].exists)
        capture(app, "8F3-Queue")
        tap(summary)
        XCTAssertTrue(app.buttons["mail.reset"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["mail.review"].exists)
        tap(app.buttons["mail.reset"])
        tap(app.buttons["mail.mailbox"])
        tap(app.buttons["mailbox.manage"])
        tap(app.buttons["移除邮箱"].firstMatch)
        tap(app.alerts.firstMatch.buttons["mailbox.confirmRemove"].firstMatch)
        XCTAssertTrue(app.buttons["mailbox.syncSettings"].firstMatch.waitForNonExistence(timeout: 5))
        tap(app.buttons["mailbox.back"])
        XCTAssertFalse(app.buttons["mail.pending.41"].exists)
    }

    func testFindBillsInAnOfflineMailbox() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        tap(app.buttons["imports.reconcile"])
        tap(app.buttons["reconciliation.mail"])
        tap(app.buttons["mail.mailbox"])
        tap(app.buttons["mailbox.add"])
        XCTAssertTrue(app.secureTextFields["mailbox.secret"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["mailbox.save"].isEnabled)
        capture(app, "8F2-Add")
        tap(app.buttons["mailbox.cancel"])
        tap(app.buttons["mailbox.example"])
        let statement = app.buttons["mailbox.message.41"].firstMatch
        XCTAssertTrue(statement.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["mailbox.message.42"].exists)
        XCTAssertFalse(app.buttons["mailbox.message.43"].exists)
        capture(app, "8F2-Messages")
        tap(statement)
        XCTAssertTrue(app.descendants(matching: .any)["mail.sampleNotice"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["mail.review"].exists)
        capture(app, "8F2-Statement")
    }

    func testMailSampleIsReadOnlyAndSelectedMailRequiresReview() {
        let message = """
            From: demo@example.invalid
            Subject: 示例银行账单
            Content-Type: text/plain; charset=utf-8

            交易时间,交易对方,收支,金额,交易账户,交易状态,银行流水号
            \(today) 00:00:01,云朵咖啡,支出,16.80,工资卡,已入账,MAIL-UI-01
            """
        let app = launch(statement: message)
        addAccount(app, name: "工资卡", balance: "5000", fromMidnight: true)
        openImports(in: app)
        tap(app.buttons["imports.reconcile"])
        tap(app.buttons["reconciliation.mail"])
        tap(app.buttons["mail.sample"])
        XCTAssertTrue(app.descendants(matching: .any)["mail.sampleNotice"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["mail.review"].exists)
        capture(app, "8F-MailSample")
        tap(app.buttons["mail.reset"])
        tap(app.buttons["mail.choose"])
        tap(app.buttons["mail.review"])
        let review = app.buttons["reconciliation.review"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        capture(app, "8F-MailReview")
        tap(review)
        tap(app.alerts.firstMatch.buttons.matching(NSPredicate(format: "label == '确认导入'")).firstMatch)
        XCTAssertTrue(app.descendants(matching: .any)["reconciliation.saved"].firstMatch.waitForExistence(timeout: 5))
        tap(app.buttons["reconciliation.done"])
        tap(app.navigationBars["账单导入"].buttons.firstMatch)
        expectCash("¥4,983.20", in: app)
    }

    private var overlappingFiles: [String] {
        [
            "交易时间,对方户名,借方发生额,贷方发生额,交易账户,交易状态,流水号\n\(today) 00:00:01,支付宝-云朵咖啡,16.80,,工资卡,已入账,BANK-001",
            "交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号\n\(today) 00:00:00,云朵咖啡,支出,16.80,工资卡,交易成功,ALI-001",
        ]
    }

    func testTrialOnlyOffersLocalPreviewAndLeavesCashIntact() throws {
        let app = launch(statement: String(decoding: try JSONEncoder().encode(overlappingFiles), as: UTF8.self))
        addAccount(app, name: "工资卡", balance: "5000", fromMidnight: true)
        openImports(in: app)
        tap(app.buttons["imports.trial"])
        XCTAssertTrue(app.buttons["reconciliation.choose"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["trial.legacy"].exists)
        XCTAssertFalse(app.buttons["reconciliation.settings"].exists)
        XCTAssertFalse(app.buttons["reconciliation.mail"].exists)
        tap(app.buttons["reconciliation.choose"])
        let summary = app.descendants(matching: .any)["trial.summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 6))
        XCTAssertEqual(summary.label, "试读预计新增 1 · 关联 1 · 待确认 0 · 重复 0 · 跳过 0 · 范围外 0")
        XCTAssertFalse(app.buttons["reconciliation.review"].exists)
        XCTAssertFalse(app.buttons["reconciliation.commit"].exists)
        tap(app.buttons["reconciliation.done"])
        tap(app.navigationBars["账单导入"].buttons.firstMatch)
        expectCash("¥5,000.00", in: app)
        expectText("¥5,000.00", for: app.staticTexts["home.discretionary"])
    }

    func testReviewAndImportOverlappingWalletAndBankFiles() throws {
        let app = launch(statement: String(decoding: try JSONEncoder().encode(overlappingFiles), as: UTF8.self))
        addAccount(app, name: "工资卡", balance: "5000", fromMidnight: true)
        openImports(in: app)
        tap(app.buttons["imports.reconcile"])
        tap(app.buttons["reconciliation.settings"])
        tap(app.buttons["每月"].firstMatch)
        capture(app, "D81-Schedule")
        tap(app.buttons["reconciliation.scheduleSave"])
        let period = app.descendants(matching: .any)["reconciliation.period"].firstMatch
        tap(period)
        tap(app.buttons["全部流水"].firstMatch)
        tap(app.buttons["reconciliation.choose"])
        let review = app.buttons["reconciliation.review"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 6))
        capture(app, "D82-Review")
        tap(review)
        tap(app.alerts.firstMatch.buttons.matching(NSPredicate(format: "label == '确认导入'")).firstMatch)
        XCTAssertTrue(app.descendants(matching: .any)["reconciliation.saved"].firstMatch.waitForExistence(timeout: 5))
        capture(app, "8G1-Coverage")
        tap(app.buttons["reconciliation.done"])
        tap(app.buttons["各平台核对进度"].firstMatch)
        expectField("支付宝", "待核对", in: app)
        capture(app, "8G1-Progress")
        tap(app.navigationBars["账单导入"].buttons.firstMatch)
        expectCash("¥4,983.20", in: app)
        expectText("¥4,983.20", for: app.staticTexts["home.discretionary"])
        XCTAssertTrue(app.staticTexts["home.estimate"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["home.reconciliation"].exists)
        capture(app, "8G1-Home")
        tap(app.buttons["home.mask"])
        expectText("••••••", for: app.staticTexts["home.discretionary"])
        XCTAssertFalse(app.staticTexts["home.estimate"].exists || app.buttons["home.reconciliation"].exists)
        tap(app.buttons["home.mask"])
    }
}
