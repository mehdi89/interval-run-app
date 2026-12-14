import XCTest
import Foundation
@testable import RunCore

final class MetricsTests: XCTestCase {
    func testPyramidReportSeparatesFinishFromMatchedEfforts() throws {
        var engine = Engine(plan: Plan.presets[5])
        let paces = [370, 420, 338, 480, 354, 600, 403, 450, 326]
        for pace in paces {
            guard case let .time(seconds) = engine.current?.trigger else { return XCTFail("Missing step") }
            engine.update(elapsed: engine.elapsed + Double(seconds),
                          meters: engine.meters + Double(seconds * 1000) / Double(pace))
        }
        let metrics = WorkoutMetrics(engine: engine)
        XCTAssertEqual(metrics.completedEasyCount, 4)
        let easyDistance = 30.0/420 + 60.0/480 + 90.0/600 + 60.0/450
        XCTAssertEqual(try XCTUnwrap(metrics.averageEasyPace), 240 / easyDistance, accuracy: 0.001)
        XCTAssertEqual(metrics.finishChange?.secondsFaster.rounded(), 44)
        XCTAssertEqual(metrics.matchedEfforts.map(\.trigger), [.time(60), .time(120)])
        XCTAssertEqual(metrics.matchedEfforts.map { $0.secondsFaster.rounded() }, [44, -65])
        XCTAssertEqual(metrics.matchedEfforts[1].percentChange, 19.23, accuracy: 0.01)
    }

    func testEasyPaceExcludesWalkAndPartialAndHandlesMissingData() {
        var engine = Engine(plan: Plan(name: "Mixed", steps: [
            Step(stage: .easy, trigger: .time(30)), Step(stage: .walk, trigger: .time(30)),
            Step(stage: .easy, trigger: .time(60)), Step(stage: .easy, trigger: .time(30))
        ]))
        engine.update(elapsed: 30, meters: 60)
        engine.update(elapsed: 60, meters: 80)
        engine.update(elapsed: 80, meters: 110)
        engine.next()
        XCTAssertEqual(WorkoutMetrics(engine: engine).averageEasyPace, 500)
        XCTAssertEqual(WorkoutMetrics(engine: engine).averageWalkPace, 1500)
        XCTAssertEqual(WorkoutMetrics(engine: engine).completedWalkCount, 1)
        engine.update(elapsed: 110, meters: 110)
        XCTAssertNil(WorkoutMetrics(engine: engine).averageEasyPace)
        XCTAssertNil(WorkoutMetrics(engine: engine).finishChange)
    }

    func testMetricsStructuredCompleteRunDistanceWeightedPace() {
        // Two unequal hard efforts:
        // Hard 1: 400m in 100s -> 250 s/km
        // Easy 1: 100m in 60s
        // Hard 2: 1000m in 300s -> 300 s/km
        // Distance-weighted average hard pace = (100 + 300) * 1000 / (400 + 1000) = 400_000 / 1400 = 285.7142857 s/km
        // (Arithmetic mean would wrongly be 275 s/km)
        let plan = Plan(name: "Weighted", steps: [
            Step(stage: .hard, trigger: .distance(400)),
            Step(stage: .easy, trigger: .time(60)),
            Step(stage: .hard, trigger: .distance(1000))
        ])
        var engine = Engine(plan: plan)
        engine.update(elapsed: 100, meters: 400)
        engine.update(elapsed: 160, meters: 500)
        engine.update(elapsed: 460, meters: 1500)

        let metrics = WorkoutMetrics(engine: engine)
        XCTAssertEqual(metrics.completedHardCount, 2)
        XCTAssertEqual(metrics.expectedHardCount, 2)
        XCTAssertEqual(metrics.averageHardPace ?? -1, 400_000.0 / 1400.0, accuracy: 0.0001)
        XCTAssertEqual(metrics.paceSpread ?? -1, 50.0, accuracy: 0.0001)
        XCTAssertTrue(metrics.isComparable)
        XCTAssertTrue(metrics.isCompletedAsPlanned)
    }

