import AVFoundation
import Foundation
import RunCore
import SwiftData
import SwiftUI
import XCTest
@testable import IntervalRun

@MainActor
final class IntervalRunTests: XCTestCase {
    private var clocks: [MockClock] = []
    private var trackers: [MockTracker] = []
    private var tempDirectories: [URL] = []

    override func setUp() async throws {
        try await super.setUp()
        UserDefaults.standard.removeObject(forKey: "voice")
        UserDefaults.standard.removeObject(forKey: "tones")
        UserDefaults.standard.removeObject(forKey: "haptics")
    }

    override func tearDown() async throws {
        for tracker in trackers {
            tracker.cancelPendingAuthorize()
        }
        for clock in clocks {
            clock.cancelAll()
        }
        trackers.removeAll()
        clocks.removeAll()

        for url in tempDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        tempDirectories.removeAll()

        UserDefaults.standard.removeObject(forKey: "voice")
        UserDefaults.standard.removeObject(forKey: "tones")
        UserDefaults.standard.removeObject(forKey: "haptics")
        try await super.tearDown()
    }

    // MARK: - Test Harness Helpers

    private struct Fixture {
        let coach: Coach
        let tracker: MockTracker
        let cues: MockCues
        let sync: MockSync
        let clock: MockClock
    }

    private func makeFixture(
        storeDirectory: URL? = nil,
        useInMemoryStore: Bool = true
    ) -> Fixture {
        let tracker = MockTracker()
        let cues = MockCues()
        let sync = MockSync()
        let clock = MockClock()
        trackers.append(tracker)
        clocks.append(clock)
        let coach = Coach(
            tracker: tracker,
            audio: cues,
            sync: sync,
            clock: clock,
            storeDirectory: storeDirectory,
            useInMemoryStore: storeDirectory == nil ? useInMemoryStore : false
        )
        return Fixture(coach: coach, tracker: tracker, cues: cues, sync: sync, clock: clock)
    }

    private func makeTempStoreDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("IntervalRunTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }

    @discardableResult
    private func waitUntil(
        timeoutSeconds: Double = 2.0,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeoutSeconds))
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            await Task.yield()
            if !condition() {
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        return true
    }

    private func stepClock(
        _ fixture: Fixture,
        by duration: Duration,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let ready = await waitUntil { fixture.clock.hasWaiter }
        XCTAssertTrue(ready, "Expected Coach to be waiting on RunClock.sleep", file: file, line: line)
        let previousSleeps = fixture.clock.totalSleepsStarted
        fixture.clock.advanceAndResumeNext(by: duration)
        let settled = await waitUntil {
            fixture.clock.totalSleepsStarted > previousSleeps
                || fixture.coach.engine == nil
                || fixture.coach.paused
        }
        XCTAssertTrue(settled, "Expected Coach tick/step to settle", file: file, line: line)
    }

    private func startAndCompleteCountdown(
        _ fixture: Fixture,
        plan: Plan,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        fixture.coach.start(plan)
        for expected in [3, 2, 1] {
            let waiting = await waitUntil { fixture.clock.hasWaiter }
            XCTAssertTrue(waiting, "Expected countdown waiter for \(expected)", file: file, line: line)
            XCTAssertEqual(fixture.coach.countdown, expected, file: file, line: line)
            await stepClock(fixture, by: .seconds(1), file: file, line: line)
        }
        XCTAssertNil(fixture.coach.countdown, file: file, line: line)
        XCTAssertFalse(fixture.coach.starting, file: file, line: line)
        XCTAssertNotNil(fixture.coach.engine, file: file, line: line)
    }

    private func advanceSeconds(
        _ fixture: Fixture,
        count: Int,
        stepSize: Int = 1,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        var remaining = count
        while remaining > 0 {
            let chunk = min(stepSize, remaining)
            await stepClock(fixture, by: .seconds(chunk), file: file, line: line)
            remaining -= chunk
        }
    }

    private func fetchStoreKeys(in directory: URL) throws -> Set<String> {
        let storeURL = directory.appendingPathComponent("runs.store")
        let config = ModelConfiguration(url: storeURL, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Entry.self, configurations: config)
        let rows = try container.mainContext.fetch(FetchDescriptor<Entry>())
        return Set(rows.map(\.key))
    }

    // MARK: - 1. Full Workout Lifecycle

    func testFullWorkoutLifecycleCuesCompletionAndCheckpointCleanup() async throws {
        let tempDir = try makeTempStoreDirectory()
        let fixture = makeFixture(storeDirectory: tempDir)
        let plan = Plan(
            name: "Quick Interval",
            steps: [
                Step(stage: .hard, trigger: .time(15)),
                Step(stage: .easy, trigger: .time(15))
            ],
            rounds: 1,
            finalRecovery: true
        )

        await startAndCompleteCountdown(fixture, plan: plan)

        XCTAssertEqual(fixture.tracker.authorizeCount, 1)
        XCTAssertEqual(fixture.tracker.prepareCount, 1)
        XCTAssertEqual(fixture.tracker.startCount, 1)
        XCTAssertEqual(fixture.tracker.stageChanges, [.hard])

        // Advance through 15s hard (1s ticks so every warning fires deterministically)
        await advanceSeconds(fixture, count: 15)
        XCTAssertEqual(fixture.coach.engine?.current?.stage, .easy)
        XCTAssertEqual(fixture.tracker.stageChanges, [.hard, .easy])

        // Advance through 15s easy to completion
        await advanceSeconds(fixture, count: 15)

        let finishedTracker = await waitUntil { !fixture.coach.busy && fixture.tracker.finishCount == 1 }
        XCTAssertTrue(finishedTracker)
        XCTAssertNil(fixture.coach.engine)
        XCTAssertNotNil(fixture.coach.selected)
        XCTAssertEqual(fixture.coach.history.count, 1)
        XCTAssertEqual(fixture.coach.history[0].engine.results.count, 2)
        XCTAssertTrue(fixture.coach.history[0].engine.completedAsPlanned)
        XCTAssertEqual(fixture.tracker.finishCount, 1)
        XCTAssertEqual(fixture.tracker.discardCount, 0)

        let expectedCues: [MockCues.Event] = [
            .init(message: "3", kind: .countdown),
            .init(message: "2", kind: .countdown),
            .init(message: "1", kind: .countdown),
            .init(message: "Run hard for 15 seconds", kind: .startHard),
            .init(message: "Ten seconds remaining", kind: .warning),
            .init(message: "3", kind: .warning),
            .init(message: "2", kind: .warning),
            .init(message: "1", kind: .warning),
            .init(message: "Easy jog for 15 seconds", kind: .startRecovery),
            .init(message: "Ten seconds remaining", kind: .warning),
            .init(message: "3", kind: .warning),
            .init(message: "2", kind: .warning),
            .init(message: "1", kind: .warning),
            .init(message: "Workout complete. Well done.", kind: .complete)
        ]
        XCTAssertEqual(fixture.cues.events, expectedCues)

        // Verify "active" checkpoint was removed and run persisted on disk
        let keys = try fetchStoreKeys(in: tempDir)
        XCTAssertFalse(keys.contains("active"))
        XCTAssertTrue(keys.contains("run." + fixture.coach.history[0].id.uuidString))
    }

    // MARK: - 2. Pause, Resume, and External Tracker Interruption

    func testPauseResumeFreezesTimeAndDistance() async {
        let fixture = makeFixture()
        let plan = Plan(name: "Steady", steps: [Step(stage: .hard, trigger: .time(60))], rounds: 1)

        await startAndCompleteCountdown(fixture, plan: plan)
        fixture.tracker.emit(WorkoutSample(meters: 25, heartRate: 155, paceSecondsPerKm: 250, activeEnergyKcal: 4))
        await advanceSeconds(fixture, count: 5)
        XCTAssertEqual(fixture.coach.engine?.elapsed, 5)
        XCTAssertEqual(fixture.coach.engine?.meters, 25)

        fixture.coach.pause()
        XCTAssertTrue(fixture.coach.paused)
        XCTAssertEqual(fixture.tracker.pauseCount, 1)
        XCTAssertEqual(fixture.cues.events.last, .init(message: "Paused", kind: .pause))

        // Time and samples arriving while paused must be ignored
        fixture.clock.advanceWithoutResuming(by: .seconds(30))
        fixture.tracker.emit(WorkoutSample(meters: 500, heartRate: 190, paceSecondsPerKm: 180, activeEnergyKcal: 90))
        XCTAssertEqual(fixture.coach.engine?.elapsed, 5)
        XCTAssertEqual(fixture.coach.engine?.meters, 25)
        XCTAssertEqual(fixture.coach.bpm, 155)

        // Resume and verify paused gap was excluded
        fixture.coach.pause()
        XCTAssertFalse(fixture.coach.paused)
        XCTAssertEqual(fixture.tracker.resumeCount, 1)
        XCTAssertEqual(fixture.cues.events.last, .init(message: "Resumed. Run hard", kind: .resume))

        await advanceSeconds(fixture, count: 2)
        XCTAssertEqual(fixture.coach.engine?.elapsed, 7)
        XCTAssertEqual(fixture.coach.engine?.meters, 25)
        fixture.coach.finish()
        XCTAssertEqual(fixture.coach.selected?.trace.pauses.first?.elapsed, 5)
        XCTAssertEqual(fixture.coach.selected?.trace.pauses.first?.duration, 30)
    }

