import XCTest

@MainActor final class OverviewFlow: XCTestCase {
    private func launch(_ args: String...) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--reset-store", "--silent-cues", "--skip-countdown", "-paceMiles", "NO"] + args
        app.launch()
        return app
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "overview-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testTotalsPeriodsGoalAndRecentReport() {
        let app = launch("--training-example", "--appearance", "dark")
        app.tabBars.buttons["History"].tap()
        let distance = app.staticTexts["history.distance"]
        XCTAssertTrue(distance.waitForExistence(timeout: 5))
        XCTAssertEqual(distance.label, "21.60 km")
        XCTAssertTrue(app.staticTexts["2:40:00"].exists)
        XCTAssertTrue(app.staticTexts["7:24"].exists)
        let goal = app.buttons["history.goal"]
        XCTAssertTrue(goal.label.contains("10 km") && goal.label.contains("6.80 km"))
        capture("history")
        let picker = app.segmentedControls["history.period"]
        picker.buttons["7 days"].tap()
        XCTAssertEqual(distance.label, "5.20 km")
        XCTAssertTrue(app.staticTexts["40:00"].exists)
        XCTAssertTrue(app.staticTexts["7:42"].exists)
        XCTAssertTrue(goal.label.contains("6.80 km"))
        capture("days")
        picker.buttons["12 months"].tap()
        XCTAssertEqual(distance.label, "21.60 km")
        capture("months")
        goal.tap()
        XCTAssertTrue(app.navigationBars["My plan"].waitForExistence(timeout: 5))
        app.navigationBars["My plan"].buttons.firstMatch.tap()
        app.swipeUp()
        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'history.recent.'")).firstMatch
        XCTAssertTrue(recent.isHittable)
        recent.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Distance' AND label CONTAINS '5.20 km'"))
            .firstMatch.waitForExistence(timeout: 4))
        capture("recent")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["history.allRuns"].waitForExistence(timeout: 4))
    }

    func testEmptyOverviewCanSetGoal() {
        let app = launch("--open-tab", "2", "--appearance", "light")
        XCTAssertTrue(app.buttons["history.setGoal"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No runs yet"].exists)
        XCTAssertFalse(app.buttons["history.allRuns"].exists)
        capture("empty")
        app.buttons["history.setGoal"].tap()
        XCTAssertTrue(app.buttons["goal.target.2"].waitForExistence(timeout: 4))
    }

    func testAllRunsFilterAndRemove() {
        let app = launch("--open-tab", "2", "--seed-history", "--appearance", "light")
        let all = app.buttons["history.allRuns"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        capture("light")
        all.tap()
        let filter = app.buttons["history.filterMenu"]
        XCTAssertTrue(filter.waitForExistence(timeout: 4))
        capture("all")
        filter.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Strong Kilometers'")).firstMatch.tap()
        let first = app.buttons["history.row.0"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.label.contains("Strong Kilometers"))
        XCTAssertFalse(app.staticTexts["Norwegian 4×4"].exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'history.row.'")).count, 1)
        first.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        app.buttons["Delete run"].firstMatch.tap()
        XCTAssertTrue(app.buttons["history.filterMenu"].exists)
        // SwiftUI materializes only visible rows on compact phones.
        XCTAssertTrue(app.staticTexts["Norwegian 4×4"].firstMatch.exists)
        let fourth = app.buttons["history.row.3"].firstMatch
        if !fourth.isHittable { app.swipeUp() }
        XCTAssertTrue(fourth.waitForExistence(timeout: 4))
        XCTAssertTrue(fourth.label.contains("Norwegian 4×4"))
        XCTAssertFalse(app.buttons["history.row.4"].exists)
        filter.tap()
        XCTAssertTrue(app.buttons["All workouts"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Strong Kilometers'")).firstMatch.exists)
    }

    func testTimedChartsMovePauseAndReturn() {
        let app = launch("--auto-start", "0", "--speed", "2", "--advance-seconds", "430", "--advance-meters", "1500")
        let show = app.buttons["live.showCharts"]
        XCTAssertTrue(show.waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["live.paceChart"].firstMatch.isHittable)
        capture("dial")
        show.tap()
        let back = app.buttons["live.backToDial"]
        XCTAssertTrue(back.waitForExistence(timeout: 4))
        let heart = app.descendants(matching: .any)["live.pulseTrend"].firstMatch
        let comparison = app.descendants(matching: .any)["live.comparison"].firstMatch
        let time = app.descendants(matching: .any)["live.effortTime"].firstMatch
        XCTAssertTrue(heart.isHittable && comparison.isHittable)
        XCTAssertTrue(comparison.label.contains("Last 4:00"))
        let changing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'bpm' AND label != %@", heart.label), object: heart)
        XCTAssertEqual(XCTWaiter().wait(for: [changing], timeout: 6), .completed)
        XCTAssertTrue(app.buttons["Pause"].isHittable && app.buttons["Skip"].isHittable)
        capture("timed")
        if !time.isHittable { app.swipeUp() }
        XCTAssertTrue(time.isHittable && time.label.contains("Easy jog"))
        app.buttons["Pause"].tap()
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 4))
        let frozen = time.label
        capture("paused")
        XCTAssertTrue(app.buttons["Finish"].isHittable)
        XCTAssertEqual(time.label, frozen)
        app.buttons["Resume"].tap()
        back.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["live.dialValue"].isHittable)
    }

    func testDistanceChartsScrollWithoutHeartSensor() {
        let app = launch("--auto-start", "3", "--speed", "3", "--fault", "noHeartRate")
        XCTAssertTrue(app.buttons["live.showCharts"].waitForExistence(timeout: 8))
        app.swipeUp()
        XCTAssertTrue(app.buttons["live.backToDial"].waitForExistence(timeout: 4))
        let heart = app.descendants(matching: .any)["live.pulseTrend"].firstMatch
        let time = app.descendants(matching: .any)["live.effortTime"].firstMatch
        XCTAssertTrue(heart.isHittable && heart.label.contains("No reading"))
        XCTAssertTrue(time.isHittable)
        let changing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", time.label), object: time)
        XCTAssertEqual(XCTWaiter().wait(for: [changing], timeout: 4), .completed)
        capture("distance")
        app.buttons["Skip"].tap()
        XCTAssertTrue(app.buttons["live.backToDial"].label.contains("Walk"))
        XCTAssertTrue(app.buttons["Pause"].isHittable)
    }

    func testLargeChartsAndOverview() {
        let large = "UICTContentSizeCategoryAccessibilityXXXL"
        var app = launch("--training-example", "--open-tab", "2", "-UIPreferredContentSizeCategoryName", large)
        XCTAssertTrue(app.staticTexts["history.distance"].waitForExistence(timeout: 5))
        capture("largeHistory")
        XCTAssertTrue(app.buttons["history.allRuns"].isHittable)
        app = launch("--auto-start", "3", "--speed", "2", "-UIPreferredContentSizeCategoryName", large)
        let charts = app.buttons["live.showCharts"]
        XCTAssertTrue(charts.waitForExistence(timeout: 6))
        let viewport = app.scrollViews.firstMatch
        let start = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.88))
        let end = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.14))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
        capture("largeMetrics")
        XCTAssertTrue(charts.isHittable)
        charts.tap()
        XCTAssertTrue(app.buttons["live.backToDial"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["live.comparison"].firstMatch.isHittable)
        capture("largeLive")
        app.swipeUp()
        XCTAssertTrue(app.buttons["Pause"].isHittable && app.buttons["Skip"].isHittable)
        capture("largeScrolled")
    }
}
