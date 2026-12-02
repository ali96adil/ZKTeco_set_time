import XCTest

final class ZKClockUITests: XCTestCase {
    func testHomeAndDeviceProfileSettingsRender() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["ZK Clock"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Read device clock"].exists)
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["Device IP or host"].exists)
        XCTAssertTrue(app.buttons["Check connection"].exists)
    }
}
