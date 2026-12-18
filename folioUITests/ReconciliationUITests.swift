import XCTest

@MainActor
final class ReconciliationUITests: LedgerAppTests {
    func testReviewAndImportOverlappingWalletAndBankFiles() throws {
        let files = [
            "交易时间,对方户名,借方发生额,贷方发生额,交易账户,交易状态,流水号\n\(today) 00:00:01,支付宝-云朵咖啡,16.80,,工资卡,已入账,BANK-001",
            "交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号\n\(today) 00:00:00,云朵咖啡,支出,16.80,工资卡,交易成功,ALI-001",
        ]
        let app = launch(statement: String(decoding: try JSONEncoder().encode(files), as: UTF8.self))
        addAccount(app, name: "工资卡", balance: "5000")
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
        capture(app, "D83-Result")
        tap(app.buttons["reconciliation.done"])
        tap(app.navigationBars["账单导入"].buttons.firstMatch)
        expectCash("¥4,983.20", in: app)
    }
}
