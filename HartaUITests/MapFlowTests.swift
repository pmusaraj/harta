import XCTest

@MainActor
final class MapFlowTests: XCTestCase {
    func testLongPressRenamesSavedPlace() {
        let app = XCUIApplication()
        app.launchArguments = ["-mapOverlays", "0"]
        app.launch()
        XCTAssertTrue(app.buttons["map.saved"].waitForExistence(timeout: 15))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let save = app.buttons["place.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        if save.label != "Saved" { save.tap() }
        let title = app.staticTexts["place.name"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.press(forDuration: 1.2)
        let alert = app.alerts["Rename saved place"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let field = alert.textFields.firstMatch
        field.tap()
        if let value = field.value as? String {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        field.typeText("Family meeting point")
        alert.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Family meeting point"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["map.saved"].waitForExistence(timeout: 15))
        app.buttons["map.saved"].tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                  "saved.place.", "Family meeting point")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.staticTexts["Family meeting point"].waitForExistence(timeout: 5))
        app.buttons["place.save"].tap()
    }

    func testSavedPlaceIconPickerPersistsWithoutOpeningPlace() {
        let app = XCUIApplication()
        app.launchArguments = ["-mapOverlays", "0"]
        app.launch()
        XCTAssertTrue(app.buttons["map.saved"].waitForExistence(timeout: 15))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let save = app.buttons["place.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        if save.label == "Saved" { save.tap() }
        save.tap()
        app.buttons["Done"].tap()
        app.buttons["map.saved"].tap()
        let icon = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "saved.icon.pin:")).firstMatch
        XCTAssertTrue(icon.waitForExistence(timeout: 5))
        let identifier = icon.identifier
        XCTAssertEqual(icon.value as? String, "Bookmark")
        icon.tap()
        XCTAssertTrue(app.navigationBars["Choose an icon"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["place.go"].exists)
        let picker = XCTAttachment(screenshot: app.screenshot())
        picker.name = "Saved place icon picker"
        picker.lifetime = .keepAlways
        add(picker)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("bicycle")
        let bicycle = app.buttons["saved.icon.option.symbol:bicycle"]
        XCTAssertTrue(bicycle.waitForExistence(timeout: 15))
        bicycle.tap()
        XCTAssertTrue(app.navigationBars["Choose an icon"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons[identifier].value as? String, "Bicycle")
        app.terminate()
        app.launch()
        app.buttons["map.saved"].tap()
        XCTAssertTrue(app.buttons[identifier].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons[identifier].value as? String, "Bicycle")
        let saved = XCTAttachment(screenshot: app.screenshot())
        saved.name = "Saved place with custom icon"
        saved.lifetime = .keepAlways
        add(saved)
        let rowIdentifier = identifier.replacingOccurrences(of: "saved.icon.", with: "saved.place.")
        app.buttons[rowIdentifier].tap()
        XCTAssertTrue(app.buttons["place.save"].waitForExistence(timeout: 5))
        let map = XCTAttachment(screenshot: app.screenshot())
        map.name = "Selected saved place icon on map"
        map.lifetime = .keepAlways
        add(map)
        app.buttons["place.save"].tap()
        app.buttons["Done"].tap()
    }

    func testEmptyMapTapDismissesOpenPanesWithoutSelectedPlace() {
        let app = XCUIApplication()
        app.launchArguments = ["-mapOverlays", "0"]
        app.launch()
        for (button, title) in [("map.saved", "Saved places"),
                                ("map.layers", "Map layers"),
                                ("map.settings", "Settings")] {
            XCTAssertTrue(app.buttons[button].waitForExistence(timeout: 15))
            app.buttons[button].tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))

            app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.25)).tap()

            XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.buttons["map.search"].isHittable)
        }
    }

    func testEmptyMapTapDismissesSelectedPlace() {
        let app = XCUIApplication()
        for overlays in ["0", "8"] {
            app.launchArguments = ["-mapOverlays", overlays]
            app.launch()
            XCTAssertTrue(app.buttons["map.search"].waitForExistence(timeout: 15))
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
            XCTAssertTrue(app.buttons["place.save"].waitForExistence(timeout: 5))

            app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.25)).tap()

            XCTAssertTrue(app.buttons["place.save"].waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.buttons["map.search"].isHittable)
            app.terminate()
        }
    }

    func testOptionalLayersPersist() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["map.layers"].waitForExistence(timeout: 15))
        let needsReset = (app.buttons["map.layers"].value as? String) != "0 enabled"
        app.buttons["map.layers"].tap()
        if needsReset {
            let clear = app.buttons["Turn off all layers"]
            scrollTo(clear, in: app)
            if clear.exists && clear.isEnabled { clear.tap() }
            for _ in 0..<4 {
                if app.switches["layers.chargers"].isHittable { break }
                if app.collectionViews.firstMatch.exists {
                    app.collectionViews.firstMatch.swipeDown()
                } else {
                    app.swipeDown()
                }
            }
        }
        for key in ["chargers", "toilets", "parking", "cycling", "transit", "essentials"] {
            let toggle = app.switches["layers.\(key)"]
            scrollTo(toggle, in: app)
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            XCTAssertEqual(toggle.value as? String, "1")
        }
        let layersScreenshot = XCTAttachment(screenshot: app.screenshot())
        layersScreenshot.name = "Enabled map layers"
        layersScreenshot.lifetime = .keepAlways
        add(layersScreenshot)
        app.buttons["Done"].tap()
        XCTAssertEqual(app.buttons["map.layers"].value as? String, "6 enabled")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["map.layers"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["map.layers"].value as? String, "6 enabled")
        app.buttons["map.settings"].tap()
        let quiet = app.buttons["settings.style.quiet"]
        scrollTo(quiet, in: app)
        quiet.tap()
        app.buttons["Done"].tap()
        XCTAssertEqual(app.buttons["map.layers"].value as? String, "6 enabled")
        XCTAssertFalse(app.staticTexts["The map couldn’t load. Check your connection and try again."].exists)
        app.buttons["map.layers"].tap()
        let clear = app.buttons["Turn off all layers"]
        scrollTo(clear, in: app)
        clear.tap()
        app.buttons["Done"].tap()
        XCTAssertEqual(app.buttons["map.layers"].value as? String, "0 enabled")
        app.buttons["map.settings"].tap()
        let everyday = app.buttons["settings.style.everyday"]
        scrollTo(everyday, in: app)
        everyday.tap()
        app.buttons["Done"].tap()
    }

    func testCompactSearchDismissesOutsideWithoutResults() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["map.search"].tap()
        XCTAssertTrue(app.textFields["search.input"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let panel = app.otherElements["search.panel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertLessThan(panel.frame.height, 360)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Compact blurred search"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.typeText("Toronto")
        app.buttons["search.dismiss"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).tap()
        XCTAssertTrue(app.buttons["map.search"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["search.input"].exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

    func testMapStylesInLightAndDarkAppearance() {
        let device = XCUIDevice.shared
        let originalAppearance = device.appearance
        defer { device.appearance = originalAppearance }
        let app = XCUIApplication()
        app.launchArguments = ["-mapOverlays", "63"]
        app.launch()
        XCTAssertTrue(app.buttons["map.settings"].waitForExistence(timeout: 15))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["place.save"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        for appearance in [XCUIDevice.Appearance.light, .dark] {
            device.appearance = appearance
            for style in ["quiet", "walking", "explore", "everyday"] {
                app.buttons["map.settings"].tap()
                let row = app.buttons["settings.style.\(style)"]
                scrollTo(row, in: app)
                row.tap()
                app.buttons["Done"].tap()
                XCTAssertTrue(app.buttons["map.settings"].waitForExistence(timeout: 5))
                XCTAssertFalse(app.staticTexts["The map couldn’t load. Check your connection and try again."].exists)
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "\(style)-\(appearance == .dark ? "dark" : "light")"
                screenshot.lifetime = .keepAlways
                add(screenshot)
            }
        }
    }

    func testMapSettingsPersist() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["map.settings"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["map.more"].exists)
        app.buttons["map.settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        for style in ["quiet", "walking", "explore", "everyday"] {
            let row = app.buttons["settings.style.\(style)"]
            scrollTo(row, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.tap()
            XCTAssertEqual(row.value as? String, "Selected")
            app.buttons["Done"].tap()
            XCTAssertTrue(app.buttons["map.settings"].waitForExistence(timeout: 5))
            app.buttons["map.settings"].tap()
            let reopenedRow = app.buttons["settings.style.\(style)"]
            scrollTo(reopenedRow, in: app)
            XCTAssertEqual(reopenedRow.value as? String, "Selected")
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Settings with Everyday selected"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let explore = app.buttons["settings.style.explore"]
        scrollTo(explore, in: app)
        explore.tap()
        app.terminate()
        app.launch()
        app.buttons["map.settings"].tap()
        let reopenedExplore = app.buttons["settings.style.explore"]
        scrollTo(reopenedExplore, in: app)
        XCTAssertEqual(reopenedExplore.value as? String, "Selected")
        let everyday = app.buttons["settings.style.everyday"]
        scrollTo(everyday, in: app)
        everyday.tap()
        let credits = app.descendants(matching: .any).matching(identifier: "OpenFreeMap").firstMatch
        for _ in 0..<5 {
            if credits.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(credits.isHittable)
        app.buttons["Done"].tap()
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, maxDrags: Int = 6) {
        let bottomLimit = app.frame.maxY - 60
        for _ in 0..<maxDrags {
            if element.exists && element.isHittable && element.frame.minY > 100 && element.frame.maxY < bottomLimit {
                return
            }
            let container = app.collectionViews.firstMatch.exists
                ? app.collectionViews.firstMatch
                : (app.tables.firstMatch.exists ? app.tables.firstMatch : app)
            let start = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            let end = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }

    // Explicitly opt in: this smoke test calls the public prototype routing service.
    func testLiveDirections() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_LIVE_ROUTING_TESTS"] == "1")
        let app = XCUIApplication()
        app.launch()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        XCTAssertFalse(app.buttons["place.directions"].exists)
        app.segmentedControls.buttons["Cycle"].tap()
        app.buttons["place.go"].tap()
        XCTAssertTrue(app.buttons["navigation.end"].waitForExistence(timeout: 10))
        let instruction = app.staticTexts["navigation.instruction"]
        XCTAssertTrue(instruction.waitForExistence(timeout: 40))
        let ready = NSPredicate(format: "label != %@ AND label != %@", "Finding your location…", "Preparing your route…")
        expectation(for: ready, evaluatedWith: instruction)
        waitForExpectations(timeout: 40)
        let navigation = XCTAttachment(screenshot: app.screenshot())
        navigation.name = "Turn-by-turn navigation"
        navigation.lifetime = .keepAlways
        add(navigation)
        let voice = app.buttons["navigation.mute"]
        let originalVoiceLabel = voice.label
        voice.tap()
        let chosenVoiceLabel = originalVoiceLabel == "Unmute" ? "Mute" : "Unmute"
        XCTAssertEqual(voice.label, chosenVoiceLabel)
        app.buttons["navigation.end"].tap()
        XCTAssertTrue(app.buttons["place.go"].waitForExistence(timeout: 5))
        app.buttons["place.go"].tap()
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        XCTAssertEqual(voice.label, chosenVoiceLabel)
        voice.tap()
        XCTAssertEqual(voice.label, originalVoiceLabel)
        app.buttons["navigation.end"].tap()
    }

    func testPinSaveAndRestore() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["map.settings"].waitForExistence(timeout: 15))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let save = app.buttons["place.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        if save.label == "Saved" { save.tap() }
        save.tap()
        app.buttons["Done"].tap()
        app.terminate()
        app.launch()
        app.buttons["map.saved"].tap()
        let pin = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "saved.place.")).firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        let savedIdentifier = pin.identifier
        pin.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertEqual(save.label, "Saved")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Saved place details"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["Done"].tap()
        app.buttons["map.saved"].tap()
        pin.swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertFalse(app.buttons[savedIdentifier].exists)
    }

    func testSavedSearchShortcut() {
        let app = XCUIApplication()
        app.launch()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let save = app.buttons["place.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        if save.label != "Saved" { save.tap() }
        app.buttons["Done"].tap()
        app.buttons["map.search"].tap()
        let clearRecents = app.buttons["Clear recent places"]
        if clearRecents.exists { clearRecents.tap() }
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "search.place.pin:")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        XCTAssertTrue(app.buttons["place.go"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.buttons["map.search"].tap()
        XCTAssertTrue(app.staticTexts["Recent"].waitForExistence(timeout: 5))
        let bookmark = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "search.save.pin:")).firstMatch
        bookmark.tap()
        XCTAssertTrue(bookmark.label.hasPrefix("Save "))
        bookmark.tap()
        XCTAssertTrue(bookmark.label.hasPrefix("Unsave "))
        bookmark.tap()
        app.buttons["search.close"].tap()
    }

    func testSearchAndEmptySavedPlaces() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["map.search"].tap()
        XCTAssertTrue(app.textFields["search.input"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("Toronto")
        XCTAssertEqual(app.textFields["search.input"].value as? String, "Toronto")
        app.buttons["search.close"].tap()
        app.buttons["map.saved"].tap()
        XCTAssertTrue(app.navigationBars["Saved places"].waitForExistence(timeout: 5))
    }
}
