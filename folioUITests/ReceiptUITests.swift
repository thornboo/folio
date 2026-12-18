import XCTest

@MainActor
final class ReceiptUITests: LedgerAppTests {
    private func open(_ app: XCUIApplication) {
        openImports(in: app)
        tap(app.buttons["imports.receipts"])
        XCTAssertTrue(app.buttons["receipts.pick"].waitForExistence(timeout: 6))
    }

    func testImagesAndPostingRequireSeparateChoices() {
        let app = launch()
        addAccount(app, name: "工资卡", balance: "5000")
        open(app)
        let start = app.buttons["receipts.prepare"]
        let grant = app.switches["receipts.automatic"].firstMatch
        XCTAssertFalse(start.isEnabled)
        XCTAssertEqual(grant.value as? String, "0")
        XCTAssertFalse(app.buttons["receipts.settings"].exists)
        capture(app, "R01-Select")
        tap(app.buttons["AI 识别"].firstMatch)
        XCTAssertTrue(app.buttons["receipts.settings"].waitForExistence(timeout: 4))
        XCTAssertFalse(start.isEnabled)
        tap(app.buttons["receipts.settings"])
        XCTAssertTrue(app.buttons["models.add"].waitForExistence(timeout: 6))
        tap(app.navigationBars["AI 与隐私"].buttons["完成"].firstMatch)
        XCTAssertFalse(start.isEnabled)
        tap(app.buttons["receipts.close"])
        XCTAssertTrue(app.buttons["imports.receipts"].waitForExistence(timeout: 4))
    }

