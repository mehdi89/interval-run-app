import XCTest
import RunCore
@testable import IntervalRun

final class OverviewTests: XCTestCase {
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: "America/New_York")!
        return result
    }

    private var today: Date {
        // This seven-day window includes the jump to daylight saving time.
        calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))!
    }

    private func record(_ day: Int, _ meters: Double, seconds: Int = 600, mock: Bool = false) -> Record {
        let date = calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: today))!
        var engine = Engine(plan: Plan(name: "Run", steps: [.init(stage: .hard, trigger: .time(seconds))]))
        engine.update(elapsed: Double(seconds), meters: meters)
        return Record(id: UUID(), date: date, engine: engine, heart: [], averageHeart: nil,
                      energy: nil, samples: [], isSimulated: mock)
    }

    func testPeriodWeightedPaceCalendarAndMissingDistance() {
        let data = RunOverview([record(-7, 1000), record(-6, 2000), record(-1, 0), record(0, 1000),
                                record(0, 5000, mock: true), record(1, 4000)],
                               period: .days, now: today, calendar: calendar)
        XCTAssertFalse(data.simulated)
        XCTAssertEqual(data.buckets.map(\.meters), [2000, 0, 0, 0, 0, 0, 1000])
        XCTAssertEqual(data.runs, 3)
        XCTAssertEqual(data.measured, 2)
        XCTAssertEqual(data.seconds, 1800)
        XCTAssertEqual(data.meters, 3000)
        XCTAssertEqual(data.pace, 400)
        XCTAssertEqual(RunFormat.pace(data.pace, miles: true), "10:44")
        XCTAssertNil(RunOverview([record(-1, 0)], period: .days, now: today, calendar: calendar).pace)
        XCTAssertEqual(RunOverview([], period: .weeks).runs, 0)
    }

    func testFourRollingWeeksAndTwelveCalendarMonths() {
        let records = [-28, -27, -21, -20, -14, -7, 0].map { record($0, 1000) }
        let four = RunOverview(records, period: .weeks, now: today, calendar: calendar)
        XCTAssertEqual(four.buckets.map(\.runs), [2, 2, 1, 1])
        XCTAssertEqual(four.meters, 6000)
        let year = RunOverview([record(-344, 1000), record(-343, 2000), record(0, 3000)],
                               period: .months, now: today, calendar: calendar)
        XCTAssertEqual(year.buckets.count, 12)
        XCTAssertEqual(year.buckets.first?.meters, 2000)
        XCTAssertEqual(year.buckets.last?.meters, 3000)
        XCTAssertEqual(year.runs, 2)
    }

    func testEffortUsesOnlyCompletedMatchingRepeatsAndActualActiveTime() throws {
        let hard = Step(stage: .hard, trigger: .time(60))
        let plan = Plan(name: "Mixed", steps: [hard, Step(stage: .easy, trigger: .time(60)),
                                               Step(stage: .hard, trigger: .time(30)), hard, hard])
        var engine = Engine(plan: plan)
        engine.update(elapsed: 60, meters: 200)
        engine.update(elapsed: 120, meters: 300)
        engine.update(elapsed: 150, meters: 350)
        engine.update(elapsed: 160, meters: 400)
        engine.next()
        let step = try XCTUnwrap(engine.current)
        XCTAssertNil(LiveEffort(engine: engine, step: step, currentPace: 320).average)
        engine.update(elapsed: 180, meters: 450)
        let live = LiveEffort(engine: engine, step: step, currentPace: 320)
        XCTAssertEqual(live.previous, 300)
        XCTAssertEqual(live.average, 400)
        XCTAssertEqual(live.durations.map(\.seconds), [120, 60])
        XCTAssertNil(LiveEffort(engine: engine, step: step, currentPace: nil).average)
    }

    @MainActor func testGoalTimeAndStatusAreSeparateFromDistance() {
        var goal = RunGoal()
        goal.aim = .time
        goal.targetSeconds = 3600
        var schedule = TrainingSchedule(goal: goal, paused: true)
        XCTAssertEqual(HistoryGoal.goalDetail(goal, plan: schedule), "Paused · Target 1:00:00")
        schedule.reached = true
        XCTAssertEqual(HistoryGoal.goalDetail(goal, plan: schedule), "Goal reached · Target 1:00:00")
        goal.aim = .finish
        XCTAssertEqual(HistoryGoal.goalDetail(goal, plan: schedule), "Goal reached · Finish comfortably")
    }

    func testLiveComparisonMatchesDisplayedSeconds() {
        XCTAssertEqual(RunFormat.paceChange(from: 286.6, to: 261.4, miles: false, compareDisplayedValues: true), "26 sec/km faster")
        XCTAssertEqual(RunFormat.paceChange(from: 300, to: 250, miles: true, compareDisplayedValues: true), "81 sec/mi faster")
        XCTAssertEqual(RunFormat.paceChange(from: 300, to: 250, miles: true), "80 sec/mi faster")
    }

    func testImplausibleRecordedDistanceDoesNotBecomeAComparison() throws {
        let step = Step(stage: .hard, trigger: .time(60))
        for distance in [1.0, 900.0] {
            var engine = Engine(plan: Plan(name: "Signal loss", steps: [step, step]))
            engine.update(elapsed: 60, meters: distance)
            engine.update(elapsed: 80, meters: distance + 50)
            let effort = LiveEffort(engine: engine, step: try XCTUnwrap(engine.current), currentPace: 400)
            XCTAssertNil(effort.previous)
            XCTAssertEqual(effort.average, 400)
        }
    }

    func testDistanceRepeatsAndManualEfforts() throws {
        let step = Step(stage: .hard, trigger: .distance(1000))
        var engine = Engine(plan: Plan(name: "Distance", steps: [step, step]))
        engine.update(elapsed: 350, meters: 1000)
        engine.update(elapsed: 400, meters: 1125)
        let effort = LiveEffort(engine: engine, step: try XCTUnwrap(engine.current), currentPace: 380)
        XCTAssertEqual(effort.previous, 350)
        XCTAssertEqual(effort.average, 400)
        let manual = Step(stage: .hard, trigger: .manual)
        engine = Engine(plan: Plan(name: "Open", steps: [manual, manual]))
        engine.update(elapsed: 150, meters: 500)
        engine.next()
        XCTAssertNil(LiveEffort(engine: engine, step: try XCTUnwrap(engine.current), currentPace: 300).previous)
    }

    func testPulseWindowNeverJoinsSeparateEffortsGapsOrPauses() {
        var trace = RunTrace()
        trace.pulses = [0, 24, 31, 45, 56, 60, 60, 65, 80, 95].map { .init(elapsed: $0, bpm: 120 + $0) }
        func times(_ elapsed: Double, _ seconds: Double) -> [Double] {
            trace.recentPulses(elapsed: elapsed, intervalSeconds: seconds).map(\.elapsed)
        }
        XCTAssertEqual(times(80, 80), [24, 31, 45, 56, 60, 65, 80])
        XCTAssertEqual(times(80, 22), [60, 65, 80])
        XCTAssertEqual(times(40, 40), [24, 31])
        XCTAssertTrue(times(116, 116).isEmpty)
        trace.pauses = [.init(elapsed: 65, meters: 200, duration: 30)]
        XCTAssertTrue(times(65, 65).isEmpty)
        XCTAssertEqual(times(95, 95), [80, 95])
    }
}