    func testMetricsNilPaceWhenEmptyOrMissingDistanceOrTime() {
        let plan = Plan(name: "TwoHard", steps: [
            Step(stage: .hard, trigger: .time(60)),
            Step(stage: .hard, trigger: .time(60))
        ])

        // 0 completed splits
        let emptyMetrics = WorkoutMetrics(engine: Engine(plan: plan))
        XCTAssertEqual(emptyMetrics.completedHardCount, 0)
        XCTAssertEqual(emptyMetrics.expectedHardCount, 2)
        XCTAssertNil(emptyMetrics.averageHardPace)
        XCTAssertNil(emptyMetrics.paceSpread)
        XCTAssertFalse(emptyMetrics.isComparable)
        XCTAssertFalse(emptyMetrics.isCompletedAsPlanned)

        // First hard split has distance, second hard split has 0 meters (indoor/no GPS)
        var engine = Engine(plan: plan)
        engine.update(elapsed: 60, meters: 250)
        engine.update(elapsed: 120, meters: 250) // 0 meters on split 2
        let metrics = WorkoutMetrics(engine: engine)
        XCTAssertEqual(metrics.completedHardCount, 2)
        XCTAssertNil(metrics.averageHardPace)
        XCTAssertNil(metrics.paceSpread) // only 1 valid hard split pace
        XCTAssertFalse(metrics.isComparable)
        XCTAssertTrue(metrics.isCompletedAsPlanned)
    }

    func testMetricsPaceSpreadRequiresAtLeastTwoValidHardSplits() {
        let oneHard = Plan(name: "One", steps: [Step(stage: .hard, trigger: .time(60))])
        var e1 = Engine(plan: oneHard)
        e1.update(elapsed: 60, meters: 250)
        let m1 = WorkoutMetrics(engine: e1)
        XCTAssertEqual(m1.averageHardPace ?? -1, 240.0, accuracy: 0.001)
        XCTAssertNil(m1.paceSpread)

        // Two equal paces -> spread 0
        let twoHard = Plan(name: "Two", steps: [Step(stage: .hard, trigger: .time(60))], rounds: 2, finalRecovery: true)
        var e2 = Engine(plan: twoHard)
        e2.update(elapsed: 60, meters: 250)
        e2.update(elapsed: 120, meters: 500)
        let m2 = WorkoutMetrics(engine: e2)
        XCTAssertEqual(m2.paceSpread ?? -1, 0.0, accuracy: 0.001)

        // Partial (skipped) hard split excluded from paceSpread
        var e3 = Engine(plan: twoHard)
        e3.update(elapsed: 60, meters: 250) // completed
        e3.update(elapsed: 90, meters: 400) // partial 30s, 150m
        e3.finish()
        let m3 = WorkoutMetrics(engine: e3)
        XCTAssertEqual(m3.completedHardCount, 1)
        XCTAssertNil(m3.paceSpread)
        XCTAssertFalse(m3.isComparable)
        XCTAssertFalse(m3.isCompletedAsPlanned)
    }

    func testMetricsHeartRateAveragesHardAndRecovery() {
        let plan = Plan(name: "HR", steps: [
            Step(stage: .hard, trigger: .time(60)),
            Step(stage: .easy, trigger: .time(60)),
            Step(stage: .hard, trigger: .time(60)),
            Step(stage: .walk, trigger: .time(60)),
            Step(stage: .hard, trigger: .time(60))
        ], warmup: 60, cooldown: 60)

        var engine = Engine(plan: plan)
        engine.update(elapsed: 60, meters: 100)  // 0: warmup
        engine.update(elapsed: 120, meters: 350) // 1: hard (completed)
        engine.update(elapsed: 180, meters: 500) // 2: easy (completed)
        engine.update(elapsed: 240, meters: 750) // 3: hard (completed)
        engine.update(elapsed: 300, meters: 820) // 4: walk (completed)
        engine.update(elapsed: 320, meters: 900) // 5: hard (partial!)
        engine.next()
        engine.update(elapsed: 380, meters: 1000) // 6: cooldown

        // HRs aligned to 7 splits: warmup=120, hard1=170, easy=140, hard2=180, walk=120, partialHard=190, cooldown=110
        let hrs: [Double?] = [120, 170, 140, 180, 120, 190, 110]
        let metrics = WorkoutMetrics(engine: engine, splitHeartRates: hrs)
        // Hard mean ignores warmup, cooldown, and partialHard (190)
        XCTAssertEqual(metrics.averageHardHeartRate ?? -1, 175.0, accuracy: 0.001)
        // Recovery mean averages easy (140) and walk (120)
        XCTAssertEqual(metrics.averageRecoveryHeartRate ?? -1, 130.0, accuracy: 0.001)

        // Missing, nil, non-finite, and zero HR entries are safely ignored
        let sparseHRs: [Double?] = [120, nil, .nan, 180, 0]
        let sparseMetrics = WorkoutMetrics(engine: engine, splitHeartRates: sparseHRs)
        XCTAssertEqual(sparseMetrics.averageHardHeartRate ?? -1, 180.0, accuracy: 0.001)
        XCTAssertNil(sparseMetrics.averageRecoveryHeartRate)
    }

