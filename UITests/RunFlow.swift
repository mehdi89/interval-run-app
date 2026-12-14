import XCTest

@MainActor
final class RunFlow: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    // MARK: - Helpers

    private func launchApp(arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    @discardableResult
    private func scrollDownToElement(
        _ element: XCUIElement,
        in app: XCUIApplication,
        requireHittable: Bool = false,
        maxSwipes: Int = 6
    ) -> Bool {
        for _ in 0...maxSwipes {
            if element.exists && (!requireHittable || element.isHittable) {
                return true
            }
            app.swipeUp()
        }
        return element.exists && (!requireHittable || element.isHittable)
    }

    @discardableResult
    private func scrollUpToElement(
        _ element: XCUIElement,
        in app: XCUIApplication,
        requireHittable: Bool = false,
        maxSwipes: Int = 6
    ) -> Bool {
        for _ in 0...maxSwipes {
            if element.exists && (!requireHittable || element.isHittable) {
                return true
            }
            app.swipeDown()
        }
        return element.exists && (!requireHittable || element.isHittable)
    }

    @discardableResult
    private func toggleSwitch(
        named label: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> Bool {
        let toggle = app.switches[label].firstMatch
        if !toggle.waitForExistence(timeout: 2) {
            _ = scrollDownToElement(toggle, in: app, requireHittable: true)
        }
        XCTAssertTrue(toggle.exists, "Expected switch '\(label)' to exist", file: file, line: line)
        let before = toggle.value as? String

        if toggle.frame.width > 80 {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        } else {
            toggle.tap()
        }

        if (toggle.value as? String) == before {
            toggle.tap()
        }
        return (toggle.value as? String) != before
    }

    private func waitForNonExistence(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "exists == false")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    // MARK: - 1. Catalog Tabs & All Six Presets

    func testCatalogTabsAndAllSixPresets() {
        let app = launchApp(arguments: ["--clear-history", "--silent-cues"])

        let workoutsTab = app.tabBars.buttons["Workouts"]
        let historyTab = app.tabBars.buttons["History"]

        XCTAssertTrue(workoutsTab.waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.buttons["My Workouts"].exists)
        XCTAssertTrue(app.staticTexts["My Workouts"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(historyTab.exists)

        historyTab.tap()
        XCTAssertTrue(historyTab.isSelected)

        workoutsTab.tap()
        XCTAssertTrue(workoutsTab.isSelected)

        let presets = [
            "Norwegian 4×4",
            "Hill Repeats",
            "The 30/30",
            "Strong Kilometers",
            "Fartlek",
            "The Pyramid"
        ]
        for name in presets {
            let label = app.staticTexts[name].firstMatch
            XCTAssertTrue(
                label.waitForExistence(timeout: 2) || scrollDownToElement(label, in: app),
                "Expected preset '\(name)' to appear in Workouts catalog"
            )
        }
    }

    // MARK: - 2. Preset Configuration Preserves Original

    func testWorkoutProgressOnRowAndSetup() {
        let app = launchApp(arguments: ["--clear-history", "--seed-history", "--silent-cues", "-paceMiles", "NO"])
        let row = app.descendants(matching: .any)["preset.row.0"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let pace = "21 sec/km faster · 3 runs"
        let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", pace)).firstMatch
        XCTAssertTrue(row.label.contains(pace) || text.exists)
        row.tap()
        XCTAssertTrue(app.staticTexts["21 sec/km faster"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["editor.saveStartButton"].firstMatch.isHittable)
        XCTAssertTrue(app.staticTexts["4:22 → 4:01 /km · 3 runs"].firstMatch.exists)
    }

    func testPresetConfigurationPreservesOriginal() {
        let app = launchApp(arguments: ["--clear-history", "--silent-cues"])

        let norwegian = app.staticTexts["Norwegian 4×4"].firstMatch
        XCTAssertTrue(norwegian.waitForExistence(timeout: 10))
        norwegian.tap()

        let originalSummary = app.staticTexts["4 rounds · 25 min"].firstMatch
        XCTAssertTrue(originalSummary.waitForExistence(timeout: 5))

        XCTAssertTrue(toggleSwitch(named: "Warm-up", in: app))
        XCTAssertTrue(toggleSwitch(named: "Cooldown", in: app))

        let updatedSummary = app.staticTexts["4 rounds · 40 min"].firstMatch
        XCTAssertTrue(
            updatedSummary.waitForExistence(timeout: 2) || scrollUpToElement(updatedSummary, in: app),
            "Expected configured summary to update to '4 rounds · 40 min'"
        )

        // Navigate back to Workouts catalog and confirm the preset template was NOT mutated
        let backButton = app.navigationBars.buttons["Workouts"].exists
            ? app.navigationBars.buttons["Workouts"].firstMatch
            : app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(backButton.waitForExistence(timeout: 4))
        backButton.tap()

        XCTAssertTrue(app.tabBars.buttons["Workouts"].waitForExistence(timeout: 5))
        let catalogSummary = app.staticTexts["4 rounds · 25 min"].firstMatch
        XCTAssertTrue(
            catalogSummary.waitForExistence(timeout: 4) || scrollUpToElement(catalogSummary, in: app),
            "Expected original preset summary '4 rounds · 25 min' to remain unchanged"
        )
        XCTAssertFalse(app.staticTexts["4 rounds · 40 min"].exists)
    }

    // MARK: - 3. Create & Delete Custom Workout

    func testCreateAndDeleteCustomWorkout() {
        let app = launchApp(arguments: ["--clear-history", "--clear-plans", "--silent-cues"])

        let createButton = app.buttons["Create"].firstMatch
        XCTAssertTrue(
            createButton.waitForExistence(timeout: 10) || scrollDownToElement(createButton, in: app, requireHittable: true)
        )
        createButton.tap()

        let nameField = app.textFields.firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText("Track 400s")

        let saveButton = app.buttons["Save workout"].firstMatch
        if !saveButton.isHittable {
            nameField.typeText("\n")
        }
        XCTAssertTrue(saveButton.waitForExistence(timeout: 5))
        saveButton.tap()

        let createdRow = app.staticTexts["Track 400s"].firstMatch
        XCTAssertTrue(createdRow.waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Workouts"].isSelected)
        XCTAssertTrue(app.staticTexts["My Workouts"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Presets"].firstMatch.exists)

        // Delete the custom workout and assert it disappears cleanly
        let rowCell = app.cells.containing(.staticText, identifier: "Track 400s").firstMatch
        if rowCell.exists {
            rowCell.swipeLeft()
        } else {
            createdRow.swipeLeft()
        }
        let deleteSwipeButton = app.buttons["Delete"].firstMatch
        XCTAssertTrue(deleteSwipeButton.waitForExistence(timeout: 5), "Expected swipe Delete button to appear")
        deleteSwipeButton.tap()

        let confirmNamed = app.buttons["Delete Track 400s"].firstMatch
        XCTAssertTrue(confirmNamed.waitForExistence(timeout: 5), "Expected confirmation button 'Delete Track 400s' to appear")
        confirmNamed.tap()

        XCTAssertTrue(waitForNonExistence(createdRow, timeout: 5), "Expected deleted custom workout row to disappear")
        XCTAssertFalse(createdRow.exists)
    }

    func testSavePresetCopyReturnsToWorkouts() {
        let app = launchApp(arguments: ["--clear-plans", "--open-preset", "3", "--silent-cues"])
        let copy = app.buttons["editor.saveCopyButton"].firstMatch
        XCTAssertTrue(scrollDownToElement(copy, in: app, requireHittable: true))
        copy.tap()
        let save = app.buttons["Save workout"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(app.staticTexts["Strong Kilometers copy"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Workouts"].isSelected)
        XCTAssertTrue(scrollDownToElement(app.staticTexts["Strong Kilometers"].firstMatch, in: app))
    }

    private func liveCapture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "live-" + name
        image.lifetime = .keepAlways
        add(image)
    }

    func testDistanceGridSavesAndReopens() {
        let app = launchApp(arguments: ["--reset-store", "--open-preset", "3", "--silent-cues",
                                        "--skip-countdown", "--appearance", "dark", "-paceMiles", "NO"])
        let hard = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Run hard'")).firstMatch
        XCTAssertTrue(hard.waitForExistence(timeout: 8))
        XCTAssertTrue(hard.label.contains("1 km"))
        hard.tap()
        let chosen = app.buttons["3 km"]
        XCTAssertTrue(chosen.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["1 km"].isSelected)
        for label in ["100 m", "200 m", "400 m", "800 m", "1 km", "2 km", "3 km", "5 km"] {
            let button = app.buttons[label]
            XCTAssertTrue(button.isHittable, label)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        chosen.tap()
        XCTAssertTrue(chosen.isSelected)
        XCTAssertTrue(toggleSwitch(named: "Pace", in: app))
        liveCapture("picker")
        app.buttons["Done"].tap()
        XCTAssertTrue(hard.label.contains("3 km"))
        let copy = app.buttons["editor.saveCopyButton"]
        XCTAssertTrue(scrollDownToElement(copy, in: app, requireHittable: true))
        copy.tap()
        let save = app.buttons["Save workout"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let row = app.staticTexts["Strong Kilometers copy"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(hard.waitForExistence(timeout: 5))
        XCTAssertTrue(hard.label.contains("3 km"))
        hard.tap()
        XCTAssertTrue(chosen.waitForExistence(timeout: 4))
        XCTAssertTrue(chosen.isSelected)
        app.buttons["Done"].tap()
        app.buttons["Start run"].tap()
        let target = app.staticTexts["Target 5:30 /km"]
        XCTAssertTrue(target.waitForExistence(timeout: 6))
        let pace = app.descendants(matching: .any)["live.currentPace"].firstMatch
        let chart = app.descendants(matching: .any)["live.paceChart"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH 'Last '"), object: chart)
        XCTAssertEqual(XCTWaiter().wait(for: [ready], timeout: 6), .completed)
        app.buttons["Pause"].tap()
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 4))
        XCTAssertTrue(target.isHittable && pace.isHittable && chart.isHittable)
        XCTAssertTrue((pace.value as? String)?.contains(":") == true)
        XCTAssertNotEqual(pace.value as? String, "5:30")
        liveCapture("custom")
    }

    func testLiveDistancePaceProgressionAndPause() {
        let app = launchApp(arguments: ["--reset-store", "--auto-start", "3", "--pause-after-start",
                                        "--silent-cues", "--skip-countdown", "--speed", "3", "-paceMiles", "NO"])
        let dial = app.staticTexts["live.dialValue"]
        XCTAssertTrue(dial.waitForExistence(timeout: 8))
        XCTAssertEqual(dial.value as? String, "1 kilometer")
        liveCapture("kilometer")
        app.buttons["Resume"].tap()
        let chart = app.descendants(matching: .any)["live.paceChart"].firstMatch
        let pace = app.descendants(matching: .any)["live.currentPace"].firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 5))
        let samples = NSPredicate(format: "value BEGINSWITH 'Last '")
        let ready = XCTNSPredicateExpectation(predicate: samples, object: chart)
        XCTAssertEqual(XCTWaiter().wait(for: [ready], timeout: 6), .completed)
        XCTAssertTrue(pace.isHittable && chart.isHittable)
        XCTAssertTrue((pace.value as? String)?.contains(":") == true)
        let earlier = chart.value as? String
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", earlier ?? ""), object: chart)
        XCTAssertEqual(XCTWaiter().wait(for: [moved], timeout: 4), .completed)
        liveCapture("distance")
        app.buttons["Pause"].tap()
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 4))
        let frozen = chart.value as? String
        liveCapture("paused")
        XCTAssertEqual(chart.value as? String, frozen)
        XCTAssertTrue(pace.label.contains("Last pace"))
    }

    func testTimedLivePaceEncouragement() {
        let app = launchApp(arguments: ["--reset-store", "--auto-start", "1", "--simulate-easing",
                                        "--silent-cues", "--skip-countdown", "--speed", "2", "-paceMiles", "NO"])
        let chart = app.descendants(matching: .any)["live.paceChart"].firstMatch
        let pace = app.descendants(matching: .any)["live.currentPace"].firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Pause"].isHittable && app.buttons["Skip"].isHittable)
        XCTAssertTrue(pace.isHittable && chart.isHittable)
        let nudge = app.staticTexts["live.paceNudge"]
        XCTAssertFalse(nudge.exists)
        XCTAssertTrue(nudge.waitForExistence(timeout: 17))
        liveCapture("timed")
        app.buttons["Pause"].tap()
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 4))
        XCTAssertFalse(nudge.exists)
    }

    func testLivePaceAtLargestTextSizeInMiles() {
        let app = launchApp(arguments: ["--reset-store", "--auto-start", "0", "--silent-cues",
                                        "--skip-countdown", "--speed", "2", "-paceMiles", "YES",
                                        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let chart = app.descendants(matching: .any)["live.paceChart"].firstMatch
        let value = app.descendants(matching: .any)["live.currentPace"].firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 8))
        XCTAssertTrue(value.label.contains("per mile"))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS 'per mile'"), object: chart)
        XCTAssertEqual(XCTWaiter().wait(for: [ready], timeout: 6), .completed)
        XCTAssertTrue(value.isHittable && chart.isHittable)
        XCTAssertTrue(app.buttons["Pause"].isHittable && app.buttons["Skip"].isHittable)
        liveCapture("large-text")
        app.buttons["Pause"].tap()
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Finish"].isHittable)
        liveCapture("large-paused")
    }

    // MARK: - 4. Simulated Workout Pause, Skip & Finish

    func testSimulatedWorkoutPauseSkipAndFinish() {
        let app = launchApp(arguments: [
            "--clear-history",
            "--silent-cues",
            "--skip-countdown",
            "--speed", "10"
        ])

        let workoutRow = app.staticTexts["Norwegian 4×4"].firstMatch
        XCTAssertTrue(
            workoutRow.waitForExistence(timeout: 10) || scrollDownToElement(workoutRow, in: app, requireHittable: true)
        )
        workoutRow.tap()

        let startButton = app.buttons["Start run"].firstMatch
        XCTAssertTrue(startButton.waitForExistence(timeout: 5))
        startButton.tap()

        let pauseButton = app.buttons["Pause"].firstMatch
        let skipButton = app.buttons["Skip"].firstMatch
        XCTAssertTrue(pauseButton.waitForExistence(timeout: 8))
        XCTAssertTrue(skipButton.waitForExistence(timeout: 5))

        // Pause -> PAUSED badge, Resume & Finish appear
        pauseButton.tap()
        let pausedBadge = app.staticTexts["live.pausedBadge"].firstMatch
        let resumeButton = app.buttons["Resume"].firstMatch
        let finishButton = app.buttons["Finish"].firstMatch
        XCTAssertTrue(pausedBadge.waitForExistence(timeout: 5))
        XCTAssertTrue(resumeButton.waitForExistence(timeout: 5))
        XCTAssertTrue(finishButton.waitForExistence(timeout: 5))

        // Resume -> Skip -> Pause -> Finish -> Confirm
        resumeButton.tap()
        XCTAssertTrue(skipButton.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForNonExistence(pausedBadge, timeout: 3))
        skipButton.tap()

        XCTAssertTrue(pauseButton.waitForExistence(timeout: 5))
        pauseButton.tap()
        XCTAssertTrue(pausedBadge.waitForExistence(timeout: 5))

        XCTAssertTrue(finishButton.waitForExistence(timeout: 5))
        finishButton.tap()

        let confirmFinish = app.alerts.buttons["Finish run"].firstMatch
        XCTAssertTrue(confirmFinish.waitForExistence(timeout: 5))
        confirmFinish.tap()

        // Summary screen shows "Run ended" -> Done -> Verify saved in History
        let summaryTitle = app.staticTexts["summary.title"].firstMatch
        XCTAssertTrue(summaryTitle.waitForExistence(timeout: 8))
        XCTAssertEqual(summaryTitle.label, "Run ended")

        let doneButton = app.buttons["Done"].firstMatch
        XCTAssertTrue(doneButton.waitForExistence(timeout: 5))
        doneButton.tap()

        let historyTab = app.tabBars.buttons["History"]
        if !historyTab.waitForExistence(timeout: 2) {
            let backButton = app.navigationBars.buttons["Workouts"].exists
                ? app.navigationBars.buttons["Workouts"].firstMatch
                : app.navigationBars.buttons.element(boundBy: 0)
            if backButton.waitForExistence(timeout: 3) {
                backButton.tap()
            }
        }
        XCTAssertTrue(historyTab.waitForExistence(timeout: 5))
        historyTab.tap()

        XCTAssertTrue(app.staticTexts["Norwegian 4×4"].firstMatch.waitForExistence(timeout: 5))
    }

    // MARK: - 5. History Trend & Comparison With Seeded Runs

    func testHistoryTrendAndComparisonWithSeededRuns() {
        let app = launchApp(arguments: [
            "--clear-history",
            "--seed-history",
            "--silent-cues"
        ])

        let historyTab = app.tabBars.buttons["History"]
        XCTAssertTrue(historyTab.waitForExistence(timeout: 10))
        historyTab.tap()

        let allRuns = app.buttons["history.allRuns"]
        XCTAssertTrue(allRuns.waitForExistence(timeout: 5))
        allRuns.tap()
        let trendLabel = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS[c] %@", "faster"))
            .firstMatch
        XCTAssertTrue(trendLabel.waitForExistence(timeout: 5))
        let filter = app.segmentedControls["history.progressFilter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 3))
        filter.buttons["Easy pace"].tap()
        XCTAssertTrue(filter.buttons["Easy pace"].isSelected)
        filter.buttons["Hard pace"].tap()

        let norwegianText = app.staticTexts["Norwegian 4×4"].firstMatch
        XCTAssertTrue(norwegianText.waitForExistence(timeout: 5))

        let norwegianRowButton = app.buttons
            .matching(NSPredicate(format: "label CONTAINS %@", "Norwegian 4×4"))
            .firstMatch
        if norwegianRowButton.exists && norwegianRowButton.isHittable {
            norwegianRowButton.tap()
        } else {
            norwegianText.tap()
        }

        let doneButton = app.buttons["Done"].firstMatch
        XCTAssertTrue(doneButton.waitForExistence(timeout: 5))

        let hardIntervals = app.staticTexts["All intervals"].firstMatch
        XCTAssertTrue(
            hardIntervals.waitForExistence(timeout: 2) || scrollDownToElement(hardIntervals, in: app),
            "Expected full breakdown in Summary"
        )

        let sameSetup = app.staticTexts["Same setup"].firstMatch
        XCTAssertTrue(
            sameSetup.waitForExistence(timeout: 2) || scrollDownToElement(sameSetup, in: app),
            "Expected 'Same setup' comparison in Summary"
        )

        doneButton.tap()

        // Verify dismissing Summary keeps the user on the History tab
        XCTAssertTrue(historyTab.waitForExistence(timeout: 5))
        XCTAssertTrue(historyTab.isSelected)
    }

    func testPyramidFirstScreenShowsFinishAndRecovery() {
        let app = launchApp(arguments: ["--clear-history", "--seed-history", "--open-summary",
                                        "--summary-preset", "5", "--silent-cues", "-paceMiles", "NO"])
        let finish = app.staticTexts["Strong finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 6))
        XCTAssertTrue(finish.isHittable)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "44 sec/km")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["summary.easyRecovery"].isHittable)
    }

    func testMixedRecoveriesAppearTogether() {
        let app = launchApp(arguments: ["--clear-history", "--open-summary", "--summary-preset", "mixed",
                                        "--silent-cues", "-paceMiles", "NO"])
        XCTAssertTrue(app.staticTexts["summary.easyRecovery"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["summary.walkRecovery"].isHittable)
        for reading in ["Hard run pace, 5:00", "Easy jog pace, 8:00", "Walk pace, 12:30"] {
            let tile = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", reading)).firstMatch
            XCTAssertTrue(tile.exists && tile.isHittable, "Missing pace tile for \(reading)")
        }
    }

    func testWalkRecoveryOnFirstScreen() {
        let app = launchApp(arguments: ["--clear-history", "--seed-history", "--open-summary",
                                        "--summary-preset", "3", "--silent-cues", "-paceMiles", "NO"])
        let recovery = app.staticTexts["summary.walkRecovery"]
        XCTAssertTrue(recovery.waitForExistence(timeout: 6))
        XCTAssertTrue(recovery.isHittable)
        XCTAssertTrue(recovery.label.contains("Walks"))
        XCTAssertTrue(recovery.label.contains("bpm"))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Walk pace, 12:30")).firstMatch.exists)
        XCTAssertTrue(app.segmentedControls["summary.paceFilter"].buttons["Walk"].exists)
    }

    func testPyramidReportSelectionAndFilters() {
        let app = launchApp(arguments: ["--clear-history", "--seed-history", "--open-summary",
                                        "--summary-preset", "5", "--summary-scroll", "progression",
                                        "--silent-cues", "-paceMiles", "NO"])
        let pace = app.segmentedControls["summary.paceFilter"]
        let windows = app.staticTexts["summary.windows"]
        XCTAssertTrue(windows.waitForExistence(timeout: 6))
        XCTAssertTrue(pace.isHittable)
        pace.buttons["Easy"].tap()
        XCTAssertTrue(pace.buttons["Easy"].isSelected)
        XCTAssertTrue(windows.label.contains("Easy 1"), windows.label)
        // A full swipe can skip the entire selection panel on a short screen.
        func reveal(_ element: XCUIElement) {
            for _ in 0..<10 {
                if element.exists, element.isHittable, element.frame.maxY < app.frame.height - 110 { return }
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.72))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.39))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
            }
            XCTFail("Could not reveal \(element.debugDescription)")
        }
        let next = app.buttons["summary.nextInterval"]
        reveal(next)
        next.tap()
        XCTAssertTrue(windows.label.contains("Easy 2"), windows.label)
        reveal(app.staticTexts["Interval performance"])
        reveal(app.staticTexts["Did you slow down?"])
        reveal(app.staticTexts["Heart rate recovery"])
        let table = app.segmentedControls["summary.intervalFilter"]
        reveal(table)
        table.buttons["Easy"].tap()
        let easy = app.descendants(matching: .any)["summary.split.1"]
        let hard = app.descendants(matching: .any)["summary.split.0"]
        XCTAssertTrue(easy.waitForExistence(timeout: 3))
        XCTAssertFalse(hard.exists)
        table.buttons["Hard"].tap()
        XCTAssertTrue(hard.waitForExistence(timeout: 3))
        XCTAssertFalse(easy.exists)
        XCTAssertFalse(app.buttons["Upload privately to Strava"].exists)
    }

    // MARK: - 6. Coaching Settings Sheet

    func testCoachingSettingsSheet() {
        let app = launchApp(arguments: ["--clear-history", "--silent-cues"])

        let settingsButton = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10))
        settingsButton.tap()

        let sheetTitle = app.navigationBars["Settings"].firstMatch
        XCTAssertTrue(sheetTitle.waitForExistence(timeout: 5))

        XCTAssertTrue(app.switches["Voice cues"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.switches["Interval tones"].firstMatch.exists)
        XCTAssertTrue(app.switches["Haptics"].firstMatch.exists)

        // Toggle Voice cues off, then restore back on so simulator UserDefaults stay clean
        XCTAssertTrue(toggleSwitch(named: "Voice cues", in: app))
        XCTAssertTrue(toggleSwitch(named: "Voice cues", in: app))

        let units = app.segmentedControls["settings.units"]
        let kilometres = units.buttons["Kilometres (km)"]
        let miles = units.buttons["Miles (mi)"]
        XCTAssertTrue(kilometres.waitForExistence(timeout: 2))
        let originalMiles = miles.isSelected
        miles.tap()
        XCTAssertTrue(miles.isSelected)

        let doneButton = app.buttons["Done"].firstMatch
        XCTAssertTrue(doneButton.waitForExistence(timeout: 4))
        doneButton.tap()

        XCTAssertTrue(waitForNonExistence(sheetTitle, timeout: 5))
        let distance = 3.11.formatted(.number.precision(.fractionLength(2)))
        XCTAssertTrue(scrollDownToElement(app.staticTexts["5 rounds · \(distance) mi + 4 min"].firstMatch, in: app))

        settingsButton.tap()
        XCTAssertTrue(miles.waitForExistence(timeout: 3))
        XCTAssertTrue(miles.isSelected)
        kilometres.tap()
        XCTAssertTrue(kilometres.isSelected)
        doneButton.tap()
        XCTAssertTrue(app.staticTexts["5 rounds · 5 km + 4 min"].firstMatch.waitForExistence(timeout: 3))
        if originalMiles {
            settingsButton.tap()
            miles.tap()
            doneButton.tap()
        }
    }
}
