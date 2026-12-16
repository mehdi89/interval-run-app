import XCTest

@MainActor final class DashboardFlow: XCTestCase {
    private func dashboard(_ appearance: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--reset-store", "--silent-cues", "--training-example", "--skip-countdown",
                               "--appearance", appearance, "-paceMiles", "NO"]
        app.launch()
        tap("home.plan", app)
        XCTAssertTrue(app.navigationBars["My plan"].waitForExistence(timeout: 5))
        return app
    }

    private func tap(_ name: String, _ app: XCUIApplication,
                     file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[name].firstMatch
        if !button.waitForExistence(timeout: 5) || !button.isHittable {
            app.swipeUp()
            XCTAssertTrue(button.waitForExistence(timeout: 3), "Missing \(name)", file: file, line: line)
        }
        button.tap()
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "dashboard-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testOutlookRoutineAndManualAdjustment() {
        let app = dashboard("light")
        capture("overview")
        tap("plan.outlook", app)
        XCTAssertTrue(app.navigationBars["Goal outlook"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Distance checks"].waitForExistence(timeout: 3))
        capture("outlook")
        app.navigationBars["Goal outlook"].buttons.firstMatch.tap()

        tap("plan.routine", app)
        let automatic = app.switches["routine.automatic"].firstMatch
        XCTAssertTrue(automatic.waitForExistence(timeout: 4))
        let prior = automatic.value as? String
        automatic.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        capture("routine")
        tap("routine.save", app)
        tap("plan.routine", app)
        XCTAssertTrue(automatic.waitForExistence(timeout: 4))
        XCTAssertNotEqual(automatic.value as? String, prior)
        app.navigationBars["Routine"].buttons.firstMatch.tap()

        tap("plan.session", app)
        tap("session.length.20", app)
        capture("adjust")
        tap("session.save", app)
        XCTAssertTrue(app.staticTexts["20 min"].firstMatch.waitForExistence(timeout: 4))
        tap("plan.undo", app)
        XCTAssertTrue(app.staticTexts["25 min"].firstMatch.waitForExistence(timeout: 4))
    }

    func testMissedSessionUndoAndQuickStart() {
        let app = dashboard("dark")
        tap("plan.missed", app)
        XCTAssertTrue(app.buttons["plan.undo"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["plan.missed"].exists)
        capture("missed")
        tap("plan.undo", app)
        XCTAssertTrue(app.buttons["plan.missed"].waitForExistence(timeout: 4))
        tap("plan.start", app)
        tap("Pause", app)
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 4))
    }

    func testDatedGoalMovesAndReschedulesReminders() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--reset-store", "--silent-cues", "--race-example", "--appearance", "dark", "-paceMiles", "NO"]
        app.launch()
        tap("home.plan", app)
        XCTAssertTrue(app.navigationBars["My plan"].waitForExistence(timeout: 5))
        capture("dated")
        tap("plan.missed", app)
        XCTAssertTrue(app.buttons["plan.undo"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["plan.missed"].exists)
        capture("rebooked")
        tap("plan.routine", app)
        let toggle = app.switches["routine.reminders"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let settings = app.buttons["Open Settings"].firstMatch
        if settings.exists { throw XCTSkip("Notification access denied on this simulator") }
        tap("routine.save", app)
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        tap("plan.routine", app)
        let queue = app.staticTexts["routine.queue"].firstMatch
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(Int(queue.label.split(separator: " ").first ?? "") ?? 0, 0)
        capture("queued")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        tap("routine.save", app)
        tap("plan.routine", app)
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertEqual(queue.label, "No reminders scheduled")
        app.navigationBars["Routine"].buttons.firstMatch.tap()
        tap("plan.calendar", app)
        XCTAssertTrue(app.buttons["race.week.1"].waitForExistence(timeout: 4))
        capture("calendar")
        #endif
    }
}
