import XCTest

@MainActor
final class WishlistUITests: LedgerAppTests {
    private func scrollTo(_ button: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            if button.waitForExistence(timeout: 1) && button.isHittable { return }
            app.swipeUp()
        }
    }

    private func openWishes(_ app: XCUIApplication) {
        openTab("tab.plan", in: app)
        let seg = app.segmentedControls["plan.segment"].buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "心愿单")
        ).firstMatch
        tap(seg)
        XCTAssertTrue(app.buttons["wishes.add"].waitForExistence(timeout: 6))
    }

    private func back(_ app: XCUIApplication) {
        tap(app.navigationBars.buttons.firstMatch)
    }

    private func save(_ app: XCUIApplication) {
        tap(app.buttons["editor.save"])
        XCTAssertTrue(app.buttons["editor.save"].waitForNonExistence(timeout: 6))
    }

    private func dismissKeyboard(_ app: XCUIApplication) {
        let done = app.toolbars.buttons["完成"].firstMatch
        if done.exists && done.isHittable { tap(done) }
    }

    private func makeWish(_ app: XCUIApplication, name: String, amount: String, cooling: Bool = false) {
        tap(app.buttons["wishes.add"])
        input(name, in: app.textFields["wish.name"])
        input(amount, in: app.textFields["wish.amount"])
        dismissKeyboard(app)
        if cooling { tap(app.switches["wish.cooling"].switches.firstMatch) }
        save(app)
        let row = app.buttons["wish.row.\(name)"]
        scrollTo(row, in: app)
        tap(row)
    }

    private func fund(_ app: XCUIApplication, amount: String) {
        tap(app.buttons["wish.start"])
        tap(app.buttons["wish.save"])
        input(amount, in: app.textFields["wish.money"])
        dismissKeyboard(app)
        XCTAssertTrue(app.buttons["editor.save"].isEnabled)
        capture(app, "W04-Reserve")
        save(app)
    }

    func testTrialToPurchaseAndUndo() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        openTab("tab.plan", in: app)
        tap(app.buttons["plan.settings"])
        input("3000", in: app.textFields["plan.emergency"])
        save(app)
        openTab("tab.home", in: app)
        tap(app.buttons["home.trial"])
        input("1200", in: app.textFields["trial.amount"])
        expectText("¥800.00", for: app.staticTexts["trial.left"])
        let keyboard = app.buttons["trial.keyboard"]
        if keyboard.exists && keyboard.isHittable { tap(keyboard) }
        let start = app.buttons["trial.wish"]
        scrollTo(start, in: app)
        capture(app, "W01-Trial")
        tap(start)
        input("降噪耳机", in: app.textFields["wish.name"])
        dismissKeyboard(app)
        XCTAssertEqual(app.textFields["wish.amount"].value as? String, "1200.00")
        capture(app, "W02-Create")
        save(app)
        XCTAssertTrue(app.staticTexts["trial.saved"].waitForExistence(timeout: 6))
        tap(app.buttons["trial.done"])
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        openWishes(app)
        expectText("¥0.00", for: app.staticTexts["wishes.saved"])
        capture(app, "W03-List")
        tap(app.buttons["wish.row.降噪耳机"])
        fund(app, amount: "600")
        expectText("¥600.00", for: app.staticTexts["wish.value"])
        capture(app, "W05-Progress")
        tap(app.buttons["credit.mask"])
        expectText("••••••", for: app.staticTexts["wish.value"])
        XCTAssertFalse(app.buttons["wish.edit"].isEnabled)
        XCTAssertFalse(app.buttons["wish.purchase"].exists)
        capture(app, "W06-Hidden")
        tap(app.buttons["credit.mask"])
        tap(app.buttons["wish.purchase"])
        expectText("¥800.00", for: app.staticTexts["trial.left"])
        capture(app, "W07-Checkout")
        save(app)
        XCTAssertTrue(app.buttons["wish.receipt"].waitForExistence(timeout: 6))
        expectText("¥1,200.00", for: app.staticTexts["wish.value"])
        capture(app, "W08-Achieved")
        tap(app.buttons["credit.mask"])
        XCTAssertFalse(app.buttons["wish.unlink"].isEnabled)
        tap(app.buttons["wish.receipt"])
        let maskedUndo = app.buttons["detail.undo"]
        scrollTo(maskedUndo, in: app)
        XCTAssertTrue(maskedUndo.waitForExistence(timeout: 6))
        XCTAssertFalse(maskedUndo.isEnabled)
        XCTAssertTrue(app.buttons["detail.edit"].exists)
        XCTAssertFalse(app.buttons["detail.edit"].isEnabled)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '1,200.00'")).firstMatch.exists)
        tap(app.navigationBars.buttons["完成"].firstMatch)
        tap(app.buttons["credit.mask"])
        expectText("¥1,200.00", for: app.staticTexts["wish.value"])
        app.terminate()
        app.launch()
        expectText("¥800.00", for: app.staticTexts["home.discretionary"])
        expectText("¥1,200.00", for: app.staticTexts["home.spent"])
        expectCash("¥3,800.00", in: app)
        openWishes(app)
        tap(app.buttons["wish.row.降噪耳机"])
        tap(app.buttons["wish.receipt"])
        let undo = app.buttons["detail.undo"]
        scrollTo(undo, in: app)
        tap(undo)
        capture(app, "W09-ConfirmUndo")
        tap(app.buttons["确认撤销"])
        expectText("¥600.00", for: app.staticTexts["wish.value"])
        back(app)
        expectText("¥600.00", for: app.staticTexts["wishes.saved"])
        openTab("tab.home", in: app)
        expectText("¥1,400.00", for: app.staticTexts["home.discretionary"])
        expectText("¥0.00", for: app.staticTexts["home.spent"])
        expectCash("¥5,000.00", in: app)
    }

    func testCoolingAndExistingExpenseDoNotPostTwice() {
        let now = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
        let day = String(format: "%04d-%02d-%02d", now.year ?? 2000, now.month ?? 1, now.day ?? 1)
        let statement = """
            交易时间,交易对方,收/支,金额,收/付款方式,交易状态,交易订单号
            \(day) 00:00:01,书店,支出,120.00,工资卡,交易成功,BOOK-001
            """
        let app = launch(statement: statement)
        addAccount(app, name: "工资卡", balance: "5000")
        openImports(in: app)
        tap(app.buttons["imports.choose"])
        tap(app.buttons["preview.confirm"])
        XCTAssertTrue(app.navigationBars["导入预览"].waitForNonExistence(timeout: 8))
        back(app)
        openTab("tab.home", in: app)
        expectText("¥120.00", for: app.staticTexts["home.spent"])
        openWishes(app)
        makeWish(app, name: "摄影集", amount: "120", cooling: true)
        XCTAssertTrue(app.descendants(matching: .any)["wish.waiting"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["wish.purchase"].exists)
        capture(app, "W10-Cooling")
        tap(app.buttons["wish.edit"])
        tap(app.switches["wish.cooling"].switches.firstMatch)
        save(app)
        tap(app.buttons["wish.purchase"])
        XCTAssertTrue(app.buttons["purchase.match"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        tap(app.buttons["purchase.match"])
        capture(app, "W11-Link")
        save(app)
        tap(app.buttons["wish.unlink"])
        tap(app.buttons["确认解除"])
        XCTAssertTrue(app.buttons["wish.start"].waitForExistence(timeout: 6))
        back(app)
        openTab("tab.home", in: app)
        expectText("¥120.00", for: app.staticTexts["home.spent"])
        expectCash("¥4,880.00", in: app)
    }

    func testPurchaseImpactComparesDiscountsAndCreditWithoutChangingTheLedger() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        openTab("tab.wallet", in: app)
        tap(app.buttons["home.addCredit"])
        input("3000", in: app.textFields["account.limit"])
        save(app)
        openTab("tab.plan", in: app)
        tap(app.buttons["plan.settings"])
        input("3000", in: app.textFields["plan.emergency"])
        save(app)
        openWishes(app)
        makeWish(app, name: "降噪耳机", amount: "2400", cooling: true)
        fund(app, amount: "600")
        let compare = app.buttons["wish.impact"]
        scrollTo(compare, in: app)
        tap(compare)
        XCTAssertTrue(app.navigationBars["购买影响"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["impact.cooling"].firstMatch.exists)
        expectText("¥400.00", for: app.staticTexts["impact.amount"])
        capture(app, "Q12-Cooling")
        back(app)
        XCTAssertFalse(app.buttons["wish.purchase"].exists)
        back(app)
        openTab("tab.home", in: app)
        expectText("¥1,400.00", for: app.staticTexts["home.discretionary"])
        let entry = app.buttons["home.analysis"]
        let increase = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS '降噪耳机'"), object: entry)
        XCTAssertEqual(XCTWaiter.wait(for: [increase], timeout: 6), .completed)
        tap(entry)
        expectText("新增预算缺口", for: app.staticTexts["impact.outcome"])
        expectText("¥400.00", for: app.staticTexts["impact.amount"])
        expectText("¥1,400.00", for: app.staticTexts["impact.before.available"])
        expectText("−¥400.00", for: app.staticTexts["impact.after.available"])
        capture(app, "Q09-Wish")
        input("300", in: app.textFields["impact.price"])
        let done = app.buttons["impact.done"]
        if done.exists && done.isHittable { tap(done) }
        expectText("¥1,700.00", for: app.staticTexts["impact.after.available"])
        expectText("¥56.66", for: app.staticTexts["impact.after.daily"])
        capture(app, "Q10-Discount")
        tap(app.buttons["impact.reset"])
        tap(app.buttons["impact.payment"])
        tap(app.buttons["花呗"])
        expectText("−¥400.00", for: app.staticTexts["impact.after.available"])
        XCTAssertTrue(app.descendants(matching: .any)["impact.due"].firstMatch.waitForExistence(timeout: 5))
        capture(app, "Q11-Credit")
        back(app)
        expectText("¥1,400.00", for: app.staticTexts["home.discretionary"])
        expectCash("¥5,000.00", in: app)
        expectDebt("¥0.00", in: app)
    }

    func testAllocateAndPayWithCredit() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "2000")
        openTab("tab.wallet", in: app)
        tap(app.buttons["home.addCredit"])
        input("3000", in: app.textFields["account.limit"])
        save(app)
        openWishes(app)
        makeWish(app, name: "周末旅行", amount: "1200")
        tap(app.buttons["wish.start"])
        back(app)
        let settings = app.buttons["wishes.settings"]
        scrollTo(settings, in: app)
        tap(settings)
        tap(app.buttons["按天"])
        input("50", in: app.textFields["plan.living"])
        save(app)
        makeWish(app, name: "跑鞋", amount: "300")
        tap(app.buttons["wish.start"])
        back(app)
        XCTAssertTrue(app.buttons["wishes.allocation"].waitForExistence(timeout: 6))
        capture(app, "W12-Plans")
        tap(app.buttons["wishes.allocation"])
        XCTAssertTrue(app.buttons["editor.save"].waitForExistence(timeout: 6))
        capture(app, "W13-Suggestion")
        save(app)
        expectText("¥500.00", for: app.staticTexts["wishes.saved"])
        capture(app, "W14-Savings")
        let trip = app.buttons["wish.row.周末旅行"]
        scrollTo(trip, in: app)
        tap(trip)
        expectText("¥200.00", for: app.staticTexts["wish.value"])
        tap(app.buttons["wish.pause"])
        tap(app.buttons["wish.release"])
        input("50", in: app.textFields["wish.money"])
        save(app)
        expectText("¥150.00", for: app.staticTexts["wish.value"])
        tap(app.buttons["wish.resume"])
        tap(app.buttons["wish.purchase"])
        tap(app.buttons["purchase.account"])
        tap(app.buttons["花呗"])
        expectText("¥500.00", for: app.staticTexts["trial.left"])
        capture(app, "W15-Credit")
        save(app)
        XCTAssertTrue(app.buttons["wish.receipt"].waitForExistence(timeout: 6))
        capture(app, "W16-CreditReceipt")
        back(app)
        expectText("¥300.00", for: app.staticTexts["wishes.saved"])
        openTab("tab.home", in: app)
        expectText("¥500.00", for: app.staticTexts["home.discretionary"])
        expectText("¥1,200.00", for: app.staticTexts["home.spent"])
        expectCash("¥2,000.00", in: app)
        openWishes(app)
        tap(app.buttons["wishes.allocation"])
        capture(app, "W17-Release")
        save(app)
        expectText("¥0.00", for: app.staticTexts["wishes.saved"])
        let shoes = app.buttons["wish.row.跑鞋"]
        scrollTo(shoes, in: app)
        tap(shoes)
        let cancel = app.buttons["wish.cancel"]
        scrollTo(cancel, in: app)
        tap(cancel)
        tap(app.buttons["确认放弃"])
        tap(app.buttons["wish.reopen"])
        XCTAssertTrue(app.buttons["wish.start"].waitForExistence(timeout: 6))
    }
}
