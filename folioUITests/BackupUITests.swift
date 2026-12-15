import XCTest

@MainActor
final class BackupUITests: LedgerAppTests {
    private func open(_ app: XCUIApplication) {
        let button = app.buttons["home.backup"]
        for _ in 0..<5 {
            if button.waitForExistence(timeout: 2) && button.isHittable { break }
            app.swipeUp()
        }
        tap(button)
        XCTAssertTrue(app.buttons["backup.export"].waitForExistence(timeout: 6))
    }

    func testBackupEntryForNewLedgerAndMismatchedPasswords() {
        let app = launch()
        open(app)
        XCTAssertTrue(app.buttons["backup.import"].exists)
        tap(app.buttons["backup.export"])
        input("test1234", in: app.secureTextFields["backup.password"])
        input("test1235", in: app.secureTextFields["backup.confirmPassword"])
        tap(app.buttons["backup.chooseDestination"])
        XCTAssertTrue(app.staticTexts["两次密码不一致，请重新输入。"].waitForExistence(timeout: 5))
        tap(app.buttons["backup.cancelExport"])
        tap(app.navigationBars.buttons.firstMatch)
        XCTAssertTrue(app.buttons["home.firstAccount"].waitForExistence(timeout: 6))
    }

    #if targetEnvironment(simulator) && FOLIO_FILES_TESTS
        // Use an empty, disposable simulator. This path also writes an encrypted sample in Files.
        func testSystemFiles() {
            let app = launch()
            addAccount(app, name: "工资卡", balance: "5000")
            open(app)
            capture(app, "B01-Center")
            tap(app.buttons["backup.export"])
            capture(app, "B02-Password")
            input("test1234", in: app.secureTextFields["backup.password"])
            input("test1234", in: app.secureTextFields["backup.confirmPassword"])
            tap(app.buttons["backup.chooseDestination"])
            let save = app.buttons["保存"].firstMatch
            XCTAssertTrue(save.waitForExistence(timeout: 10))
            capture(app, "B03-File")
            tap(save)
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 6))
            capture(app, "B04-Saved")
            if app.alerts.buttons["好"].firstMatch.exists { tap(app.alerts.buttons["好"].firstMatch) }
            tap(app.navigationBars.buttons.firstMatch)
            addAccount(app, name: "零钱", balance: "800", first: false)
            open(app)
            tap(app.buttons["backup.import"])
            let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "folio-")).firstMatch
            if !file.waitForExistence(timeout: 2) && app.tabBars.buttons["浏览"].firstMatch.exists {
                tap(app.tabBars.buttons["浏览"].firstMatch)
            }
            if !file.waitForExistence(timeout: 2) {
                let phone = app.descendants(matching: .any).matching(
                    NSPredicate(format: "label CONTAINS %@", "我的 iPhone")
                )
                .firstMatch
                if phone.waitForExistence(timeout: 2) && phone.isHittable { tap(phone) }
            }
            XCTAssertTrue(file.waitForExistence(timeout: 5))
            capture(app, "B05-Select")
            tap(file)
            let password = app.secureTextFields["restore.password"]
            input("test1235", in: password)
            tap(app.buttons["restore.verify"])
            XCTAssertTrue(app.staticTexts["restore.problem"].waitForExistence(timeout: 5))
            capture(app, "B06-Bad")
            input("test1234", in: password)
            tap(app.buttons["restore.verify"])
            let apply = app.buttons["restore.apply"]
            XCTAssertTrue(app.staticTexts["restore.verified"].waitForExistence(timeout: 6))
            capture(app, "B07-Preview")
            tap(app.buttons["credit.mask"])
            capture(app, "B08-Hidden")
            let amounts = NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "5,800.00", "5,000.00")
            XCTAssertFalse(app.staticTexts.matching(amounts).firstMatch.exists)
            tap(app.buttons["credit.mask"])
            tap(apply)
            tap(app.alerts.buttons["取消"].firstMatch)
            XCTAssertTrue(app.staticTexts["restore.verified"].waitForExistence(timeout: 5))
            tap(apply)
            capture(app, "B09-Confirm")
            tap(app.buttons["替换并恢复"].firstMatch)
            XCTAssertTrue(app.alerts["账本已恢复"].waitForExistence(timeout: 6))
            capture(app, "B10-Restored")
            if app.alerts.buttons["好"].firstMatch.exists { tap(app.alerts.buttons["好"].firstMatch) }
            expectText("¥5,000.00", for: app.staticTexts["home.cash"])
            XCTAssertFalse(app.buttons["account.零钱"].exists)
            app.terminate()
            app.launch()
            expectText("¥5,000.00", for: app.staticTexts["home.cash"])
            open(app)
            if !app.buttons["backup.previous"].isHittable { app.swipeUp() }
            XCTAssertTrue(app.buttons["backup.previous"].waitForExistence(timeout: 5))
            capture(app, "B11-Recovery")
            tap(app.buttons["backup.previous"])
            input("test1234", in: password)
            tap(app.buttons["restore.verify"])
            XCTAssertTrue(app.staticTexts["restore.verified"].waitForExistence(timeout: 6))
            capture(app, "B12-Undo")
            tap(apply)
            tap(app.buttons["替换并恢复"].firstMatch)
            XCTAssertTrue(app.alerts["账本已恢复"].waitForExistence(timeout: 6))
            if app.alerts.buttons["好"].firstMatch.exists { tap(app.alerts.buttons["好"].firstMatch) }
            expectText("¥5,800.00", for: app.staticTexts["home.cash"])
            XCTAssertTrue(app.buttons["account.零钱"].exists)
        }
    #endif
}
