import XCTest

final class FormaUITests: XCTestCase {
    func testDiagnosticsButtonOpensNativeShareSheet() {
        let app = XCUIApplication()
        app.launchEnvironment["FORMA_UI_TESTING"] = "1"
        app.launch()
        let device = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Device")).firstMatch
        XCTAssertTrue(device.waitForExistence(timeout: 8))
        device.tap()
        let share = app.buttons["hardware-export-json"]
        XCTAssertTrue(share.waitForExistence(timeout: 8))
        share.tap()
        let save = app.descendants(matching: .any).matching(identifier: "Save to Files").firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Forma-diagnostics-share"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testObjectModeShowsLidGuideAndDirectMeasurementEntry() {
        let app = XCUIApplication()
        app.launchEnvironment["FORMA_UI_TESTING"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["startCapture"].waitForExistence(timeout: 10))
        app.buttons["mode-object"].tap()
        XCTAssertEqual(app.staticTexts["captureModeDescription"].label, "Small items and parts")
        let objectGuide = app.buttons["objectLidGuide"]
        XCTAssertTrue(objectGuide.isHittable)
        objectGuide.tap()
        let guide = app.navigationBars["Measure a Lid or Part"]
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        guide.buttons["Done"].tap()

        let sample = app.buttons["exploreDemo"]
        for _ in 0..<5 where !sample.isHittable { app.swipeUp() }
        XCTAssertTrue(sample.isHittable)
        sample.tap()
        let measure = app.buttons["measureInStudio"]
        XCTAssertTrue(measure.waitForExistence(timeout: 12))
        for _ in 0..<3 where !measure.isHittable { app.swipeUp() }
        measure.tap()
        XCTAssertTrue(app.staticTexts["studioMeasurementResult"].waitForExistence(timeout: 8))
        let units = app.buttons["studioMeasurementUnit"]
        XCTAssertTrue(units.waitForExistence(timeout: 5))
        units.tap()
        app.buttons["Millimeters"].tap()
        XCTAssertTrue(app.staticTexts["studioMeasurementResult"].label.hasSuffix("mm"))

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Forma-measure-in-millimeters"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testPrimaryCaptureControlSupportsLargestDynamicType() throws {
        let app = XCUIApplication()
        app.launchEnvironment["FORMA_UI_TESTING"] = "1"
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let capture = app.buttons["startCapture"]
        XCTAssertTrue(capture.waitForExistence(timeout: 10))
        for _ in 0..<4 where !capture.isHittable { app.swipeUp() }
        XCTAssertTrue(capture.isHittable)
        XCTAssertGreaterThanOrEqual(capture.frame.height, 44)
        XCTAssertGreaterThanOrEqual(capture.frame.width, 44)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Forma-largest-Dynamic-Type"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
    func testLibraryDemoAndDeviceNavigation() throws {
        let app = XCUIApplication()
        app.launchEnvironment["FORMA_UI_TESTING"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["startCapture"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Device"].tap()
        XCTAssertTrue(app.staticTexts["Device Capabilities"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Guide"].tap()
        XCTAssertTrue(app.staticTexts["Get a Better Scan"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Library"].tap()
        let sample = app.buttons["exploreDemo"]
        for _ in 0..<4 where !sample.isHittable { app.swipeUp() }
        XCTAssertTrue(sample.isHittable)
        sample.tap()
        XCTAssertTrue(app.navigationBars["Scan Details"].waitForExistence(timeout: 15))
        app.buttons["expandModel"].tap()
        XCTAssertTrue(app.buttons["studioClose"].waitForExistence(timeout: 8))
        app.buttons["studioPerformance"].tap()
        XCTAssertTrue(app.otherElements["studioPerformanceHUD"].waitForExistence(timeout: 5))
        app.buttons["studioAntialiasing"].tap()
        app.buttons["Smooth · No Antialiasing"].tap()
        XCTAssertTrue(app.buttons["studioAntialiasing"].label.contains("Smooth"))
        app.buttons["studioAntialiasing"].tap()
        app.buttons["Sharp · 4×"].tap()
        app.buttons["studioPerformance"].tap()
        app.buttons["studioAppearance_wireframe"].tap()
        app.buttons["studioAppearance_solid"].tap()
        app.buttons["studioRecenter"].tap()
        app.buttons["studioViewpoint"].tap()
        app.buttons["Front"].tap()
        app.buttons["studioMeasure"].tap()
        XCTAssertTrue(app.segmentedControls["studioMeasurementMode"].waitForExistence(timeout: 5))
        app.segmentedControls["studioMeasurementMode"].buttons["Planar Area"].tap()
        XCTAssertTrue(app.staticTexts["studioMeasurementResult"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["studioMeasurementResult"].label.contains("m²"))
        app.buttons["studioResetMeasurement"].tap()
        app.buttons["studioClose"].tap()
        XCTAssertTrue(app.switches["measureToggle"].waitForExistence(timeout: 5))
        app.switches["measureToggle"].tap()
        XCTAssertTrue(app.staticTexts["measurementResult"].waitForExistence(timeout: 5))
        app.switches["measureToggle"].tap()
        app.swipeUp()
        app.swipeUp()
        app.buttons["verifyIntegrity"].tap()
        XCTAssertTrue(app.staticTexts["integrityResult"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["integrityResult"].label.contains("match"))
        app.swipeDown()
        app.swipeDown()
        app.navigationBars["Scan Details"].buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["demoScan"].waitForExistence(timeout: 5))

        let search = app.searchFields.firstMatch
        for _ in 0..<4 where !search.isHittable { app.swipeDown() }
        XCTAssertTrue(search.isHittable)
        search.tap()
        search.typeText("Sample")
        XCTAssertTrue(app.buttons["demoScan"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["startCapture"].exists)
        search.typeText(" missing")
        let noResults = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH[c] %@", "No Results"))
        XCTAssertTrue(noResults.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["demoScan"].exists)
    }

    func testSampleCanPrepareAndShareGLBFromExportPicker() throws {
        let app = XCUIApplication()
        app.launchEnvironment["FORMA_UI_TESTING"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["startCapture"].waitForExistence(timeout: 10))
        let sample = app.buttons["exploreDemo"]
        for _ in 0..<4 where !sample.isHittable { app.swipeUp() }
        sample.tap()
        let export = app.buttons["openScanExporter"]
        XCTAssertTrue(export.waitForExistence(timeout: 15))
        export.tap()
        XCTAssertTrue(app.navigationBars["Export Scan"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["exportFormat"].exists || app.staticTexts["GLB"].exists)
        app.buttons["prepareExport"].tap()
        XCTAssertTrue(app.buttons["sharePreparedExport"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["preparedExportFilename"].label.hasSuffix(".glb"))

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Forma-export-ready"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.buttons["sharePreparedExport"].tap()
        let save = app.descendants(matching: .any).matching(identifier: "Save to Files").firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
    }

    func testSimulatorExplainsUnavailableCaptureWithoutSavingFakeData() throws {
        let app = XCUIApplication()
        app.launchEnvironment["FORMA_UI_TESTING"] = "1"
        app.launchArguments += ["-AppleLanguages", "(es)"]
        app.launch()
        XCTAssertTrue(app.buttons["startCapture"].waitForExistence(timeout: 10))
        for (mode, message) in [("lidar", "LiDAR Unavailable"), ("object", "Device Unsupported"), ("room", "Couldn’t Create the Floor Plan")] {
            app.buttons["mode-\(mode)"].tap()
            app.buttons["startCapture"].tap()
            if mode == "lidar" {
                XCTAssertTrue(app.buttons["chooseStandalone"].waitForExistence(timeout: 5))
                app.buttons["chooseStandalone"].tap()
                app.buttons["confirmCaptureExecution"].tap()
            }
            XCTAssertTrue(app.staticTexts[message].waitForExistence(timeout: 8))
            XCTAssertTrue(app.buttons["closeCapture"].exists)
            app.buttons["closeCapture"].tap()
            XCTAssertTrue(app.buttons["startCapture"].waitForExistence(timeout: 5))
        }
    }
}