    func testTraceFollowsActiveTimeAcrossPauseAndWatchTransfer() async throws {
        let f = makeFixture()
        await startAndCompleteCountdown(f, plan: Plan(name: "Intervals", steps: [
            Step(stage: .hard, trigger: .time(60)), Step(stage: .easy, trigger: .time(30))
        ], finalRecovery: true))
        func sample(_ meters: Double, _ hr: Double) {
            f.tracker.emit(WorkoutSample(meters: meters, heartRate: hr, paceSecondsPerKm: nil, activeEnergyKcal: nil))
        }
        for n in 1...6 {
            sample(Double(n <= 3 ? n * 40 : 120 + (n - 3) * 25), 175)
            await stepClock(f, by: .seconds(10))
        }
        f.coach.pause()
        f.clock.advanceWithoutResuming(by: .seconds(25))
        sample(1000, 200)
        f.coach.pause()
        sample(215, 170)
        await stepClock(f, by: .seconds(10))
        sample(235, 160)
        await stepClock(f, by: .seconds(10))
        sample(255, 150)
        await stepClock(f, by: .seconds(10))
        let saved = try XCTUnwrap(f.coach.selected)
        let data = try PropertyListEncoder().encode(saved)
        let copy = try PropertyListDecoder().decode(Record.self, from: data)
        XCTAssertEqual(copy.trace, saved.trace)
        XCTAssertEqual(copy.trace.pauses.first?.duration, 25)
        XCTAssertEqual(copy.engine.meters, 255)
        XCTAssertEqual(copy.intervals.first?.segments.first?.pace, 250)
        XCTAssertEqual(copy.intervals.first?.segments.last?.pace, 400)
        XCTAssertEqual(copy.intervals.last?.recovery?.drop, 20)
        var sparse = copy
        sparse.trace = RunTrace()
        XCTAssertNil(sparse.intervals.last?.recovery)
        XCTAssertTrue(sparse.intervals[0].segments.isEmpty)
    }

    func testDelayedPulseBelongsToEffortWhenMeasured() async throws {
        let f = makeFixture()
        await startAndCompleteCountdown(f, plan: Plan(name: "Late sample", steps: [
            Step(stage: .hard, trigger: .time(60)), Step(stage: .easy, trigger: .time(30))
        ], finalRecovery: true))
        await stepClock(f, by: .seconds(61))
        f.tracker.emit(.init(meters: 200, heartRate: 180, paceSecondsPerKm: nil,
                             activeEnergyKcal: nil, heartRateAge: 2))
        f.tracker.emit(.init(meters: 201, heartRate: 170, paceSecondsPerKm: nil, activeEnergyKcal: nil))
        await stepClock(f, by: .seconds(25))
        f.tracker.emit(.init(meters: 250, heartRate: 150, paceSecondsPerKm: nil, activeEnergyKcal: nil))
        await stepClock(f, by: .seconds(4))
        let run = try XCTUnwrap(f.coach.selected)
        XCTAssertEqual(run.heart, [180, 160])
        XCTAssertEqual(run.intervals.last?.recovery?.drop, 20)
    }

    func testExternalTrackerInterruptionMirrorsWithoutLoopback() async {
        let fixture = makeFixture()
        let plan = Plan(name: "Steady", steps: [Step(stage: .hard, trigger: .time(60))], rounds: 1)

        await startAndCompleteCountdown(fixture, plan: plan)
        await advanceSeconds(fixture, count: 3)

        fixture.tracker.onInterrupted?()
        XCTAssertTrue(fixture.coach.paused)
        XCTAssertEqual(fixture.tracker.pauseCount, 0)
        XCTAssertEqual(fixture.cues.events.last?.kind, .pause)

        fixture.clock.advanceWithoutResuming(by: .seconds(15))
        XCTAssertEqual(fixture.coach.engine?.elapsed, 3)

        fixture.tracker.onResumed?()
        XCTAssertFalse(fixture.coach.paused)
        XCTAssertEqual(fixture.tracker.resumeCount, 0)
        XCTAssertEqual(fixture.cues.events.last?.kind, .resume)

        await advanceSeconds(fixture, count: 2)
        XCTAssertEqual(fixture.coach.engine?.elapsed, 5)
    }

    // MARK: - 3. Manual Transitions (Hill Repeats & Fartlek)

    func testHillRepeatsManualWalkBackWaitsUntilNext() async {
        let fixture = makeFixture()
        let hills = Plan.presets[1] // Hill Repeats: 8 × (60s hard, manual walk)

        await startAndCompleteCountdown(fixture, plan: hills)
        XCTAssertEqual(fixture.coach.engine?.current?.stage, .hard)

        // Complete first 60s hard effort
        await advanceSeconds(fixture, count: 60, stepSize: 10)
        XCTAssertEqual(fixture.coach.engine?.current?.stage, .walk)
        XCTAssertEqual(fixture.coach.engine?.current?.trigger, .manual)
        XCTAssertEqual(
            fixture.cues.events.last,
            .init(message: "Walk back down. Tap when ready.", kind: .startRecovery)
        )

        // Wait 3 minutes in manual walk-back; engine must NOT auto-advance
        await advanceSeconds(fixture, count: 180, stepSize: 10)
        XCTAssertEqual(fixture.coach.engine?.current?.stage, .walk)
        XCTAssertEqual(fixture.coach.engine?.results.count, 1)
        XCTAssertEqual(fixture.coach.engine?.seconds, 180)

        // Manual advance completes the walk-back and starts Round 2
        fixture.coach.next()
        XCTAssertEqual(fixture.coach.engine?.results.count, 2)
        XCTAssertEqual(fixture.coach.engine?.results[1].completed, true)
        XCTAssertEqual(fixture.coach.engine?.results[1].seconds, 180)
        XCTAssertEqual(fixture.coach.engine?.current?.stage, .hard)
        XCTAssertEqual(fixture.coach.engine?.round, 2)
        XCTAssertEqual(
            fixture.cues.events.last,
            .init(message: "Round 2 of 8. Run hard for 1 minute", kind: .startHard)
        )
    }

    func testFartlekManualSwitchingAndCooldownFromPaused() async {
        let fixture = makeFixture()
        var fartlek = Plan.presets[4] // Fartlek (open: hard manual, easy manual)
        fartlek.cooldown = 30

        await startAndCompleteCountdown(fixture, plan: fartlek)
        XCTAssertEqual(fixture.coach.engine?.current?.stage, .hard)

        await advanceSeconds(fixture, count: 10, stepSize: 5)
        fixture.coach.next()
        XCTAssertEqual(fixture.coach.engine?.current?.stage, .easy)
        XCTAssertEqual(fixture.coach.engine?.results.last?.completed, true)

        await advanceSeconds(fixture, count: 8, stepSize: 4)
        fixture.coach.next()
        XCTAssertEqual(fixture.coach.engine?.current?.stage, .hard)
        XCTAssertEqual(fixture.coach.engine?.results.last?.completed, true)

        // Pause before triggering cooldown
        await advanceSeconds(fixture, count: 5, stepSize: 5)
        fixture.coach.pause()
        XCTAssertTrue(fixture.coach.paused)
        fixture.cues.events.removeAll()

        // Cooldown invoked while paused must resume and speak cooldown announcement
        fixture.coach.cooldown()
        XCTAssertFalse(fixture.coach.paused)
        XCTAssertEqual(fixture.tracker.resumeCount, 1)
        XCTAssertEqual(fixture.coach.engine?.phase, .cooldown)
        XCTAssertEqual(fixture.coach.engine?.current?.stage, .cooldown)
        XCTAssertEqual(
            fixture.cues.events,
            [.init(message: "Cooldown for 30 seconds", kind: .startRecovery)]
        )

        // Finish cooldown cleanly
        await advanceSeconds(fixture, count: 30, stepSize: 5)
        let done = await waitUntil { !fixture.coach.busy && fixture.tracker.finishCount == 1 }
        XCTAssertTrue(done)
        XCTAssertNil(fixture.coach.engine)
        XCTAssertEqual(fixture.coach.history.count, 1)
        XCTAssertEqual(fixture.coach.history[0].engine.results.count, 4)
        XCTAssertTrue(fixture.coach.history[0].engine.completedAsPlanned)
    }

