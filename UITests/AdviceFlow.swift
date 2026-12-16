import XCTest

@MainActor final class AdviceFlow: XCTestCase {
    func testFourTopicsEditableQuestionAndPrivatePreview() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--reset-store", "--training-example", "--silent-cues", "--appearance", "light"]
        app.launch()
        app.tabBars.buttons["History"].firstMatch.tap()
        let link = app.buttons["history.advice"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 8))
        if !link.isHittable { app.swipeUp() }
        link.tap()
        for id in ["analysis", "workout", "plan", "goal"] {
            XCTAssertTrue(app.buttons["advice.\(id)"].waitForExistence(timeout: 4))
        }
        capture("topics")
        app.buttons["advice.analysis"].tap()
        XCTAssertTrue(app.buttons["advice.copy"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.descendants(matching: .any)["advice.question"].firstMatch.exists)
        capture("analysis")
        app.buttons["advice.review"].tap()
        XCTAssertTrue(app.navigationBars["Review advice"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["advice.copyReview"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "interval-run.training")).firstMatch.exists)
        capture("review")
    }

    func testGoalReplyFollowUpAndExplicitConfirmation() {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--reset-store", "--race-example", "--offline-goal-reply", "--silent-cues",
                               "--appearance", "light", "-paceMiles", "NO"]
        app.launch()
        func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing \(id)", file: file, line: line)
            if !button.isHittable { app.swipeUp() }
            button.tap()
        }
        tap("home.plan")
        tap("plan.advice")
        tap("advice.goal")
        XCTAssertTrue(app.buttons["advice.copy"].waitForExistence(timeout: 5))
        capture("goal")
        tap("advice.copy")
        XCTAssertTrue(app.staticTexts["Bring back the reply"].waitForExistence(timeout: 4))
        capture("return")
        tap("advice.paste")
        XCTAssertTrue(app.buttons["advice.apply"].waitForExistence(timeout: 5))
        capture("changes")
        tap("advice.followup")
        tap("advice.copy")
        tap("advice.paste")
        tap("advice.apply")
        XCTAssertTrue(app.alerts["Change your goal?"].waitForExistence(timeout: 4))
        capture("confirm")
        tap("Keep current goal")
        XCTAssertTrue(app.buttons["advice.apply"].waitForExistence(timeout: 4))
        tap("advice.apply")
        tap("Change & lock goal")
        XCTAssertTrue(app.staticTexts["Saved to My plan"].waitForExistence(timeout: 5))
        #endif
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "coach-advice-\(name)"
        image.lifetime = .keepAlways
        add(image)
    }
}
