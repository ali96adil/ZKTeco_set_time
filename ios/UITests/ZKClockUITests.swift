import XCTest

final class ZKClockUITests: XCTestCase {
    func testHomeAndDeviceProfileSettingsRender() {
        let app = XCUIApplication()
        app.launchArguments += ["-language", "en", "-appearance", "dark"]
        app.launch()
        XCTAssertTrue(app.navigationBars["ZK Clock"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Read device clock"].exists)
        XCTAssertTrue(app.buttons["Attendance archive"].exists)
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["Device IP or host"].exists)
        XCTAssertTrue(app.buttons["Check connection"].exists)
        for _ in 0..<3 where !app.buttons["Import SQLite archive"].exists { app.swipeUp() }
        XCTAssertTrue(app.buttons["Import SQLite archive"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Create encrypted backup"].exists)
        XCTAssertTrue(app.buttons["Restore encrypted backup"].exists)
    }

    func testArabicRTLAndDarkLightAppearancesRender() {
        let app = XCUIApplication()
        app.launchArguments += ["-language", "ar", "-appearance", "dark"]
        app.launch()
        XCTAssertTrue(app.staticTexts["وقت الآيفون"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["الإعدادات"].exists)
        let darkSnapshot = XCTAttachment(screenshot: app.screenshot())
        darkSnapshot.name = "Arabic RTL dark"
        darkSnapshot.lifetime = .keepAlways
        add(darkSnapshot)

        app.terminate()
        app.launchArguments = ["-language", "ar", "-appearance", "light"]
        app.launch()
        XCTAssertTrue(app.staticTexts["وقت الآيفون"].waitForExistence(timeout: 5))
        let lightSnapshot = XCTAttachment(screenshot: app.screenshot())
        lightSnapshot.name = "Arabic RTL light"
        lightSnapshot.lifetime = .keepAlways
        add(lightSnapshot)
    }
}