    func testMetricsOpenPlanNotComparable() {
        var engine = Engine(plan: Plan.presets[4]) // Fartlek (open)
        engine.update(elapsed: 120, meters: 500) // hard manual
        engine.next()
        engine.update(elapsed: 180, meters: 600) // easy manual
        engine.next()
        engine.update(elapsed: 300, meters: 1100) // hard manual
        engine.finish()

        let metrics = WorkoutMetrics(engine: engine)
        XCTAssertEqual(metrics.completedHardCount, 2)
        XCTAssertNil(metrics.expectedHardCount)
        XCTAssertEqual(metrics.averageHardPace ?? -1, 240.0, accuracy: 0.001)
        XCTAssertEqual(metrics.paceSpread ?? -1, 0.0, accuracy: 0.001)
        XCTAssertFalse(metrics.isComparable)
        XCTAssertTrue(metrics.isCompletedAsPlanned)
    }

    func testMetricsEarlyCooldownVsCompletedAsPlanned() {
        var plan = Plan.presets[0] // Norwegian 4x4 (4 hard efforts)
        plan.cooldown = 300
        var engine = Engine(plan: plan)
        // Complete all 4 hard efforts and 3 recoveries -> enters natural cooldown at 1500s
        engine.update(elapsed: 1500, meters: 4500)
        XCTAssertEqual(engine.phase, .cooldown)
        // Finish early mid-cooldown
        engine.update(elapsed: 1560, meters: 4600)
        engine.finish()

        let metrics = WorkoutMetrics(engine: engine)
        XCTAssertEqual(metrics.completedHardCount, 4)
        XCTAssertEqual(metrics.expectedHardCount, 4)
        XCTAssertTrue(metrics.isComparable)
        XCTAssertFalse(metrics.isCompletedAsPlanned)
    }

    func testMetricsNestedAndMultiBlockExpectedHardCount() {
        let plan = Plan(name: "Nested", blocks: [
            .repeatBlock(rounds: 2, items: [
                .repeatBlock(rounds: 2, items: [
                    .step(Step(stage: .hard, trigger: .time(60))),
                    .step(Step(stage: .easy, trigger: .time(30)))
                ], finalRecovery: false),
                .step(Step(stage: .walk, trigger: .time(60)))
            ], finalRecovery: false)
        ])
        // 4 hard intervals total; 300s total duration (2*(60+30+60) + 60 = 360s)
        var engine = Engine(plan: plan)
        engine.update(elapsed: 60, meters: 250)  // hard 1
        engine.update(elapsed: 90, meters: 320)  // easy
        engine.update(elapsed: 150, meters: 570) // hard 2
        engine.update(elapsed: 210, meters: 630) // walk
        engine.update(elapsed: 270, meters: 880) // hard 3
        engine.update(elapsed: 300, meters: 950) // easy
        engine.update(elapsed: 360, meters: 1200) // hard 4

        let metrics = WorkoutMetrics(engine: engine)
        XCTAssertEqual(metrics.completedHardCount, 4)
        XCTAssertEqual(metrics.expectedHardCount, 4)
        XCTAssertEqual(metrics.averageHardPace ?? -1, 240.0, accuracy: 0.001)
        XCTAssertTrue(metrics.isComparable)
        XCTAssertTrue(metrics.isCompletedAsPlanned)
    }

