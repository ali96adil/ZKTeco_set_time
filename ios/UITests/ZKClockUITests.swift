import XCTest

final class ZKClockUITests: XCTestCase {
    func testHomeAndDeviceProfileSettingsRender() {
        let app = XCUIApplication()
        app.launchArguments += ["-language", "en", "-appearance", "dark"]
        app.launch()
        XCTAssertTrue(app.navigationBars["ZK Clock"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Read device clock"].exists)
        XCTAssertTrue(app.buttons["Open attendance archive"].exists)
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["Device IP or host"].exists)
        for _ in 0..<6 where !app.buttons["Read clock through M5 (read-only)"].exists { app.swipeUp() }
        XCTAssertTrue(app.textFields["M5 account username"].exists)
        XCTAssertTrue(app.buttons["Read clock through M5 (read-only)"].exists)
        for _ in 0..<6 where !app.buttons["Check connection"].exists { app.swipeUp() }
        XCTAssertTrue(app.buttons["Check connection"].exists)
        for _ in 0..<8 where !app.buttons["Restore encrypted backup"].exists { app.swipeUp() }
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

    func testPrivateLocalProfileSeedsOnceAndPersistsAcrossRelaunch() {
        let app = XCUIApplication()
        let json = #"{"name":"Synthetic lab","host":"10.0.0.20","port":4370,"timeZoneID":"Asia/Baghdad","networkName":"Synthetic primary","secondaryNetworkName":"Synthetic backup","communicationKey":0,"m5Host":"zkclock.local","m5PreviousIP":"10.0.0.78"}"#
        app.launchEnvironment["ZKCLOCK_LOCAL_PROFILE_B64"] = Data(json.utf8).base64EncodedString()
        app.launch()
        app.buttons["Settings"].tap()
        XCTAssertEqual(app.textFields["Device IP or host"].value as? String, "10.0.0.20")
        XCTAssertEqual(app.textFields["Wi-Fi name (reference)"].value as? String, "Synthetic primary")
        XCTAssertEqual(app.textFields["Secondary Wi-Fi (reference)"].value as? String, "Synthetic backup")

        app.terminate()
        app.launchEnvironment = [:]
        app.launch()
        app.buttons["Settings"].tap()
        XCTAssertEqual(app.textFields["Device IP or host"].value as? String, "10.0.0.20")
        XCTAssertEqual(app.textFields["Optional M5 hostname"].value as? String, "zkclock.local")
        XCTAssertEqual(app.textFields["Previous M5 IP (history only)"].value as? String, "10.0.0.78")
    }
}