    #if targetEnvironment(simulator)
        private func isolatedPhotoApp() throws -> XCUIApplication {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("folio Receipts ") == true,
                "Use a dedicated receipt simulator containing only synthetic samples.")
            let app = launch()
            addAccount(app, name: "工资卡", balance: "5000")
            open(app)
            return app
        }

        /// Import ReceiptRefund.png then ReceiptPayment.png from ReceiptVisionTests
        /// into an empty test simulator. Never exercise the user's photo library.
        private func pick(_ count: Int, in app: XCUIApplication) {
            tap(app.buttons["receipts.pick"])
            let grid = app.images.matching(identifier: "PXGGridLayout-Info")
            XCTAssertTrue(grid.element(boundBy: count - 1).waitForExistence(timeout: 8))
            // The grid exposes photo frames as non-interactive accessibility images.
            for index in 0..<count {
                let frame = grid.element(boundBy: index).frame
                XCTAssertFalse(frame.isEmpty)
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            }
            let accept = app.buttons.matching(
                NSPredicate(
                    format:
                        "label IN {'完成', '添加', '好', '选择', '选取', 'Done', 'Add'} OR identifier IN {'Done', 'Add', 'PickerAddButton'}"
                )
            ).firstMatch
            tap(accept)
            XCTAssertTrue(app.buttons["receipts.image.\(count)"].waitForExistence(timeout: 20))
            XCTAssertTrue(app.buttons["receipts.pick"].waitForExistence(timeout: 10))
        }

        /// Also place ReceiptPayment.png under On My iPhone as FolioDemoPayment.png.
        func testFilePickerReadsTheSameReceiptAndBlocksItsPhotoCopy() throws {
            let app = try isolatedPhotoApp()
            tap(app.buttons["receipts.files"])
            let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'FolioDemoPayment'")).firstMatch
            if !file.waitForExistence(timeout: 2), app.tabBars.buttons["浏览"].firstMatch.exists {
                tap(app.tabBars.buttons["浏览"].firstMatch)
            }
            if !file.waitForExistence(timeout: 2) {
                let phone = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '我的 iPhone'"))
                    .firstMatch
                if phone.waitForExistence(timeout: 2), phone.isHittable { tap(phone) }
            }
            XCTAssertTrue(file.waitForExistence(timeout: 6))
            capture(app, "R11-File")
            tap(file)
            let submit = app.buttons.matching(NSPredicate(format: "label IN {'打开','完成','添加','选取','Open','Done'}"))
                .firstMatch
            if submit.waitForExistence(timeout: 2), submit.isHittable { tap(submit) }
            XCTAssertTrue(app.buttons["receipts.image.1"].waitForExistence(timeout: 12))
            tap(app.buttons["receipts.prepare"])
            tap(app.buttons["receipts.confirm"])
            tap(app.buttons["receipts.done"])
            tap(app.buttons["imports.receipts"])
            pick(1, in: app)
            tap(app.buttons["receipts.prepare"])
            XCTAssertTrue(app.buttons["receipts.done"].waitForExistence(timeout: 6))
            XCTAssertTrue(app.buttons["receipts.row.1"].label.contains("重复"))
            tap(app.buttons["receipts.close"])
            tap(app.navigationBars.buttons.firstMatch)
            expectCash("¥4,976.50", in: app)
        }

        private func visible(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
            for _ in 0..<5 {
                if element.waitForExistence(timeout: 0.5), element.isHittable, element.frame.maxY < app.frame.maxY - 105
                {
                    break
                }
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.69))
                start.press(
                    forDuration: 0.12, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.42)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            return element
        }

        private func allow(_ id: String, in app: XCUIApplication) {
            let toggle = visible(app.switches[id].firstMatch, in: app)
            XCTAssertTrue(toggle.isHittable)
            XCTAssertEqual(toggle.value as? String, "0")
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            let change = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: toggle)
            XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 5), .completed)
        }

        private func enableAutomatic(_ app: XCUIApplication) {
            allow("receipts.automatic", in: app)
            XCTAssertFalse(app.buttons["receipts.prepare"].isEnabled)
            tap(visible(app.buttons["receipts.allow.工资卡"], in: app))
            XCTAssertTrue(app.buttons["receipts.prepare"].isEnabled)
        }

        private func checkBook(_ app: XCUIApplication) {
            tap(app.buttons["receipts.done"])
            XCTAssertTrue(app.navigationBars["账单导入"].waitForExistence(timeout: 6))
            tap(app.navigationBars.buttons.firstMatch)
            expectCash("¥4,976.50", in: app)
        }

        func testPickerBatchPostsOnlyTheVerifiedExpenseAndCatchesReplays() throws {
            let app = try isolatedPhotoApp()
            pick(2, in: app)
            capture(app, "R02-Batch")
            tap(app.buttons["receipts.image.1"])
            let preview = app.descendants(matching: .any)["receipts.mask.image"].firstMatch
            XCTAssertTrue(preview.waitForExistence(timeout: 4))
            let start = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.23))
            let end = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.37))
            start.press(forDuration: 0.15, thenDragTo: end)
            XCTAssertTrue(app.buttons["receipts.mask.reset"].waitForExistence(timeout: 5))
            capture(app, "R03-Mask")
            tap(app.buttons["receipts.mask.reset"])
            tap(app.buttons["receipts.mask.done"])
            enableAutomatic(app)
            capture(app, "R04-Limits")
            tap(app.buttons["receipts.prepare"])
            XCTAssertTrue(app.buttons["receipts.send"].waitForExistence(timeout: 4))
            capture(app, "R05-Approve")
            tap(app.buttons["receipts.inspect.1"])
            tap(app.buttons["receipts.inspect.done"])
            tap(app.buttons["receipts.send"])
            XCTAssertTrue(app.buttons["receipts.done"].waitForExistence(timeout: 10))
            capture(app, "R06-Imported")
            XCTAssertTrue(app.buttons["receipts.row.1"].label.contains("已入账"))
            XCTAssertTrue(app.buttons["receipts.row.2"].label.contains("待确认"))
            tap(app.buttons["receipts.done"])
            tap(app.buttons["imports.receipts"])
            pick(1, in: app)
            XCTAssertEqual(app.switches["receipts.automatic"].firstMatch.value as? String, "0")
            tap(app.buttons["receipts.prepare"])
            XCTAssertTrue(app.buttons["receipts.done"].waitForExistence(timeout: 6))
            XCTAssertTrue(app.buttons["receipts.row.1"].label.contains("重复"))
            capture(app, "R07-Duplicate")
            tap(app.buttons["receipts.close"])
            tap(app.navigationBars.buttons.firstMatch)
            expectCash("¥4,976.50", in: app)
        }

        func testSinglePreviewAcceptsACategoryCorrectionAndRequiresConfirmation() throws {
            let app = try isolatedPhotoApp()
            pick(1, in: app)
            tap(app.buttons["receipts.prepare"])
            XCTAssertTrue(app.buttons["receipts.confirm"].waitForExistence(timeout: 6))
            tap(app.buttons["receipts.row.1"])
            XCTAssertTrue(app.buttons["receipts.edit.done"].waitForExistence(timeout: 6))
            capture(app, "R08-Edit")
            tap(visible(app.buttons["receipts.edit.category"], in: app))
            tap(app.buttons["学习"].firstMatch)
            tap(app.buttons["receipts.edit.done"])
            XCTAssertTrue(app.buttons["receipts.row.1"].waitForExistence(timeout: 6))
            XCTAssertTrue(app.buttons["receipts.row.1"].label.contains("学习"))
            tap(app.buttons["receipts.confirm"])
            XCTAssertTrue(app.buttons["receipts.done"].waitForExistence(timeout: 6))
            checkBook(app)
        }

        func testExplicitPhotoConsentUsesMockServiceThenPostsFromLocalProof() throws {
            let app = try isolatedPhotoApp()
            tap(app.buttons["AI 识别"].firstMatch)
            tap(app.buttons["receipts.settings"])
            tap(app.buttons["models.add"])
            tap(app.buttons["models.preset"])
            tap(app.buttons["DeepSeek"])
            input("fixture-only", in: app.secureTextFields["models.key"])
            tap(app.buttons["models.save"])
            let profile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'models.profile.'"))
                .firstMatch
            tap(profile)
            allow("models.enable", in: app)
            allow("models.images.enable", in: app)
            tap(app.navigationBars["模型服务"].buttons.firstMatch)
            tap(app.navigationBars["AI 与隐私"].buttons["完成"].firstMatch)
            pick(1, in: app)
            enableAutomatic(app)
            tap(app.buttons["receipts.prepare"])
            XCTAssertTrue(app.buttons["receipts.send"].waitForExistence(timeout: 5))
            capture(app, "R09-ModelPreview")
            tap(app.buttons["receipts.close"])
            XCTAssertTrue(app.buttons["receipts.pick"].waitForExistence(timeout: 4))
            tap(app.buttons["receipts.prepare"])
            tap(app.buttons["receipts.send"])
            XCTAssertTrue(app.buttons["receipts.done"].waitForExistence(timeout: 10))
            capture(app, "R10-ModelResult")
            XCTAssertTrue(app.buttons["receipts.row.1"].label.contains("已入账"))
            checkBook(app)
        }
    #endif
}
