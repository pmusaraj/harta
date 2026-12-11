import XCTest
import UIKit

/// Opt-in capture workflow. Uses a dedicated simulator seeded by scripts/app-store-assets/prepare.py.
@MainActor
final class AppStoreScreenshotTests: XCTestCase {
    func testCaptureAppStoreScreens() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_APP_STORE_SCREENSHOTS"] == "1")
        let app = XCUIApplication()
        app.launchArguments = ["-mapStyle", "everyday", "-mapOverlays", "0"]
        app.launch()
        XCTAssertTrue(app.buttons["map.saved"].waitForExistence(timeout: 20))
        settle(8)
        capture("01-explore", app)
        app.buttons["map.saved"].tap()
        XCTAssertTrue(app.buttons["saved.place.demo-park"].waitForExistence(timeout: 5))
        settle(1)
        capture("02-your-places", app)
        app.buttons["saved.place.demo-park"].tap()
        XCTAssertTrue(app.buttons["place.go"].waitForExistence(timeout: 5))
        settle(15)
        capture("03-plan-a-visit", app)
        app.buttons["place.icon"].tap()
        XCTAssertTrue(app.navigationBars["Choose an icon"].waitForExistence(timeout: 5))
        settle(2)
        capture("04-make-it-yours", app)
        // The iPad set uses four scenes; the optional layers sheet is captured on iPhone.
        if UIDevice.current.userInterfaceIdiom == .pad { return }
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["map.layers"].waitForExistence(timeout: 15))
        app.buttons["map.layers"].tap()
        if !app.navigationBars["Map layers"].waitForExistence(timeout: 3) {
            app.buttons["map.layers"].tap()
        }
        XCTAssertTrue(app.navigationBars["Map layers"].waitForExistence(timeout: 5))
        settle(2)
        capture("05-explore-more", app)
    }

    func testCaptureNavigationScreens() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["RUN_APP_STORE_SCREENSHOTS"] == "1" && env["RUN_LIVE_ROUTING_TESTS"] == "1")

        let app = XCUIApplication()
        app.launchArguments = ["-mapStyle", "everyday", "-mapOverlays", "0"]
        app.launch()

        // Scene 1: Route preview before starting turn-by-turn navigation.
        XCTAssertTrue(app.buttons["map.saved"].waitForExistence(timeout: 20))
        app.buttons["map.saved"].tap()
        XCTAssertTrue(app.buttons["saved.place.demo-park"].waitForExistence(timeout: 5))
        app.buttons["saved.place.demo-park"].tap()
        let goButton = app.buttons["place.go"]
        XCTAssertTrue(goButton.waitForExistence(timeout: 5))
        app.segmentedControls.buttons["Walk"].tap()
        expectation(for: NSPredicate(format: "label CONTAINS %@", "min"), evaluatedWith: goButton)
        waitForExpectations(timeout: 20)
        settle(5)
        capture("01-route-preview", app)

        // Scene 2: Active cycling navigation (light appearance, voice muted).
        app.segmentedControls.buttons["Cycle"].tap()
        settle(2)
        goButton.tap()
        waitForActiveNavigation(in: app)
        let muteButton = app.buttons["navigation.mute"]
        if muteButton.label == "Mute" { muteButton.tap() }
        settle(6)
        capture("02-navigation-cycle-light", app)
        app.buttons["navigation.end"].tap()

        // Scene 3: Active driving navigation (light appearance, spoken guidance enabled).
        XCTAssertTrue(app.buttons["map.saved"].waitForExistence(timeout: 10))
        app.buttons["map.saved"].tap()
        XCTAssertTrue(app.buttons["saved.place.demo-market"].waitForExistence(timeout: 5))
        app.buttons["saved.place.demo-market"].tap()
        XCTAssertTrue(goButton.waitForExistence(timeout: 5))
        app.segmentedControls.buttons["Drive"].tap()
        settle(2)
        goButton.tap()
        waitForActiveNavigation(in: app)
        if muteButton.label == "Unmute" { muteButton.tap() }
        settle(6)
        capture("03-navigation-drive-voice-light", app)
        if muteButton.label == "Mute" { muteButton.tap() }
        app.buttons["navigation.end"].tap()
    }

    private func waitForActiveNavigation(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["navigation.end"].waitForExistence(timeout: 15))
        let instruction = app.staticTexts["navigation.instruction"]
        XCTAssertTrue(instruction.waitForExistence(timeout: 40))
        let ready = NSPredicate(
            format: "label != %@ AND label != %@ AND label != %@",
            "Finding your location…", "Preparing your route…", "Follow the route"
        )
        expectation(for: ready, evaluatedWith: instruction)
        waitForExpectations(timeout: 40)
        XCTAssertFalse(app.buttons["Retry"].exists)
        XCTAssertFalse(app.staticTexts["Off route — waiting for an updated route"].exists)
        let recenter = app.buttons["Recenter"]
        if recenter.isHittable { recenter.tap() }
    }

    private func settle(_ seconds: TimeInterval) {
        let rendering = expectation(description: "Allow map tiles and presentation to settle")
        rendering.isInverted = true
        wait(for: [rendering], timeout: seconds)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