    // MARK: - 4. GPS Distance Trigger & 500m Warning

    func testStrongKilometersDistanceWarningAndWalkIsolation() async {
        let fixture = makeFixture()
        let strongKm = Plan.presets[3] // 5 × (1000m hard, 60s walk)

        await startAndCompleteCountdown(fixture, plan: strongKm)
        XCTAssertEqual(
            fixture.cues.events.last,
            .init(message: "Round 1 of 5. Run hard for 1000 meters", kind: .startHard)
        )

        // 400m elapsed (600m remaining) -> no 500m warning yet
        fixture.tracker.emit(WorkoutSample(meters: 400, heartRate: 168, paceSecondsPerKm: 240, activeEnergyKcal: 30))
        await stepClock(fixture, by: .seconds(1))
        XCTAssertFalse(fixture.cues.events.contains(.init(message: "500 meters remaining", kind: .warning)))

        // 500m elapsed (500m remaining) -> warning emitted
        fixture.tracker.emit(WorkoutSample(meters: 500, heartRate: 170, paceSecondsPerKm: 240, activeEnergyKcal: 38))
        await stepClock(fixture, by: .seconds(1))
        XCTAssertEqual(
            fixture.cues.events.last,
            .init(message: "500 meters remaining", kind: .warning)
        )

        // 1000m reached -> auto-transitions to 60s walk
        fixture.tracker.emit(WorkoutSample(meters: 1000, heartRate: 174, paceSecondsPerKm: 238, activeEnergyKcal: 75))
        await stepClock(fixture, by: .seconds(1))
        XCTAssertEqual(fixture.coach.engine?.current?.stage, .walk)
        XCTAssertEqual(fixture.coach.engine?.results.count, 1)
        XCTAssertEqual(fixture.coach.engine?.results[0].completed, true)
        XCTAssertEqual(fixture.coach.engine?.results[0].meters, 1000)

        // Walk 120m during the 60s walking recovery
        fixture.tracker.emit(WorkoutSample(meters: 1120, heartRate: 122, paceSecondsPerKm: 600, activeEnergyKcal: 82))
        await advanceSeconds(fixture, count: 60, stepSize: 10)
        XCTAssertEqual(fixture.coach.engine?.current?.stage, .hard)
        XCTAssertEqual(fixture.coach.engine?.round, 2)
        XCTAssertEqual(fixture.coach.engine?.distance, 0)
        XCTAssertEqual(fixture.coach.engine?.results[1].meters, 120)

        // 499m into round 2 (total 1619m) -> still 501m left, proving walk distance did NOT count
        fixture.cues.events.removeAll()
        fixture.tracker.emit(WorkoutSample(meters: 1619, heartRate: 169, paceSecondsPerKm: 240, activeEnergyKcal: 115))
        await stepClock(fixture, by: .seconds(1))
        XCTAssertFalse(fixture.cues.events.contains(.init(message: "500 meters remaining", kind: .warning)))

        // 500m into round 2 (total 1620m) -> 500m warning fires
        fixture.tracker.emit(WorkoutSample(meters: 1620, heartRate: 171, paceSecondsPerKm: 240, activeEnergyKcal: 116))
        await stepClock(fixture, by: .seconds(1))
        XCTAssertEqual(fixture.cues.events.last, .init(message: "500 meters remaining", kind: .warning))
    }

    // MARK: - 5. Skipped Intervals & Partial Effort Recording

    func testSkippedIntervalsAndMidRunFinishRecordPartials() async {
        let fixture = makeFixture()
        let plan = Plan(
            name: "Mixed Partial",
            steps: [
                Step(stage: .hard, trigger: .time(60)),
                Step(stage: .hard, trigger: .distance(1000)),
                Step(stage: .easy, trigger: .time(30))
            ],
            rounds: 1,
            finalRecovery: true
        )

        await startAndCompleteCountdown(fixture, plan: plan)

        // Skip timed step partway through (20s, 80m)
        fixture.tracker.emit(WorkoutSample(meters: 80, heartRate: 160, paceSecondsPerKm: 250, activeEnergyKcal: 6))
        await advanceSeconds(fixture, count: 20, stepSize: 5)
        fixture.coach.next()

        // Skip distance step partway through (15s, +300m -> 380m total)
        fixture.tracker.emit(WorkoutSample(meters: 380, heartRate: 166, paceSecondsPerKm: 245, activeEnergyKcal: 26))
        await advanceSeconds(fixture, count: 15, stepSize: 5)
        fixture.coach.next()

        // Finish mid-way through final recovery (10s, +30m -> 410m total)
        fixture.tracker.emit(WorkoutSample(meters: 410, heartRate: 138, paceSecondsPerKm: 360, activeEnergyKcal: 30))
        await advanceSeconds(fixture, count: 10, stepSize: 5)
        fixture.coach.finish()

        let done = await waitUntil { !fixture.coach.busy && fixture.tracker.finishCount == 1 }
        XCTAssertTrue(done)
        XCTAssertEqual(fixture.coach.history.count, 1)

        let splits = fixture.coach.history[0].engine.results
        XCTAssertEqual(splits.count, 3)
        XCTAssertEqual(splits[0].completed, false)
        XCTAssertEqual(splits[0].seconds, 20)
        XCTAssertEqual(splits[0].meters, 80)
        XCTAssertEqual(splits[1].completed, false)
        XCTAssertEqual(splits[1].seconds, 15)
        XCTAssertEqual(splits[1].meters, 300)
        XCTAssertEqual(splits[2].completed, false)
        XCTAssertEqual(splits[2].seconds, 10)
        XCTAssertEqual(splits[2].meters, 30)
        XCTAssertFalse(fixture.coach.history[0].engine.completedAsPlanned)
    }

    // MARK: - 6. Zero-Work Immediate Finish

    func testZeroWorkImmediateFinishDiscardsCleanly() async throws {
        let tempDir = try makeTempStoreDirectory()
        let fixture = makeFixture(storeDirectory: tempDir)
        let plan = Plan(name: "Short", steps: [Step(stage: .hard, trigger: .time(30))], rounds: 1)

        await startAndCompleteCountdown(fixture, plan: plan)
        XCTAssertEqual(fixture.coach.engine?.elapsed, 0)
        XCTAssertEqual(fixture.coach.engine?.results.count, 0)

        fixture.coach.finish()

        XCTAssertNil(fixture.coach.engine)
        XCTAssertNil(fixture.coach.selected)
        XCTAssertTrue(fixture.coach.history.isEmpty)
        XCTAssertEqual(fixture.tracker.discardCount, 1)
        XCTAssertEqual(fixture.tracker.finishCount, 0)
        XCTAssertGreaterThanOrEqual(fixture.cues.stopCount, 1)

        let keys = try fetchStoreKeys(in: tempDir)
        XCTAssertFalse(keys.contains("active"))
        XCTAssertTrue(keys.filter { $0.hasPrefix("run.") }.isEmpty)
    }

    // MARK: - 7. Cancellation During Preparation / Countdown

    func testCancelDuringCountdownDiscardsCleanly() async throws {
        let tempDir = try makeTempStoreDirectory()
        let fixture = makeFixture(storeDirectory: tempDir)
        let plan = Plan(name: "Cancel Me", steps: [Step(stage: .hard, trigger: .time(30))], rounds: 1)

        fixture.coach.start(plan)
        let waiting3 = await waitUntil { fixture.clock.hasWaiter }
        XCTAssertTrue(waiting3)
        XCTAssertEqual(fixture.coach.countdown, 3)

        // Advance to countdown = 2 then cancel
        await stepClock(fixture, by: .seconds(1))
        XCTAssertEqual(fixture.coach.countdown, 2)

        fixture.coach.cancelPreparation()

        XCTAssertNil(fixture.coach.engine)
        XCTAssertNil(fixture.coach.countdown)
        XCTAssertFalse(fixture.coach.starting)
        XCTAssertFalse(fixture.coach.busy)
        XCTAssertGreaterThanOrEqual(fixture.tracker.discardCount, 1)
        XCTAssertEqual(fixture.tracker.startCount, 0)
        XCTAssertEqual(fixture.tracker.finishCount, 0)
        XCTAssertGreaterThanOrEqual(fixture.cues.stopCount, 1)
        XCTAssertTrue(fixture.coach.history.isEmpty)

        let keys = try fetchStoreKeys(in: tempDir)
        XCTAssertFalse(keys.contains("active"))
    }

