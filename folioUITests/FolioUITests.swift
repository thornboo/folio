import XCTest

final class FolioUITests: XCTestCase {
    @MainActor
    func testLaunch() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["folio"].waitForExistence(timeout: 5))
    }
}
