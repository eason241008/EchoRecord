import XCTest

final class OfflineTests: XCTestCase {
    @MainActor
    func testOfflineEntrySurvivesRelaunch() throws {
        #if !targetEnvironment(simulator)
            throw XCTSkip("仅在模拟器的独立账本运行。")
        #else
            continueAfterFailure = false
            let app = XCUIApplication()
            app.launchEnvironment["ECHO_UI_TEST"] = UUID().uuidString
            app.launch()
            let history = app.tabBars.buttons["流水"]
            XCTAssertTrue(history.waitForExistence(timeout: 10))
            history.tap()
            app.buttons["manual.add"].tap()
            let merchant = app.textFields["manual.merchant"]
            merchant.tap()
            merchant.typeText("Cafe Echo")
            let amount = app.textFields["manual.amount"]
            amount.tap()
            amount.typeText("12.34")
            app.buttons["manual.save"].tap()
            XCTAssertTrue(app.staticTexts["待上传"].waitForExistence(timeout: 5))
            app.terminate()
            app.launch()
            history.tap()
            XCTAssertTrue(app.staticTexts["Cafe Echo"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["待上传"].exists)
            app.tabBars.buttons["待确认"].tap()
            app.buttons["sync.open"].firstMatch.tap()
            XCTAssertTrue(app.textFields["sync.address"].waitForExistence(timeout: 5))
        #endif
    }
}