    func testCancelDuringAuthorizationDiscardsCleanly() async throws {
        let tempDir = try makeTempStoreDirectory()
        let fixture = makeFixture(storeDirectory: tempDir)
        fixture.tracker.suspendAuthorize = true
        let plan = Plan(name: "Cancel Prep", steps: [Step(stage: .hard, trigger: .time(30))], rounds: 1)

        fixture.coach.start(plan)
        let inAuth = await waitUntil { fixture.tracker.isWaitingInAuthorize }
        XCTAssertTrue(inAuth)
        XCTAssertTrue(fixture.coach.starting)
        XCTAssertTrue(fixture.coach.busy)

        fixture.coach.finish() // routes to cancelPreparation() while starting

        let exitedAuth = await waitUntil { !fixture.tracker.isWaitingInAuthorize }
        XCTAssertTrue(exitedAuth)
        XCTAssertNil(fixture.coach.engine)
        XCTAssertNil(fixture.coach.countdown)
        XCTAssertFalse(fixture.coach.starting)
        XCTAssertFalse(fixture.coach.busy)
        XCTAssertGreaterThanOrEqual(fixture.tracker.discardCount, 1)
        XCTAssertEqual(fixture.tracker.startCount, 0)
        XCTAssertEqual(fixture.tracker.finishCount, 0)
        XCTAssertTrue(fixture.coach.history.isEmpty)

        let keys = try fetchStoreKeys(in: tempDir)
        XCTAssertFalse(keys.contains("active"))
    }

    // MARK: - 8. Interrupted Session & Checkpoint Restoration (Real SwiftData)

    func testCheckpointRestorationAcrossRestartTimerOnlyNoDuplicateHealthSave() async throws {
        let tempDir = try makeTempStoreDirectory()
        let plan = Plan(
            name: "Crash Recovery",
            steps: [
                Step(stage: .hard, trigger: .time(15)),
                Step(stage: .easy, trigger: .time(20))
            ],
            rounds: 1,
            finalRecovery: true
        )

        do {
            let first = makeFixture(storeDirectory: tempDir)
            await startAndCompleteCountdown(first, plan: plan)

            // Split 1 (15s hard) with HR samples 160, 170 -> average 165
            first.tracker.emit(WorkoutSample(meters: 40, heartRate: 160, paceSecondsPerKm: 250, activeEnergyKcal: 10))
            await advanceSeconds(first, count: 5, stepSize: 5)
            first.tracker.emit(WorkoutSample(meters: 75, heartRate: 170, paceSecondsPerKm: 245, activeEnergyKcal: 20))
            await advanceSeconds(first, count: 10, stepSize: 5)
            XCTAssertEqual(first.coach.engine?.results.count, 1)

            // Split 2 (10s into 20s easy) with HR samples 140, 146 -> checkpoint fires at elapsed = 25s
            first.tracker.emit(WorkoutSample(meters: 100, heartRate: 140, paceSecondsPerKm: 340, activeEnergyKcal: 25))
            await advanceSeconds(first, count: 5, stepSize: 5)
            first.tracker.emit(WorkoutSample(meters: 120, heartRate: 146, paceSecondsPerKm: 340, activeEnergyKcal: 30))
            await advanceSeconds(first, count: 5, stepSize: 5)

            XCTAssertEqual(first.coach.engine?.elapsed, 25)
            XCTAssertEqual(first.coach.engine?.meters, 120)

            // Simulate sudden app termination without finishing: cancel clock waiter so task exits cleanly
            first.clock.cancelAll()
        }

        // Launch a brand new Coach instance against the same SwiftData directory
        let restored = makeFixture(storeDirectory: tempDir)
        XCTAssertNotNil(restored.coach.engine)
        XCTAssertTrue(restored.coach.paused)
        XCTAssertEqual(restored.coach.engine?.elapsed, 25)
        XCTAssertEqual(restored.coach.engine?.meters, 120)
        XCTAssertEqual(restored.coach.engine?.results.count, 1)
        XCTAssertEqual(restored.coach.engine?.current?.stage, .easy)
        XCTAssertNotNil(restored.coach.banner)
        XCTAssertTrue(restored.coach.banner?.localizedCaseInsensitiveContains("Recovered") == true)
        XCTAssertNil(restored.coach.error)

        // Resume in timer-only mode (recording == false -> tracker.resume must NOT be called)
        restored.coach.pause()
        XCTAssertFalse(restored.coach.paused)
        XCTAssertEqual(restored.tracker.resumeCount, 0)

        // Complete the remaining 10s of split 2
        await advanceSeconds(restored, count: 10, stepSize: 5)
        XCTAssertNil(restored.coach.engine)
        XCTAssertFalse(restored.coach.busy)
        XCTAssertEqual(restored.coach.history.count, 1)
        XCTAssertEqual(restored.tracker.finishCount, 0, "Timer-only restored session must never call tracker.finish()")

        let saved = restored.coach.history[0]
        XCTAssertEqual(saved.engine.elapsed, 35)
        XCTAssertEqual(saved.engine.meters, 120)
        XCTAssertEqual(saved.engine.results.count, 2)
        XCTAssertEqual(saved.samples, [160, 170, 140, 146])
        XCTAssertEqual(saved.heart, [165.0, 143.0])
        XCTAssertEqual(saved.trace.distances.last?.meters, 120)
        XCTAssertEqual(saved.trace.pulses.last?.bpm, 146)

        // Confirm "active" checkpoint was removed on disk
        let keys = try fetchStoreKeys(in: tempDir)
        XCTAssertFalse(keys.contains("active"))

        let afterCompletion = makeFixture(storeDirectory: tempDir)
        XCTAssertNil(afterCompletion.coach.engine)
        XCTAssertNil(afterCompletion.coach.banner)
        XCTAssertEqual(afterCompletion.coach.history.count, 1)
    }

    // MARK: - 9. Stale / Finished "active" Checkpoint Cleanup on Init

    func testStaleFinishedAndDuplicateActiveCheckpointCleanedUpOnInit() throws {
        // Case A: finished engine stored under "active"
        let tempDirA = try makeTempStoreDirectory()
        let storeURLA = tempDirA.appendingPathComponent("runs.store")
        let plan = Plan(name: "Finished Stale", steps: [Step(stage: .hard, trigger: .time(10))], rounds: 1)
        var finishedEngine = Engine(plan: plan)
        finishedEngine.update(elapsed: 10, meters: 40)
        XCTAssertTrue(finishedEngine.finished)

        let staleRecord = Record(
            id: UUID(),
            date: Date(),
            engine: finishedEngine,
            heart: [160],
            averageHeart: 160,
            energy: 5,
            samples: [160]
        )

        do {
            let container = try ModelContainer(
                for: Entry.self,
                configurations: ModelConfiguration(url: storeURLA, cloudKitDatabase: .none)
            )
            container.mainContext.insert(Entry("active", try JSONEncoder().encode(staleRecord)))
            try container.mainContext.save()
        }

        let coachA = makeFixture(storeDirectory: tempDirA).coach
        XCTAssertNil(coachA.engine)
        XCTAssertFalse(coachA.paused)
        XCTAssertFalse(try fetchStoreKeys(in: tempDirA).contains("active"))

        // Case B: unfinished "active" checkpoint whose UUID already exists in history
        let tempDirB = try makeTempStoreDirectory()
        let storeURLB = tempDirB.appendingPathComponent("runs.store")
        var inProgressEngine = Engine(plan: plan)
        inProgressEngine.update(elapsed: 5, meters: 20)
        let dupID = UUID()
        let activeDup = Record(
            id: dupID,
            date: Date(),
            engine: inProgressEngine,
            heart: [],
            averageHeart: nil,
            energy: nil,
            samples: []
        )
        let savedDup = Record(
            id: dupID,
            date: Date(),
            engine: finishedEngine,
            heart: [160],
            averageHeart: 160,
            energy: 5,
            samples: [160]
        )

        do {
            let container = try ModelContainer(
                for: Entry.self,
                configurations: ModelConfiguration(url: storeURLB, cloudKitDatabase: .none)
            )
            container.mainContext.insert(Entry("run." + dupID.uuidString, try JSONEncoder().encode(savedDup)))
            container.mainContext.insert(Entry("active", try JSONEncoder().encode(activeDup)))
            try container.mainContext.save()
        }

        let coachB = makeFixture(storeDirectory: tempDirB).coach
        XCTAssertNil(coachB.engine)
        XCTAssertEqual(coachB.history.count, 1)
        XCTAssertFalse(try fetchStoreKeys(in: tempDirB).contains("active"))
    }

    // MARK: - 10. Duplicate Watch -> Phone Synchronization

    func testDuplicateWatchSyncInsertsOnceWithoutHealthFinish() {
        let fixture = makeFixture()
        let plan = Plan.presets[0]
        var engine = Engine(plan: plan)
        engine.update(elapsed: 240, meters: 960)
        engine.finish()

        let watchRecord = Record(
            id: UUID(uuidString: "B2000000-0000-4000-8000-000000000010")!,
            date: Date().addingTimeInterval(-60),
            engine: engine,
            heart: [168],
            averageHeart: 168,
            energy: 85,
            samples: [166, 170]
        )

        fixture.sync.deliverIncomingRecord(watchRecord)
        fixture.sync.deliverIncomingRecord(watchRecord)

        XCTAssertEqual(fixture.coach.history.count, 1)
        XCTAssertEqual(fixture.coach.history.first?.id, watchRecord.id)
        XCTAssertEqual(fixture.sync.isStored?(watchRecord.id), true)
        XCTAssertEqual(fixture.tracker.finishCount, 0)
    }

