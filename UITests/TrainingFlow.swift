import XCTest

@MainActor final class TrainingFlow: XCTestCase {
    private func launch(_ flags: String...) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--reset-store", "--silent-cues", "--appearance", "dark", "-paceMiles", "NO"] + flags
        app.launch()
        return app
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "training-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func tap(_ app: XCUIApplication, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[label].firstMatch
        if !button.waitForExistence(timeout: 3) || !button.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing \(label)", file: file, line: line)
        button.tap()
    }

    func testPrivacyPolicyAccessibleFromSettings() {
        let app = launch()
        tap(app, "home.settingsButton")
        let policy = app.descendants(matching: .any)["settings.privacy"].firstMatch
        for _ in 0..<4 where !policy.isHittable { app.swipeUp() }
        XCTAssertTrue(policy.isHittable)
        XCTAssertEqual(policy.label, "Privacy policy")
    }

    func testGoalOnboardingAndAcceptedWeek() {
        let app = launch("--show-goals", "--skip-countdown")
        XCTAssertTrue(app.buttons["goal.skip"].waitForExistence(timeout: 8))
        capture("goal")
        tap(app, "goal.target.2")
        tap(app, "goal.continue")
        XCTAssertTrue(app.staticTexts["When can you run?"].waitForExistence(timeout: 3))
        capture("profile")
        tap(app, "goal.continue")
        XCTAssertTrue(app.buttons["goal.estimate"].waitForExistence(timeout: 3))
        tap(app, "goal.estimate")
        capture("baseline")
        tap(app, "goal.continue")
        XCTAssertTrue(app.staticTexts["21.1 km goal"].waitForExistence(timeout: 4))
        capture("first-week")
        tap(app, "goal.continue")
        XCTAssertTrue(app.buttons["home.plan"].waitForExistence(timeout: 5))
        tap(app, "home.plan")
        XCTAssertTrue(app.navigationBars["My plan"].waitForExistence(timeout: 4))
        capture("accepted")
        app.navigationBars["My plan"].buttons.firstMatch.tap()
        tap(app, "home.featuredCard")
        tap(app, "Pause")
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 4))
    }

    func testStartFromSettingsShowsLiveControls() {
        let app = launch("--training-example", "--skip-countdown")
        tap(app, "home.settingsButton")
        tap(app, "settings.plan")
        tap(app, "plan.session")
        tap(app, "View workout")
        tap(app, "editor.saveStartButton")
        tap(app, "Pause")
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 4))
    }

    func testSkipBuildAndSaveTrainerSchedule() {
        let app = launch("--show-goals")
        tap(app, "goal.skip")
        tap(app, "home.files")
        XCTAssertTrue(app.navigationBars["Training files"].waitForExistence(timeout: 5))
        capture("files")
        tap(app, "files.build")
        let name = app.textFields["builder.title"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        name.tap()
        name.typeText("Interval club")
        tap(app, "builder.add")
        tap(app, "builder.preview")
        XCTAssertTrue(app.buttons["files.save"].waitForExistence(timeout: 4))
        capture("template")
        tap(app, "files.save")
        XCTAssertTrue(app.staticTexts["Saved to My Workouts"].firstMatch.waitForExistence(timeout: 4))
    }

    func testProgressReviewAndUndo() {
        let app = launch("--training-example")
        XCTAssertTrue(app.buttons["home.plan"].waitForExistence(timeout: 8))
        capture("home")
        tap(app, "home.plan")
        XCTAssertTrue(app.buttons["plan.review"].waitForExistence(timeout: 4))
        capture("plan")
        tap(app, "plan.review")
        XCTAssertTrue(app.buttons["plan.apply"].waitForExistence(timeout: 4))
        capture("review")
        tap(app, "plan.apply")
        tap(app, "plan.undo")
        XCTAssertTrue(app.buttons["plan.review"].waitForExistence(timeout: 3))
    }

    func testAdviceAndBackupEntry() {
        let app = launch("--training-example")
        tap(app, "home.settingsButton")
        tap(app, "settings.data")
        XCTAssertTrue(app.buttons["data.backup"].waitForExistence(timeout: 5))
        capture("data")
        tap(app, "data.backup")
        XCTAssertTrue(app.secureTextFields["backup.pass"].waitForExistence(timeout: 4))
        capture("backup")
        app.terminate()
        app.launch()
        app.tabBars.buttons["History"].firstMatch.tap()
        XCTAssertTrue(app.buttons["history.goal"].firstMatch.waitForExistence(timeout: 5))
        capture("history")
        tap(app, "history.advice")
        XCTAssertTrue(app.buttons["advice.review"].waitForExistence(timeout: 3))
        capture("advice")
        tap(app, "advice.review")
        XCTAssertTrue(app.navigationBars["Review advice"].waitForExistence(timeout: 4))
        capture("prompt")
    }
}