    func testMetricsPaceDeltaKilometersAndMiles() {
        let plan = Plan(name: "1k", steps: [Step(stage: .hard, trigger: .distance(1000))])

        var slow = Engine(plan: plan)
        slow.update(elapsed: 270, meters: 1000) // 270 s/km

        var fast = Engine(plan: plan)
        fast.update(elapsed: 250, meters: 1000) // 250 s/km

        let baseline = WorkoutMetrics(engine: slow)
        let improved = WorkoutMetrics(engine: fast)

        // Faster than baseline -> positive delta
        XCTAssertEqual(improved.paceDelta(from: baseline, miles: false) ?? -999, 20.0, accuracy: 0.0001)
        XCTAssertEqual(improved.paceDelta(from: baseline, miles: true) ?? -999, 20.0 * 1.609344, accuracy: 0.0001)

        // Slower than baseline -> negative delta
        XCTAssertEqual(baseline.paceDelta(from: improved, miles: false) ?? 999, -20.0, accuracy: 0.0001)

        // Same pace -> 0
        XCTAssertEqual(improved.paceDelta(from: improved, miles: false) ?? 999, 0.0, accuracy: 0.0001)

        // Missing pace -> nil
        let noPace = WorkoutMetrics(engine: Engine(plan: plan))
        XCTAssertNil(improved.paceDelta(from: noPace))
        XCTAssertNil(noPace.paceDelta(from: improved))
    }

    func testSplitPaceSecondsPerKmEdgeCases() {
        let step = Step(stage: .hard, trigger: .time(60))
        XCTAssertEqual(
            WorkoutMetrics.splitPaceSecondsPerKm(Split(step: step, seconds: 60, meters: 250, completed: true)) ?? -1,
            240.0,
            accuracy: 0.001
        )
        XCTAssertNil(WorkoutMetrics.splitPaceSecondsPerKm(Split(step: step, seconds: 60, meters: 0, completed: true)))
        XCTAssertNil(WorkoutMetrics.splitPaceSecondsPerKm(Split(step: step, seconds: 0, meters: 250, completed: true)))
        XCTAssertNil(WorkoutMetrics.splitPaceSecondsPerKm(Split(step: step, seconds: -10, meters: 250, completed: true)))
        XCTAssertNil(WorkoutMetrics.splitPaceSecondsPerKm(Split(step: step, seconds: .nan, meters: 250, completed: true)))
        XCTAssertNil(WorkoutMetrics.splitPaceSecondsPerKm(Split(step: step, seconds: 60, meters: .infinity, completed: true)))
    }

    func testMetricsEasyOnlyAndInvalidPlanNotComparable() {
        let easyOnly = Plan(name: "Recovery", steps: [Step(stage: .easy, trigger: .time(300))])
        var e = Engine(plan: easyOnly)
        e.update(elapsed: 300, meters: 800)
        let m = WorkoutMetrics(engine: e, splitHeartRates: [132])
        XCTAssertEqual(m.completedHardCount, 0)
        XCTAssertEqual(m.expectedHardCount, 0)
        XCTAssertNil(m.averageHardPace)
        XCTAssertNil(m.paceSpread)
        XCTAssertNil(m.averageHardHeartRate)
        XCTAssertEqual(m.averageRecoveryHeartRate ?? -1, 132.0, accuracy: 0.001)
        XCTAssertFalse(m.isComparable)
        XCTAssertTrue(m.isCompletedAsPlanned)

        let invalid = Engine(plan: Plan(name: "", steps: []))
        let invalidMetrics = WorkoutMetrics(engine: invalid)
        XCTAssertEqual(invalidMetrics.completedHardCount, 0)
        XCTAssertEqual(invalidMetrics.expectedHardCount, 0)
        XCTAssertFalse(invalidMetrics.isComparable)
        XCTAssertFalse(invalidMetrics.isCompletedAsPlanned)
    }
}