    // MARK: - 11. Missing Permissions (Health Denied)

    func testHealthDeniedFallsBackToTimerOnlyMode() async {
        let fixture = makeFixture()
        fixture.tracker.authorizeError = Tracker.Failure.denied
        let plan = Plan(name: "Timer Only", steps: [Step(stage: .hard, trigger: .time(10))], rounds: 1)

        await startAndCompleteCountdown(fixture, plan: plan)

        XCTAssertNil(fixture.coach.error)
        XCTAssertNotNil(fixture.coach.banner)
        XCTAssertTrue(fixture.coach.banner?.localizedCaseInsensitiveContains("Timer only") == true)
        XCTAssertEqual(fixture.tracker.startCount, 0)
        XCTAssertNotNil(fixture.coach.engine)

        // Timer still advances and finishes cleanly locally without calling tracker.finish()
        await advanceSeconds(fixture, count: 10, stepSize: 5)
        XCTAssertNil(fixture.coach.engine)
        XCTAssertFalse(fixture.coach.busy)
        XCTAssertEqual(fixture.coach.history.count, 1)
        XCTAssertEqual(fixture.coach.history[0].engine.elapsed, 10)
        XCTAssertEqual(fixture.tracker.finishCount, 0)
    }

    // MARK: - 12. Mid-Run Health Session Termination

    func testMidRunHealthTerminationPausesAndAvoidsTrackerFinish() async {
        let fixture = makeFixture()
        let plan = Plan(name: "Drop Test", steps: [Step(stage: .hard, trigger: .time(30))], rounds: 1)

        await startAndCompleteCountdown(fixture, plan: plan)
        await advanceSeconds(fixture, count: 5, stepSize: 5)

        fixture.tracker.onTerminated?("Health tracking was interrupted.")
        XCTAssertTrue(fixture.coach.paused)
        XCTAssertEqual(fixture.coach.banner, "Health tracking was interrupted.")
        XCTAssertNotNil(fixture.coach.engine)

        // Resuming runs timer-only (no tracker.resume()) and finishing must NOT call tracker.finish()
        fixture.coach.pause()
        XCTAssertFalse(fixture.coach.paused)
        XCTAssertEqual(fixture.tracker.resumeCount, 0)

        await advanceSeconds(fixture, count: 5, stepSize: 5)
        fixture.coach.finish()

        XCTAssertNil(fixture.coach.engine)
        XCTAssertFalse(fixture.coach.busy)
        XCTAssertEqual(fixture.coach.history.count, 1)
        XCTAssertEqual(fixture.coach.history[0].engine.elapsed, 10)
        XCTAssertEqual(fixture.tracker.finishCount, 0)
    }

    // MARK: - 13. Missing & Stale Sensor Readings

    func testLivePaceFromFirstDistanceForBothTriggers() async {
        for plan in [Plan.presets[1], Plan.presets[3]] {
            let f = makeFixture()
            await startAndCompleteCountdown(f, plan: plan)
            await stepClock(f, by: .seconds(5))
            f.tracker.emit(.init(meters: 16, heartRate: nil, paceSecondsPerKm: nil, activeEnergyKcal: nil))
            XCTAssertEqual(f.coach.pace, 312.5)
            f.coach.pause()
            f.tracker.emit(.init(meters: 50, heartRate: nil, paceSecondsPerKm: 240, activeEnergyKcal: nil))
            XCTAssertEqual(f.coach.pace, 312.5)
            f.coach.pause()
            XCTAssertNil(f.coach.pace)
            f.tracker.emit(.init(meters: 16, heartRate: nil, paceSecondsPerKm: 300, activeEnergyKcal: nil))
            XCTAssertEqual(f.coach.pace, 300)
            f.coach.next()
            XCTAssertNil(f.coach.pace)
            f.coach.finish()
        }
    }

    func testDelayedDistanceCannotBecomeFreshOnPulseCallback() async {
        let f = makeFixture()
        await startAndCompleteCountdown(f, plan: Plan.presets[1])
        await stepClock(f, by: .seconds(10))
        f.coach.next()
        let boundary = Date(timeIntervalSinceReferenceDate: 500)
        var distance = WorkoutDistance()
        distance.observe(10, at: boundary.addingTimeInterval(-2))
        await stepClock(f, by: .seconds(5))
        f.tracker.emit(.init(meters: distance.meters, heartRate: nil, paceSecondsPerKm: nil, activeEnergyKcal: nil,
                             distanceAge: distance.age(at: boundary.addingTimeInterval(5))))
        XCTAssertNil(f.coach.pace)
        await stepClock(f, by: .seconds(4))
        let pulseTime = boundary.addingTimeInterval(9)
        distance.observe(10, at: pulseTime)
        XCTAssertEqual(distance.age(at: pulseTime), 11)
        f.tracker.emit(.init(meters: distance.meters, heartRate: 135, paceSecondsPerKm: nil, activeEnergyKcal: nil,
                             distanceAge: distance.age(at: pulseTime)))
        XCTAssertEqual(f.coach.bpm, 135)
        XCTAssertNil(f.coach.pace)
        distance.observe(28, at: pulseTime)
        f.tracker.emit(.init(meters: distance.meters, heartRate: nil, paceSecondsPerKm: nil, activeEnergyKcal: nil,
                             distanceAge: distance.age(at: pulseTime)))
        XCTAssertEqual(f.coach.pace, 500)
        f.coach.finish()
    }

    func testLivePulseWindowFreezesThenResetsWithoutLosingHistoricalSamples() async throws {
        let f = makeFixture()
        await startAndCompleteCountdown(f, plan: Plan.presets[0])
        func pulse(_ bpm: Double, age: Double = 0) {
            f.tracker.emit(.init(meters: 100, heartRate: bpm, paceSecondsPerKm: nil,
                                activeEnergyKcal: nil, heartRateAge: age))
        }
        await stepClock(f, by: .seconds(30))
        pulse(145, age: 22)
        XCTAssertNil(f.coach.bpm)
        XCTAssertTrue(f.coach.intervalPulses.isEmpty)
        pulse(155)
        f.coach.pause()
        f.clock.advanceWithoutResuming(by: .seconds(25))
        XCTAssertEqual(f.coach.intervalPulses.map(\.bpm), [155])
        let cancelled = await waitUntil { !f.clock.hasWaiter }
        XCTAssertTrue(cancelled)
        f.coach.pause()
        XCTAssertTrue(f.coach.intervalPulses.isEmpty)
        XCTAssertNil(f.coach.bpm)
        await stepClock(f, by: .seconds(5))
        XCTAssertEqual(f.coach.engine?.elapsed, 35)
        pulse(160, age: 8)
        XCTAssertTrue(f.coach.intervalPulses.isEmpty)
        XCTAssertNil(f.coach.bpm)
        pulse(150)
        XCTAssertEqual(f.coach.intervalPulses.map(\.bpm), [150])
        f.coach.finish()
        XCTAssertEqual(try XCTUnwrap(f.coach.selected).trace.pulses.map(\.bpm), [145, 155, 150])
    }

    func testMissingAndStaleSensorReadingsClearToNil() async {
        let fixture = makeFixture()
        let plan = Plan(name: "Sensors", steps: [Step(stage: .hard, trigger: .time(60))], rounds: 1)

        await startAndCompleteCountdown(fixture, plan: plan)

        // Missing or invalid readings stay nil (never fabricated)
        fixture.tracker.emit(WorkoutSample(meters: 10, heartRate: nil, paceSecondsPerKm: nil, activeEnergyKcal: nil))
        await stepClock(fixture, by: .seconds(1))
        XCTAssertNil(fixture.coach.bpm)
        XCTAssertNil(fixture.coach.pace)

        fixture.tracker.emit(WorkoutSample(meters: 15, heartRate: 0, paceSecondsPerKm: .nan, activeEnergyKcal: nil))
        await stepClock(fixture, by: .seconds(1))
        XCTAssertNil(fixture.coach.bpm)
        XCTAssertNil(fixture.coach.pace)

        // Valid reading populates bpm and pace
        fixture.tracker.emit(WorkoutSample(meters: 25, heartRate: 162, paceSecondsPerKm: 255, activeEnergyKcal: 2))
        XCTAssertEqual(fixture.coach.bpm, 162)
        XCTAssertEqual(fixture.coach.pace, 255)

        // At 15s age: still fresh (threshold is > 15s for pace, > 20s for HR)
        await advanceSeconds(fixture, count: 15, stepSize: 5)
        XCTAssertEqual(fixture.coach.pace, 255)
        XCTAssertEqual(fixture.coach.bpm, 162)

        // At 16s age: pace clears to nil, HR still retained
        await stepClock(fixture, by: .seconds(1))
        XCTAssertNil(fixture.coach.pace)
        XCTAssertEqual(fixture.coach.bpm, 162)

        // At 20s age: HR still retained
        await advanceSeconds(fixture, count: 4, stepSize: 4)
        XCTAssertEqual(fixture.coach.bpm, 162)

        // At 21s age: HR clears to nil
        await stepClock(fixture, by: .seconds(1))
        XCTAssertNil(fixture.coach.bpm)
    }

