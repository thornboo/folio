import XCTest

@MainActor
final class BackupUITests: LedgerAppTests {
    private func open(_ app: XCUIApplication) {
        if app.tabBars.buttons["资产"].exists {
            openTab("tab.wallet", in: app)
            tap(app.buttons["wallet.settings"])
        }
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
        func testSystemFiles() {
            let app = launch()
            addAccount(app, name: "工资卡", balance: "5000")
            openTab("tab.plan", in: app)
            let wishes = app.segmentedControls["plan.segment"].buttons.matching(
                NSPredicate(format: "label BEGINSWITH %@", "心愿单")
            ).firstMatch
            tap(wishes)
            tap(app.buttons["wishes.add"])
            input("旅行", in: app.textFields["wish.name"])
            input("1500", in: app.textFields["wish.amount"])
            tap(app.buttons["editor.save"])
            tap(app.buttons["wish.row.旅行"])
            tap(app.buttons["wish.start"])
            tap(app.buttons["wish.save"])
            input("600", in: app.textFields["wish.money"])
            tap(app.buttons["editor.save"])
            expectText("¥600.00", for: app.staticTexts["wish.value"])
            tap(app.navigationBars.buttons.firstMatch)
            tap(app.segmentedControls["plan.segment"].buttons["储蓄"])
            tap(app.buttons["savings.add"])
            input("长期储蓄", in: app.textFields["savings.name"])
            tap(app.buttons["editor.save"])
            tap(app.buttons["savings.row.长期储蓄"])
            tap(app.buttons["savings.reserve"])
            input("350", in: app.textFields["savings.amount"])
            tap(app.buttons["editor.save"])
            expectText("¥350.00", for: app.staticTexts["savings.value"])
            tap(app.navigationBars.buttons.firstMatch)
            openTab("tab.home", in: app)
            expectText("¥4,050.00", for: app.staticTexts["home.discretionary"])
            open(app)
            capture(app, "B01-Center")
            tap(app.buttons["backup.export"])
            capture(app, "B02-Password")
            input("test1234", in: app.secureTextFields["backup.password"])
            input("test1234", in: app.secureTextFields["backup.confirmPassword"])
            tap(app.buttons["backup.chooseDestination"])
            let save = app.buttons["保存"].firstMatch
            XCTAssertTrue(save.waitForExistence(timeout: 10))
            // The Files picker can render before the local provider is ready.
            XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 20))
            capture(app, "B03-File")
            tap(save)
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 6))
            capture(app, "B04-Saved")
            if app.alerts.buttons["好"].firstMatch.exists { tap(app.alerts.buttons["好"].firstMatch) }
            tap(app.navigationBars.buttons.firstMatch)
            tap(app.navigationBars.buttons.firstMatch)
            addAccount(app, name: "零钱", balance: "800", first: false)
            open(app)
            tap(app.buttons["backup.import"])
            let files = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "folio-"))
            let file = files.firstMatch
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
            let newest = files.allElementsBoundByIndex.max { $0.label < $1.label }
            tap(newest ?? file)
            let password = app.secureTextFields["restore.password"]
            input("test1235", in: password)
            tap(app.buttons["restore.verify"])
            XCTAssertTrue(app.staticTexts["restore.problem"].waitForExistence(timeout: 5))
            capture(app, "B06-Bad")
            input("test1234", in: password)
            tap(app.buttons["restore.verify"])
            let apply = app.buttons["restore.apply"]
            XCTAssertTrue(app.staticTexts["restore.verified"].waitForExistence(timeout: 6))
            expectField("备份心愿", "1 个", in: app)
            expectField("备份储蓄", "¥350.00", in: app)
            capture(app, "B07-Preview")
            tap(app.buttons["credit.mask"])
            capture(app, "B08-Hidden")
            let amounts = NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "5,800.00", "5,000.00")
            XCTAssertFalse(app.staticTexts.matching(amounts).firstMatch.exists)
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '350.00'")).firstMatch.exists)
            tap(app.buttons["credit.mask"])
            if !apply.isHittable { app.swipeUp() }
            tap(apply)
            tap(app.alerts.buttons["取消"].firstMatch)
            XCTAssertTrue(app.staticTexts["restore.verified"].waitForExistence(timeout: 5))
            tap(apply)
            capture(app, "B09-Confirm")
            tap(app.buttons["替换并恢复"].firstMatch)
            XCTAssertTrue(app.alerts["账本已恢复"].waitForExistence(timeout: 6))
            capture(app, "B10-Restored")
            if app.alerts.buttons["好"].firstMatch.exists { tap(app.alerts.buttons["好"].firstMatch) }
            openTab("tab.wallet", in: app)
            expectText("¥5,000.00", for: app.staticTexts["wallet.cash"])
            XCTAssertFalse(app.buttons["account.零钱"].exists)
            app.terminate()
            app.launch()
            expectText("¥4,050.00", for: app.staticTexts["home.discretionary"])
            openTab("tab.plan", in: app)
            tap(app.segmentedControls["plan.segment"].buttons["储蓄"])
            expectText("¥350.00", for: app.staticTexts["savings.total"])
            open(app)
            if !app.buttons["backup.previous"].isHittable { app.swipeUp() }
            XCTAssertTrue(app.buttons["backup.previous"].waitForExistence(timeout: 5))
            capture(app, "B11-Recovery")
            tap(app.buttons["backup.previous"])
            input("test1234", in: password)
            tap(app.buttons["restore.verify"])
            XCTAssertTrue(app.staticTexts["restore.verified"].waitForExistence(timeout: 6))
            capture(app, "B12-Undo")
            if !apply.isHittable { app.swipeUp() }
            tap(apply)
            tap(app.buttons["替换并恢复"].firstMatch)
            XCTAssertTrue(app.alerts["账本已恢复"].waitForExistence(timeout: 6))
            if app.alerts.buttons["好"].firstMatch.exists { tap(app.alerts.buttons["好"].firstMatch) }
            expectText("¥4,850.00", for: app.staticTexts["home.discretionary"])
            openTab("tab.wallet", in: app)
            expectText("¥5,800.00", for: app.staticTexts["wallet.cash"])
            XCTAssertTrue(app.buttons["account.零钱"].exists)
        }
    #endif
}
