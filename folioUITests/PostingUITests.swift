import XCTest

@MainActor
final class PostingUITests: LedgerAppTests {
    func testStandingConsentCanBeReviewedAndStopped() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        tap(app.buttons["imports.posting"])
        tap(app.buttons["posting.add"])
        let review = app.buttons["posting.review"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        if !review.isHittable { app.swipeUp() }
        capture(app, "C81-Editor")
        tap(review)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        capture(app, "C82-Consent")
        let confirm = alert.buttons.matching(NSPredicate(format: "identifier == 'posting.confirm' OR label == '确认启用'"))
        tap(confirm.firstMatch)
        let summary = app.staticTexts["posting.summary"].firstMatch
        expectText("1 条规则已启用", for: summary)
        capture(app, "C83-Active")
        tap(app.buttons["posting.pauseAll"].firstMatch)
        expectText("还没有启用的规则", for: summary)
        tap(app.buttons["posting.done"])
        XCTAssertTrue(app.buttons["imports.posting"].waitForExistence(timeout: 5))
    }
}