    // MARK: - 14. Custom Workout CRUD, Nested Repeat Persistence, Sync & Deletion

    func testCustomWorkoutCRUDNestedBlocksPersistenceSyncAndRecordDeletion() throws {
        let tempDir = try makeTempStoreDirectory()
        let presetsBefore = Plan.presets

        let nestedPlan = Plan(
            name: "Track Sets",
            blocks: [
                .repeatBlock(
                    rounds: 2,
                    items: [
                        .repeatBlock(
                            rounds: 3,
                            items: [
                                .step(Step(stage: .hard, trigger: .distance(400))),
                                .step(Step(stage: .easy, trigger: .time(60)))
                            ],
                            finalRecovery: false
                        ),
                        .step(Step(stage: .walk, trigger: .time(120)))
                    ],
                    finalRecovery: false
                ),
                .step(Step(stage: .hard, trigger: .time(30)))
            ],
            warmup: 300,
            cooldown: 300
        )
        XCTAssertTrue(nestedPlan.isValid)
        XCTAssertTrue(nestedPlan.hasMultipleOrNestedBlocks)

        let first = makeFixture(storeDirectory: tempDir)
        let initialSendPlansCount = first.sync.sentPlansHistory.count

        // Reject invalid plan without mutating saved list
        let invalidPlan = Plan(name: "   ", steps: [Step(stage: .hard, trigger: .time(30))])
        first.coach.save(invalidPlan)
        XCTAssertNotNil(first.coach.error)
        XCTAssertTrue(first.coach.saved.isEmpty)
        first.coach.error = nil

        // Create
        first.coach.save(nestedPlan)
        XCTAssertEqual(first.coach.saved, [nestedPlan])
        XCTAssertEqual(first.sync.sentPlansHistory.count, initialSendPlansCount + 1)
        XCTAssertEqual(first.sync.sentPlansHistory.last, [nestedPlan])

        // Update same ID
        var updatedPlan = nestedPlan
        updatedPlan.name = "Track Sets v2"
        first.coach.save(updatedPlan)
        XCTAssertEqual(first.coach.saved.count, 1)
        XCTAssertEqual(first.coach.saved[0].name, "Track Sets v2")
        XCTAssertEqual(first.sync.sentPlansHistory.last, [updatedPlan])

        // Reload in a fresh Coach instance against same disk store
        let second = makeFixture(storeDirectory: tempDir)
        XCTAssertEqual(second.coach.saved, [updatedPlan])
        XCTAssertTrue(second.coach.saved[0].hasMultipleOrNestedBlocks)

        // Record persistence + deletion from both memory and SwiftData
        var engine = Engine(plan: updatedPlan)
        engine.update(elapsed: 30, meters: 100)
        engine.finish()
        let record = Record(
            id: UUID(),
            date: Date(),
            engine: engine,
            heart: [150],
            averageHeart: 150,
            energy: 12,
            samples: [150]
        )
        second.sync.deliverIncomingRecord(record)
        XCTAssertEqual(second.coach.history.count, 1)
        second.coach.selected = record

        second.coach.delete(record)
        XCTAssertTrue(second.coach.history.isEmpty)
        XCTAssertNil(second.coach.selected)

        // Delete custom workout + verify sync
        let beforeRemoveCount = second.sync.sentPlansHistory.count
        second.coach.remove(updatedPlan)
        XCTAssertTrue(second.coach.saved.isEmpty)
        XCTAssertEqual(second.sync.sentPlansHistory.count, beforeRemoveCount + 1)
        XCTAssertEqual(second.sync.sentPlansHistory.last, [])

        // Verify deletions persisted to disk and presets remained untouched
        let third = makeFixture(storeDirectory: tempDir)
        XCTAssertTrue(third.coach.saved.isEmpty)
        XCTAssertTrue(third.coach.history.isEmpty)
        XCTAssertEqual(Plan.presets, presetsBefore)
    }

    // MARK: - 15. Legacy Record Codable Backwards Compatibility

