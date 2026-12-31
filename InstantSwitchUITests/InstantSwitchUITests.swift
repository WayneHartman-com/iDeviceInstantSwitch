import XCTest

final class InstantSwitchUITests: XCTestCase {
    #if DEBUG && targetEnvironment(simulator)
    @MainActor func testHomeTabsScopeDeviceListAndPairing() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SampleHomes"]
        app.launch()
        let tabs = app.tabBars.buttons
        XCTAssertTrue(tabs["Cabin"].waitForExistence(timeout: 6))
        XCTAssertTrue(tabs["Home"].exists)
        XCTAssertTrue(app.staticTexts["Kitchen"].exists)
        XCTAssertFalse(app.staticTexts["Cabin · Kitchen"].exists)
        app.buttons["addMenu"].tap()
        app.buttons["Add Instant Switch"].tap()
        XCTAssertTrue(app.buttons["Island lights"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Sink light"].exists)
        XCTAssertFalse(app.buttons["Table lights"].exists)
        app.buttons["Island lights"].tap()
        // A sample inventory has no live endpoint, so connection leads to manual discovery.
        XCTAssertTrue(app.staticTexts["Find Island lights"].waitForExistence(timeout: 4))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(tabs["Home"].waitForExistence(timeout: 4))
        tabs["Home"].tap()
        XCTAssertTrue(app.staticTexts["Office"].waitForExistence(timeout: 4))
        app.buttons["addMenu"].tap()
        app.buttons["Add Instant Switch"].tap()
        XCTAssertTrue(app.buttons["Table lights"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Sink light"].exists)
        app.buttons["Cancel"].tap()
    }

    @MainActor func testReplaceOnlyConfirmedSlot() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SampleSavedRemotes"]
        app.launch()
        XCTAssertTrue(app.buttons["replaceSlot1"].waitForExistence(timeout: 6))
        app.buttons["replaceSlot1"].tap()
        XCTAssertTrue(app.alerts["Replace the remote in slot 1?"].waitForExistence(timeout: 3))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertFalse(app.staticTexts["Confirmed slot 1"].exists)
        app.buttons["replaceSlot2"].tap()
        XCTAssertTrue(app.alerts["Replace the remote in slot 2?"].waitForExistence(timeout: 3))
        app.alerts.buttons["Replace and Pair"].tap()
        XCTAssertTrue(app.staticTexts["Confirmed slot 2"].waitForExistence(timeout: 3))
    }
    #endif

    @MainActor func testRoomListAndAddMenu() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SampleRooms"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Kitchen"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Office"].exists)
        app.buttons["addMenu"].tap()
        app.buttons["Add Instant Switch"].tap()
        XCTAssertTrue(app.buttons["Table lights"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Pendants"].exists)
        XCTAssertFalse(app.buttons["Overhead"].exists)
        XCTAssertFalse(app.buttons["Desk lamp"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["addMenu"].waitForExistence(timeout: 3))
    }
}