    func testRecordLegacyCodableBackwardsCompatibility() throws {
        var engine = Engine(plan: Plan.presets[0])
        engine.update(elapsed: 240, meters: 960)
        engine.finish()

        let modern = Record(
            id: UUID(uuidString: "C3000000-0000-4000-8000-000000000001")!,
            date: Date(timeIntervalSince1970: 1_750_000_000),
            engine: engine,
            heart: [165.0],
            averageHeart: 165.0,
            energy: 72.0,
            samples: [160.0, 170.0],
            activeSampleStart: 2,
            isSimulated: true
        )

        let rawData = try JSONEncoder().encode(modern)
        var jsonObject = try XCTUnwrap(JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        jsonObject.removeValue(forKey: "isSimulated")
        jsonObject.removeValue(forKey: "activeSampleStart")
        jsonObject.removeValue(forKey: "trace")
        let legacyData = try JSONSerialization.data(withJSONObject: jsonObject)

        let decoded = try JSONDecoder().decode(Record.self, from: legacyData)
        XCTAssertEqual(decoded.id, modern.id)
        XCTAssertEqual(decoded.engine, modern.engine)
        XCTAssertEqual(decoded.heart, modern.heart)
        XCTAssertEqual(decoded.averageHeart, modern.averageHeart)
        XCTAssertEqual(decoded.energy, modern.energy)
        XCTAssertEqual(decoded.samples, modern.samples)
        XCTAssertNil(decoded.activeSampleStart)
        XCTAssertEqual(decoded.trace, RunTrace())
        XCTAssertFalse(decoded.isSimulated)
    }

    // MARK: - 16. DEBUG SimulatorEnvironment, SimulatedTracker & SimulatedSync

    func testWorkoutProgressUsesMatchingCompletedRunsAndKeepsFirstBaseline() throws {
        let plan = Plan(name: "Lunch loop", steps: [Step(stage: .hard, trigger: .time(60))], rounds: 1)
        func run(_ plan: Plan, _ date: Double, _ meters: Double, simulated: Bool = false, early: Bool = false) -> Record {
            var engine = Engine(plan: plan)
            engine.update(elapsed: early ? 30 : 60, meters: meters)
            engine.finish()
            return Record(id: UUID(), date: Date(timeIntervalSince1970: date), engine: engine, heart: [],
                          averageHeart: nil, energy: nil, samples: [], isSimulated: simulated)
        }
        var changed = plan
        changed.cooldown = 60
        var copy = plan
        copy.id = UUID()
        let baseline = run(plan, 10, 200)
        let noise = [run(plan, 5, 300, simulated: true), run(plan, 21, 500, early: true),
                     run(plan, 22, 0), run(copy, 24, 450), run(changed, 25, 150)]
        XCTAssertNil(WorkoutProgress(plan: plan, history: noise))
        let first = try XCTUnwrap(WorkoutProgress(plan: plan, history: noise + [baseline]))
        XCTAssertEqual(first.summary(miles: false), "First run · 5:00/km")
        let faster = run(plan, 20, 240)
        let trend = try XCTUnwrap(WorkoutProgress(plan: plan, history: [faster, baseline] + noise))
        XCTAssertEqual(trend.runs.map(\.id), [baseline.id, faster.id])
        XCTAssertEqual(trend.summary(miles: false), "50 sec/km faster · 2 runs")
        XCTAssertEqual(trend.summary(miles: true), "80 sec/mi faster · 2 runs")
        let steady = try XCTUnwrap(WorkoutProgress(plan: plan, history: [baseline, faster, run(plan, 30, 200)]))
        XCTAssertEqual(steady.summary(miles: false), "Same pace · 3 runs")
        let slower = try XCTUnwrap(WorkoutProgress(plan: plan, history: [baseline, run(plan, 20, 150)]))
        XCTAssertEqual(slower.summary(miles: false), "100 sec/km slower · 2 runs")
        let fartlek = Plan.presets[4]
        let open = try XCTUnwrap(WorkoutProgress(plan: fartlek, history: [run(fartlek, 1, 200), run(fartlek, 2, 240)]))
        XCTAssertEqual(open.summary(miles: false), "50 sec/km faster · 2 runs")
    }

    #if DEBUG
    func testSimulatorSeedRecordsTrendAndMetrics() throws {
        let records = SimulatorEnvironment.seedRecords()
        XCTAssertEqual(records.count, 5)
        XCTAssertTrue(records.allSatisfy(\.isSimulated))
        XCTAssertTrue(records.allSatisfy { $0.engine.finished && $0.engine.completedAsPlanned })

        let norwegianRuns = records
            .filter { $0.engine.plan.id == Plan.presets[0].id }
            .sorted { $0.date < $1.date }
        XCTAssertEqual(norwegianRuns.count, 3)

        let oldestMetrics = WorkoutMetrics(engine: norwegianRuns[0].engine, splitHeartRates: norwegianRuns[0].heart)
        let newestMetrics = WorkoutMetrics(engine: norwegianRuns[2].engine, splitHeartRates: norwegianRuns[2].heart)
        XCTAssertTrue(oldestMetrics.isComparable)
        XCTAssertTrue(newestMetrics.isComparable)
        let delta = try XCTUnwrap(newestMetrics.paceDelta(from: oldestMetrics, miles: false))
        XCTAssertEqual(delta.rounded(), 21.0)

        let strongKmRuns = records.filter { $0.engine.plan.id == Plan.presets[3].id }
        XCTAssertEqual(strongKmRuns.count, 1)
        let skMetrics = WorkoutMetrics(engine: strongKmRuns[0].engine, splitHeartRates: strongKmRuns[0].heart)
        XCTAssertTrue(skMetrics.isComparable)
        XCTAssertEqual(skMetrics.completedHardCount, 5)
        XCTAssertNotNil(skMetrics.averageHardPace)
    }

    func testSimulatedTrackerPropertiesFaultsAndStationaryMode() async throws {
        let env = SimulatorEnvironment()
        env.speed = 20.0
        XCTAssertTrue(env.tracker.isSimulated)

        // Fault: healthDenied throws Tracker.Failure.denied
        env.fault = .healthDenied
        do {
            try await env.tracker.authorize()
            XCTFail("Expected healthDenied error")
        } catch let failure as Tracker.Failure {
            XCTAssertEqual(failure.localizedDescription, Tracker.Failure.denied.localizedDescription)
        }

        // Stationary mode (isMoving = false): 0 meters and nil pace, HR still emitted
        env.fault = .none
        env.isMoving = false
        var stationarySamples: [WorkoutSample] = []
        try await env.tracker.start(
            id: UUID(),
            onSample: { stationarySamples.append($0) },
            onError: { _ in }
        )
        let gotStationary = await waitUntil(timeoutSeconds: 2.0) { !stationarySamples.isEmpty }
        env.tracker.discard()
        XCTAssertTrue(gotStationary)
        let stationary = try XCTUnwrap(stationarySamples.last)
        XCTAssertEqual(stationary.meters, 0)
        XCTAssertNil(stationary.paceSecondsPerKm)
        XCTAssertNotNil(stationary.heartRate)

        // Fault: noHeartRate while moving -> nil HR, positive meters and pace
        env.isMoving = true
        env.fault = .noHeartRate
        var noHRSamples: [WorkoutSample] = []
        try await env.tracker.start(
            id: UUID(),
            onSample: { noHRSamples.append($0) },
            onError: { _ in }
        )
        let gotNoHR = await waitUntil(timeoutSeconds: 2.0) { !noHRSamples.isEmpty }
        env.tracker.discard()
        XCTAssertTrue(gotNoHR)
        let noHR = try XCTUnwrap(noHRSamples.last)
        XCTAssertNil(noHR.heartRate)
        XCTAssertGreaterThan(noHR.meters, 0)
        XCTAssertNotNil(noHR.paceSecondsPerKm)

        // Fault: locationDenied -> reports error, 0 meters and nil pace
        env.fault = .locationDenied
        var locationErrors: [String] = []
        var locationDeniedSamples: [WorkoutSample] = []
        try await env.tracker.start(
            id: UUID(),
            onSample: { locationDeniedSamples.append($0) },
            onError: { locationErrors.append($0) }
        )
        let gotLocDenied = await waitUntil(timeoutSeconds: 2.0) { !locationDeniedSamples.isEmpty }
        env.tracker.discard()
        XCTAssertFalse(locationErrors.isEmpty)
        XCTAssertTrue(gotLocDenied)
        let locSample = try XCTUnwrap(locationDeniedSamples.last)
        XCTAssertEqual(locSample.meters, 0)
        XCTAssertNil(locSample.paceSecondsPerKm)
    }

    func testSimulatedSyncQueuesWhileOfflineAndFlushesOnReconnect() throws {
        let env = SimulatorEnvironment()
        let seedRecord = try XCTUnwrap(SimulatorEnvironment.seedRecords().first)
        var receivedRecords: [Record] = []
        var syncErrors: [String] = []

        env.sync.onError = { syncErrors.append($0) }
        env.sync.isStored = { id in receivedRecords.contains { $0.id == id } }
        env.sync.connect(onPlans: { _ in true }, onRecord: { receivedRecords.append($0) })

        // Go offline: plans, outgoing records, and incoming records must queue
        env.isDisconnected = true
        env.sync.sendPlans([Plan.presets[0]])
        env.sync.sendRecord(seedRecord)
        env.sync.simulateIncomingWatchRecord(seedRecord)

        XCTAssertEqual(env.sync.deliveredPlansCount, 0)
        XCTAssertEqual(env.sync.deliveredOutgoingRecordsCount, 0)
        XCTAssertTrue(receivedRecords.isEmpty)
        XCTAssertFalse(syncErrors.isEmpty)

        // Reconnect: SimulatorEnvironment.isDisconnected didSet flushes all queues
        env.isDisconnected = false
        XCTAssertEqual(env.sync.deliveredPlansCount, 1)
        XCTAssertEqual(env.sync.deliveredOutgoingRecordsCount, 1)
        XCTAssertEqual(receivedRecords.count, 1)
        XCTAssertEqual(receivedRecords[0].id, seedRecord.id)
    }
    #endif

    // MARK: - 17. RunFormat & RunTheme Helpers

    func testRunFormatAndRunThemeHelpers() {
        // Clock formatting including >= 3600s (H:MM:SS)
        XCTAssertEqual(RunFormat.clock(0), "0:00")
        XCTAssertEqual(RunFormat.clock(65), "1:05")
        XCTAssertEqual(RunFormat.clock(3599), "59:59")
        XCTAssertEqual(RunFormat.clock(3600), "1:00:00")
        XCTAssertEqual(RunFormat.clock(3661), "1:01:01")
        XCTAssertEqual(RunFormat.clock(-5), "—")
        XCTAssertEqual(RunFormat.clock(.nan), "—")
        XCTAssertEqual(RunFormat.clock(.infinity), "—")

        // Pace formatting (/km vs /mi)
        XCTAssertEqual(RunFormat.pace(240, miles: false), "4:00")
        XCTAssertEqual(RunFormat.pace(240, miles: true), "6:26")
        XCTAssertEqual(RunFormat.pace(nil, miles: false), "—")
        XCTAssertEqual(RunFormat.pace(0, miles: false), "—")
        XCTAssertEqual(RunFormat.pace(.nan, miles: true), "—")

        // Distance & goal formatting
        XCTAssertEqual(RunFormat.distance(1000, miles: false), "1.00 km")
        XCTAssertEqual(RunFormat.distance(RunFormat.metersPerMile, miles: true), "1.00 mi")
        XCTAssertEqual(RunFormat.distance(0, miles: false, showZero: false), "—")
        XCTAssertEqual(RunFormat.distance(0, miles: false, showZero: true), "0.00 km")
        XCTAssertEqual(RunFormat.goal(.time(90)), "1:30")
        XCTAssertEqual(RunFormat.goal(.distance(800)), "800 m")
        XCTAssertEqual(RunFormat.goal(.distance(1000)), "1 km")
        XCTAssertEqual(RunFormat.goal(.distance(1250)), "1.25 km")
        XCTAssertEqual(RunFormat.remainingDistanceNumber(999, miles: false), "999")
        XCTAssertEqual(RunFormat.remainingDistanceNumber(1000, miles: false), "1")
        XCTAssertEqual(RunFormat.remainingDistanceNumber(2499.6, miles: false), "2.5")
        XCTAssertEqual(RunFormat.goal(.distance(RunFormat.metersPerMile), miles: true), RunFormat.distance(RunFormat.metersPerMile, miles: true))
        XCTAssertEqual(RunFormat.remainingDistanceNumber(1, miles: true), 0.001.formatted(.number.precision(.fractionLength(3))))
        XCTAssertEqual(RunFormat.goal(.manual), "Manual")
        XCTAssertEqual(RunFormat.stageTitle(for: Step(stage: .walk, trigger: .manual)), "Walk back")
        XCTAssertEqual(RunFormat.stageTitle(for: Step(stage: .walk, trigger: .time(60))), "Walk")

        // Safe preset and custom symbol/hue lookup
        for preset in Plan.presets {
            XCTAssertFalse(RunTheme.symbol(for: preset, custom: false, watch: false).isEmpty)
            XCTAssertFalse(RunTheme.symbol(for: preset, custom: false, watch: true).isEmpty)
        }
        let customPlan = Plan(name: "Custom", steps: [Step(stage: .hard, trigger: .time(60))])
        XCTAssertEqual(RunTheme.symbol(for: customPlan, custom: true, watch: false), "list.bullet")
        XCTAssertEqual(RunTheme.symbol(for: customPlan, custom: true, watch: true), "bookmark.fill")
        XCTAssertEqual(RunTheme.hue(for: customPlan, custom: true), RunTheme.lime)

        // Unknown non-preset plan falls back safely without crashing
        XCTAssertEqual(RunTheme.symbol(for: customPlan, custom: false, watch: false), "list.bullet")
        XCTAssertEqual(RunTheme.symbol(for: customPlan, custom: false, watch: true), "figure.run")
        XCTAssertEqual(RunTheme.hue(for: customPlan, custom: false), .yellow)
    }

    // MARK: - 18. Health Finish Failure & Summary Dismissal

    func testTrackerFinishFailureSurfacesErrorWhileRetainingLocalHistory() async {
        let fixture = makeFixture()
        let plan = Plan(name: "Finish Error", steps: [Step(stage: .hard, trigger: .time(10))], rounds: 1)
        fixture.tracker.finishError = NSError(
            domain: "IntervalRunTests",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "Health store unavailable"]
        )

        await startAndCompleteCountdown(fixture, plan: plan)
        await advanceSeconds(fixture, count: 10, stepSize: 5)

        let settled = await waitUntil { !fixture.coach.busy && fixture.tracker.finishCount == 1 }
        XCTAssertTrue(settled)
        XCTAssertNil(fixture.coach.engine)
        XCTAssertNotNil(fixture.coach.selected)
        XCTAssertEqual(fixture.coach.history.count, 1)
        XCTAssertEqual(fixture.coach.error, "Health save failed. Health store unavailable")
    }

    func testDismissSummaryClearsSelectedAndInsertsMissingRecordWithoutDuplicates() {
        let fixture = makeFixture()
        let plan = Plan(name: "Summary Check", steps: [Step(stage: .hard, trigger: .time(30))], rounds: 1)
        var engine = Engine(plan: plan)
        engine.update(elapsed: 30, meters: 120)
        XCTAssertTrue(engine.finished)

        let record = Record(
            id: UUID(),
            date: Date(),
            engine: engine,
            heart: [162],
            averageHeart: 162,
            energy: 14,
            samples: [160, 164]
        )

        // When selected is not yet in history, dismissSummary inserts it and clears selected.
        fixture.coach.selected = record
        fixture.coach.dismissSummary()
        XCTAssertNil(fixture.coach.selected)
        XCTAssertEqual(fixture.coach.history.count, 1)
        XCTAssertEqual(fixture.coach.history.first?.id, record.id)

        // When selected is already in history, dismissSummary clears selected without duplicating.
        fixture.coach.selected = record
        fixture.coach.dismissSummary()
        XCTAssertNil(fixture.coach.selected)
        XCTAssertEqual(fixture.coach.history.count, 1)
    }

    // MARK: - 18. Speech and tone fallback

    func testPublicBuildUsesSynthesizedCues() {
        XCTAssertEqual(Cues.bundledPhraseCount, 0)
        XCTAssertNil(Cues.resolvedSFXURL(for: .startHard))
        XCTAssertNil(Cues.resolvedVoiceURLs(for: "Run hard for 1 minute"))
    }

    func testRealCuesPlaybackAndStopAcrossAllCueKindsDoesNotCrash() {
        let cues = Cues()
        let kinds: [CueKind] = [
            .countdown, .warning, .startHard, .startRecovery,
            .startWarmup, .pause, .resume, .complete
        ]

        // Regression test for TestFlight 1.0.0 (1) SIGTRAP + bundled ElevenLabs sequential queue playback.
        for kind in kinds {
            cues.play("3", kind: kind, voice: false, tones: true, haptics: true)
            cues.play("Round 1 of 4. Run hard for 4 minutes", kind: kind, voice: true, tones: true, haptics: false)
            cues.play("Last round. Run hard for 1000 meters", kind: kind, voice: true, tones: false, haptics: true)
        }
        // Also exercise the AVSpeechSynthesizer fallback path for unmapped custom phrases.
        cues.play("Run hard for 37 seconds", kind: .startHard, voice: true, tones: true, haptics: false)
        cues.stop()
    }
}

// MARK: - Deterministic Test Doubles

@MainActor
final class MockTracker: WorkoutTracking {
    var onInterrupted: (() -> Void)?
    var onResumed: (() -> Void)?
    var onTerminated: ((String) -> Void)?

    var authorizeError: Error?
    var prepareError: Error?
    var startError: Error?
    var finishError: Error?
    var suspendAuthorize = false

    private(set) var authorizeCount = 0
    private(set) var prepareCount = 0
    private(set) var startCount = 0
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    private(set) var finishCount = 0
    private(set) var discardCount = 0
    private(set) var stageChanges: [Stage] = []

    private var onSample: (@MainActor (WorkoutSample) -> Void)?
    private var onError: (@MainActor (String) -> Void)?
    private var authorizeContinuation: CheckedContinuation<Void, Error>?

    var isWaitingInAuthorize: Bool { authorizeContinuation != nil }

    func authorize() async throws {
        authorizeCount += 1
        if suspendAuthorize {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    self.authorizeContinuation = continuation
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancelPendingAuthorize()
                }
            }
        }
        if let authorizeError { throw authorizeError }
    }

    func cancelPendingAuthorize() {
        let continuation = authorizeContinuation
        authorizeContinuation = nil
        continuation?.resume(throwing: CancellationError())
    }

    func prepare() throws {
        prepareCount += 1
        if let prepareError { throw prepareError }
    }

    func start(
        id: UUID,
        onSample: @escaping @MainActor (WorkoutSample) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) async throws {
        _ = id
        startCount += 1
        if let startError { throw startError }
        self.onSample = onSample
        self.onError = onError
    }

    func emit(_ sample: WorkoutSample) {
        onSample?(sample)
    }

    func pause() { pauseCount += 1 }
    func resume() { resumeCount += 1 }
    func finish() async throws {
        finishCount += 1
        if let finishError { throw finishError }
    }
    func discard() { discardCount += 1 }

    func stageDidChange(_ stage: Stage?) {
        if let stage { stageChanges.append(stage) }
    }
}

@MainActor
final class MockCues: CuePlaying {
    struct Event: Equatable {
        let message: String
        let kind: CueKind
    }

    var events: [Event] = []
    private(set) var stopCount = 0

    func play(_ message: String, kind: CueKind, voice: Bool, tones: Bool, haptics: Bool) {
        _ = (voice, tones, haptics)
        events.append(Event(message: message, kind: kind))
    }

    func stop() {
        stopCount += 1
    }
}

@MainActor
final class MockSync: DeviceSyncing {
    var onError: ((String) -> Void)?
    var isStored: ((UUID) -> Bool)?

    private var onPlansHandler: (([Plan]) -> Bool)?
    private var onRecordHandler: ((Record) -> Void)?
    private(set) var sentPlansHistory: [[Plan]] = []
    private(set) var sentRecords: [Record] = []

    func connect(onPlans: @escaping ([Plan]) -> Bool, onRecord: @escaping (Record) -> Void) {
        self.onPlansHandler = onPlans
        self.onRecordHandler = onRecord
    }

    func sendPlans(_ plans: [Plan]) {
        sentPlansHistory.append(plans)
    }

    func sendRecord(_ record: Record) {
        sentRecords.append(record)
    }

    func deliverIncomingRecord(_ record: Record) {
        onRecordHandler?(record)
    }
}

@MainActor
final class MockClock: RunClock {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    var now: ContinuousClock.Instant = .now
    var speed: Double = 1.0
    private var waiters: [Waiter] = []
    private(set) var totalSleepsStarted = 0

    var hasWaiter: Bool { !waiters.isEmpty }

    func sleep(for duration: Duration) async throws {
        _ = duration
        try Task.checkCancellation()
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.totalSleepsStarted += 1
                self.waiters.append(Waiter(id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(id: waiterID)
            }
        }
    }

    func advanceAndResumeNext(by duration: Duration) {
        now = now.advanced(by: duration)
        guard !waiters.isEmpty else { return }
        let next = waiters.removeFirst()
        next.continuation.resume()
    }

    func advanceWithoutResuming(by duration: Duration) {
        now = now.advanced(by: duration)
    }

    func cancelAll() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.continuation.resume(throwing: CancellationError())
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }
}
