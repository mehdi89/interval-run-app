import XCTest
import Foundation
@testable import RunCore

final class EngineTests: XCTestCase {
    func testNorwegianWithBookendsAndOptionalFinalRecovery() {
        var plan = Plan.presets[0]
        XCTAssertEqual(plan.summary, "4 rounds · 25 min")
        plan.warmup = 600
        plan.cooldown = 300
        XCTAssertEqual(plan.summary, "4 rounds · 40 min")
        var e = Engine(plan: plan)
        XCTAssertEqual(e.current?.stage, .warmup)
        XCTAssertEqual(e.upcoming?.stage, .hard)
        e.update(elapsed: 1860, meters: 5000)
        XCTAssertEqual(e.round, 4)
        XCTAssertEqual(e.upcoming?.stage, .cooldown)
        e.update(elapsed: 2500, meters: 6000)
        XCTAssertTrue(e.finished)
        XCTAssertEqual(e.elapsed, 2400)
        XCTAssertEqual(e.results.count, 9)
        XCTAssertEqual(e.results.filter { $0.step.stage == .hard }.count, 4)
        plan.finalRecovery = true
        var longer = Engine(plan: plan)
        longer.update(elapsed: 3000, meters: 0)
        XCTAssertEqual(longer.elapsed, 2580)
        XCTAssertEqual(Plan.presets[0].warmup, 0)
    }

    func testHillWaitsUntilConfirmed() {
        var e = Engine(plan: Plan.presets[1])
        for round in 1...8 {
            XCTAssertEqual(e.round, round)
            e.update(elapsed: e.elapsed + 60, meters: e.meters + 180)
            if round < 8 {
                e.update(elapsed: e.elapsed + 240, meters: e.meters + 180)
                XCTAssertEqual(e.current?.trigger, .manual)
                XCTAssertEqual(e.seconds, 240)
                e.next()
            }
        }
        XCTAssertTrue(e.finished)
        XCTAssertEqual(e.results.count, 15)
        XCTAssertTrue(e.results.allSatisfy(\.completed))
    }

    func testThirtyThirtyDelayedSamplesAndIdempotentFinish() {
        var e = Engine(plan: Plan.presets[2])
        for t in stride(from: 0.0, to: 730, by: 11.7) {
            e.update(elapsed: t, meters: t * 3)
        }
        e.update(elapsed: 735, meters: 2205)
        XCTAssertEqual(e.results.count, 24)
        XCTAssertTrue(e.results.allSatisfy { $0.seconds == 30 })
        XCTAssertEqual(e.elapsed, 720)
        XCTAssertEqual(e.meters, 2160, accuracy: 0.001)
        let snapshot = e
        e.next()
        e.finish()
        e.update(elapsed: 760, meters: 2500)
        XCTAssertEqual(e, snapshot)
    }

    func testFiveKilometersExcludeWalking() {
        var e = Engine(plan: Plan.presets[3])
        for round in 1...5 {
            e.update(elapsed: e.elapsed + 310, meters: e.meters + 990)
            XCTAssertEqual(e.current?.stage, .hard)
            XCTAssertEqual(e.round, round)
            e.update(elapsed: e.elapsed + 3, meters: e.meters + 10)
            if round < 5 {
                XCTAssertEqual(e.current?.stage, .walk)
                e.update(elapsed: e.elapsed + 60, meters: e.meters + 80)
                XCTAssertEqual(e.distance, 0)
            }
        }
        XCTAssertEqual(e.meters, 5320)
        XCTAssertEqual(e.results.count, 9)
        XCTAssertTrue(e.finished)
    }

    func testOpenSwitchesUntilCooldown() {
        var plan = Plan.presets[4]
        plan.cooldown = 120
        var e = Engine(plan: plan)
        for i in 0..<41 {
            e.update(elapsed: e.elapsed + 100, meters: e.meters + 150)
            XCTAssertEqual(e.current?.stage, i.isMultiple(of: 2) ? .hard : .easy)
            XCTAssertEqual(e.upcoming?.stage, i.isMultiple(of: 2) ? .easy : .hard)
            if i < 40 { e.next() }
        }
        e.beginCooldown()
        XCTAssertEqual(e.current?.stage, .cooldown)
        XCTAssertNil(e.upcoming)
        e.update(elapsed: e.elapsed + 120, meters: e.meters + 100)
        XCTAssertTrue(e.finished)
    }

    func testPyramid() {
        var e = Engine(plan: Plan.presets[5])
        e.update(elapsed: 900, meters: 500)
        XCTAssertEqual(e.results.map(\.seconds), [60, 30, 120, 60, 180, 90, 120, 60, 60])
        XCTAssertEqual(e.elapsed, 780)
    }

    func testMixedRepeatInterpolatesLastSampleAndPreservesOvershoot() {
        let plan = Plan(name: "Mixed", steps: [
            Step(stage: .hard, trigger: .distance(400)),
            Step(stage: .easy, trigger: .time(30)),
            Step(stage: .walk, trigger: .manual)
        ], rounds: 2, finalRecovery: false)
        var e = Engine(plan: plan)
        e.update(elapsed: 100, meters: 390)
        e.update(elapsed: 140, meters: 470)
        XCTAssertEqual(e.results.map(\.seconds), [105, 30])
        XCTAssertEqual(e.results.map(\.meters), [400, 60])
        XCTAssertEqual(e.seconds, 5)
        XCTAssertEqual(e.distance, 10)
        e.next()
        XCTAssertEqual(e.round, 2)
        e.update(elapsed: 300, meters: 870)
        e.update(elapsed: 330, meters: 910)
        XCTAssertTrue(e.finished)
        XCTAssertEqual(e.results.count, 5)
    }

    func testPauseInputsCheckpointAndStaleReadings() throws {
        var e = Engine(plan: Plan.presets[3])
        e.update(elapsed: 120, meters: 420)
        let bytes = try JSONEncoder().encode(e)
        var restored = try JSONDecoder().decode(Engine.self, from: bytes)
        // The recorder excludes paused movement and time. No wall clock is consulted.
        restored.update(elapsed: 120, meters: 420)
        restored.update(elapsed: 119, meters: 700)
        restored.update(elapsed: .nan, meters: 900)
        restored.update(elapsed: 120, meters: 410)
        XCTAssertEqual(restored, e)
        restored.update(elapsed: 310, meters: 1000)
        e.update(elapsed: 310, meters: 1000)
        XCTAssertEqual(restored, e)
        XCTAssertEqual(restored.index, 1)
        XCTAssertEqual(restored.current?.stage, .walk)
    }

    func testSkippedAndPartialEfforts() {
        var e = Engine(plan: Plan.presets[0])
        e.update(elapsed: 30, meters: 100)
        e.next()
        XCTAssertFalse(e.results[0].completed)
        e.update(elapsed: 250, meters: 530)
        e.finish()
        XCTAssertEqual(e.results.map(\.completed), [false, true, false])
        XCTAssertEqual(e.results.map(\.seconds), [30, 180, 40])
    }

    func testConfigurationIgnoresIdentityButChecksTargets() {
        let original = Plan.presets[0]
        var copy = original
        copy.name = "My version"
        copy.id = UUID()
        copy.steps[0].id = UUID()
        XCTAssertTrue(original.matches(copy))
        copy.steps[0].pace = 330
        XCTAssertFalse(original.matches(copy))
    }

    func testInvalidStepsNeverLoop() {
        for trigger in [Trigger.time(0), .time(-1), .distance(.infinity), .distance(0)] {
            var e = Engine(plan: Plan(name: "Bad", steps: [Step(stage: .hard, trigger: trigger)], open: true))
            XCTAssertTrue(e.finished)
            e.update(elapsed: 3600, meters: 1000)
            XCTAssertTrue(e.results.isEmpty)
        }
        XCTAssertTrue(Engine(plan: Plan(name: "Empty", steps: [])).finished)
    }

    // MARK: - Explicit Phase State Machine & Multi/Nested Blocks

    func testExplicitPhaseStateMachineTransitions() {
        var plan = Plan.presets[0] // 7 body steps
        plan.warmup = 300
        plan.cooldown = 180

        var e = Engine(plan: plan)
        XCTAssertEqual(e.phase, .warmup)
        XCTAssertFalse(e.finished)
        XCTAssertNil(e.bodyIndex)
        XCTAssertEqual(e.totalBodySteps, 7)
        XCTAssertTrue(e.repeatStack.isEmpty)
        XCTAssertEqual(e.round, 1)
        XCTAssertEqual(e.totalRounds, 1)
        XCTAssertFalse(e.completedAsPlanned)

        // Finish warmup -> enter body
        e.update(elapsed: 300, meters: 600)
        XCTAssertEqual(e.phase, .body)
        XCTAssertEqual(e.bodyIndex, 1)
        XCTAssertEqual(e.totalBodySteps, 7)
        XCTAssertEqual(e.round, 1)
        XCTAssertEqual(e.totalRounds, 4)
        XCTAssertEqual(e.repeatStack.count, 1)
        XCTAssertEqual(e.currentContext?.step.stage, .hard)

        // Finish all 7 body steps (1500s) -> enter cooldown at 1800s
        e.update(elapsed: 1800, meters: 4500)
        XCTAssertEqual(e.phase, .cooldown)
        XCTAssertNil(e.bodyIndex)
        XCTAssertTrue(e.repeatStack.isEmpty)
        XCTAssertNil(e.upcoming)

        // Finish cooldown -> finished at 1980s
        e.update(elapsed: 1980, meters: 4800)
        XCTAssertEqual(e.phase, .finished)
        XCTAssertTrue(e.finished)
        XCTAssertNil(e.current)
        XCTAssertNil(e.currentContext)
        XCTAssertNil(e.upcoming)
        XCTAssertNil(e.bodyIndex)
        XCTAssertTrue(e.completedAsPlanned)
    }

    func testNestedRepeatBlockExecutionAndRepeatStack() {
        let outerID = UUID()
        let innerID = UUID()
        let plan = Plan(name: "Nested Sets", blocks: [
            .repeatBlock(id: outerID, rounds: 2, items: [
                .repeatBlock(id: innerID, rounds: 3, items: [
                    .step(Step(stage: .hard, trigger: .time(60))),
                    .step(Step(stage: .easy, trigger: .time(30)))
                ], finalRecovery: false),
                .step(Step(stage: .walk, trigger: .time(120)))
            ], finalRecovery: false)
        ])

        var e = Engine(plan: plan)
        XCTAssertEqual(e.totalBodySteps, 11)

        var observedStacks: [[RepeatProgress]] = []
        var observedRounds: [(Int, Int)] = []
        var observedBodyIndices: [Int] = []

        while !e.finished {
            observedStacks.append(e.repeatStack)
            observedRounds.append((e.round, e.totalRounds))
            if let bi = e.bodyIndex { observedBodyIndices.append(bi) }
            guard let step = e.current, case .time(let duration) = step.trigger else {
                return XCTFail("Expected timed step")
            }
            e.update(elapsed: e.elapsed + Double(duration), meters: e.meters + Double(duration) * 3)
        }

        XCTAssertEqual(observedBodyIndices, Array(1...11))
        XCTAssertEqual(observedStacks[0], [
            RepeatProgress(blockID: outerID, round: 1, totalRounds: 2),
            RepeatProgress(blockID: innerID, round: 1, totalRounds: 3)
        ])
        XCTAssertEqual(observedRounds[0].0, 1)
        XCTAssertEqual(observedRounds[0].1, 3)

        // Index 5 is walk between set 1 and set 2
        XCTAssertEqual(observedStacks[5], [
            RepeatProgress(blockID: outerID, round: 1, totalRounds: 2)
        ])
        XCTAssertEqual(observedRounds[5].0, 1)
        XCTAssertEqual(observedRounds[5].1, 2)

        // Index 10 is final hard effort: set 2/2, inner rep 3/3
        XCTAssertEqual(observedStacks[10], [
            RepeatProgress(blockID: outerID, round: 2, totalRounds: 2),
            RepeatProgress(blockID: innerID, round: 3, totalRounds: 3)
        ])
        XCTAssertEqual(observedRounds[10].0, 3)
        XCTAssertEqual(observedRounds[10].1, 3)

        XCTAssertTrue(e.completedAsPlanned)
        XCTAssertEqual(e.results.count, 11)
        // Total duration: 6*60 + 4*30 + 1*120 = 600s
        XCTAssertEqual(e.elapsed, 600)
    }

    func testMultipleRepeatBlocksExecution() {
        let block1ID = UUID()
        let block2ID = UUID()
        let plan = Plan(name: "Two Blocks", blocks: [
            .repeatBlock(id: block1ID, rounds: 2, items: [
                .step(Step(stage: .hard, trigger: .time(60))),
                .step(Step(stage: .easy, trigger: .time(30)))
            ], finalRecovery: false),
            .step(Step(stage: .walk, trigger: .time(120))),
            .repeatBlock(id: block2ID, rounds: 2, items: [
                .step(Step(stage: .hard, trigger: .distance(200))),
                .step(Step(stage: .walk, trigger: .time(60)))
            ], finalRecovery: false)
        ])

        var e = Engine(plan: plan)
        XCTAssertEqual(e.totalBodySteps, 7)

        // Step 1..3: Block 1 (60 + 30 + 60 = 150s)
        XCTAssertEqual(e.repeatStack.first?.blockID, block1ID)
        e.update(elapsed: 150, meters: 500)

        // Step 4: Standalone walk (no enclosing repeat block)
        XCTAssertEqual(e.bodyIndex, 4)
        XCTAssertEqual(e.current?.stage, .walk)
        XCTAssertTrue(e.repeatStack.isEmpty)
        XCTAssertEqual(e.round, 1)
        XCTAssertEqual(e.totalRounds, 1)

        // Finish standalone walk -> enter Block 2
        e.update(elapsed: 270, meters: 620)
        XCTAssertEqual(e.bodyIndex, 5)
        XCTAssertEqual(e.repeatStack.first?.blockID, block2ID)
        XCTAssertEqual(e.round, 1)
        XCTAssertEqual(e.totalRounds, 2)

        // Finish Block 2: 200m hard, 60s walk, 200m hard
        e.update(elapsed: 310, meters: 820)
        XCTAssertEqual(e.current?.stage, .walk)
        e.update(elapsed: 370, meters: 880)
        XCTAssertEqual(e.round, 2)
        e.update(elapsed: 410, meters: 1080)
        XCTAssertTrue(e.finished)
        XCTAssertTrue(e.completedAsPlanned)
        XCTAssertEqual(e.results.count, 7)
    }

    // MARK: - Clock Accuracy, Delayed Callbacks, Pause/Resume, GPS

    func testClockAccuracyZeroDriftOverManyTinyTicks() {
        // 5 Hz sampling (0.2s ticks) over 12 rounds of 30/30 = 720s (3,600+ ticks)
        var e = Engine(plan: Plan.presets[2])
        for tick in 1...3650 {
            let t = Double(tick) * 0.2
            e.update(elapsed: t, meters: t * 3.5)
        }
        XCTAssertTrue(e.finished)
        XCTAssertTrue(e.completedAsPlanned)
        XCTAssertEqual(e.results.count, 24)
        XCTAssertEqual(e.elapsed, 720.0, accuracy: 1e-9)
        for split in e.results {
            XCTAssertEqual(split.seconds, 30.0, accuracy: 1e-9)
            XCTAssertEqual(split.meters, 105.0, accuracy: 1e-6)
        }
    }

    func testDelayedCallbackAcrossWarmupBodyAndCooldown() {
        var plan = Plan(name: "Short", steps: [
            Step(stage: .hard, trigger: .time(60)),
            Step(stage: .easy, trigger: .time(30))
        ], rounds: 2, finalRecovery: false, warmup: 120, cooldown: 90)
        // Total = 120 + (60 + 30 + 60) + 90 = 360s
        var e = Engine(plan: plan)
        e.update(elapsed: 500, meters: 1500) // constant speed 3 m/s
        XCTAssertTrue(e.finished)
        XCTAssertTrue(e.completedAsPlanned)
        XCTAssertEqual(e.elapsed, 360, accuracy: 1e-9)
        XCTAssertEqual(e.meters, 1080, accuracy: 1e-6)
        XCTAssertEqual(e.results.map(\.step.stage), [.warmup, .hard, .easy, .hard, .cooldown])
        XCTAssertEqual(e.results.map(\.seconds), [120, 60, 30, 60, 90])

        // Re-check with non-zero initial progress before delayed jump
        plan.cooldown = 0
        var e2 = Engine(plan: plan)
        e2.update(elapsed: 60, meters: 120) // half of warmup at 2 m/s
        e2.update(elapsed: 300, meters: 840) // 240s elapsed at 3 m/s -> crosses rest of warmup (60s), hard (60s), easy (30s), hard (60s)
        XCTAssertTrue(e2.finished)
        XCTAssertEqual(e2.results[0].meters, 120 + 60 * 3, accuracy: 1e-6)
        XCTAssertEqual(e2.results[1].meters, 60 * 3, accuracy: 1e-6)
        XCTAssertEqual(e2.results[2].meters, 30 * 3, accuracy: 1e-6)
        XCTAssertEqual(e2.results[3].meters, 60 * 3, accuracy: 1e-6)
    }

    func testPauseResumeMultipleCyclesPreservesSplitTiming() {
        let plan = Plan(name: "Mixed", steps: [
            Step(stage: .hard, trigger: .time(60)),
            Step(stage: .hard, trigger: .distance(400)),
            Step(stage: .walk, trigger: .manual)
        ])
        var e = Engine(plan: plan)
        e.update(elapsed: 25, meters: 100)
        // Simulate pause: repeated identical readings and stale lower readings
        for _ in 0..<5 {
            e.update(elapsed: 25, meters: 100)
            e.update(elapsed: 20, meters: 90)
        }
        XCTAssertEqual(e.seconds, 25)
        XCTAssertEqual(e.distance, 100)

        // Resume and finish timed step
        e.update(elapsed: 60, meters: 240)
        XCTAssertEqual(e.results.count, 1)
        XCTAssertEqual(e.results[0].seconds, 60)
        XCTAssertEqual(e.results[0].meters, 240)

        // Mid distance step + pause + resume
        e.update(elapsed: 110, meters: 440) // 200m into 400m
        e.update(elapsed: 110, meters: 440) // paused
        e.update(elapsed: 160, meters: 640) // reaches 400m exactly
        XCTAssertEqual(e.results.count, 2)
        XCTAssertEqual(e.results[1].seconds, 100)
        XCTAssertEqual(e.results[1].meters, 400)

        // Manual step + pause + resume + confirm
        e.update(elapsed: 200, meters: 680)
        e.update(elapsed: 200, meters: 680) // paused
        e.update(elapsed: 230, meters: 710)
        e.next()
        XCTAssertTrue(e.finished)
        XCTAssertTrue(e.completedAsPlanned)
        XCTAssertEqual(e.results[2].seconds, 70)
        XCTAssertEqual(e.results[2].meters, 70)
    }

    func testGPSDistanceThresholdsJitterAndRegressions() {
        let plan = Plan(name: "400s", steps: [
            Step(stage: .hard, trigger: .distance(400)),
            Step(stage: .hard, trigger: .distance(400))
        ])
        var e = Engine(plan: plan)
        e.update(elapsed: 50, meters: 200)
        // GPS regresses slightly while time advances
        e.update(elapsed: 60, meters: 195)
        XCTAssertEqual(e.meters, 200)
        XCTAssertEqual(e.elapsed, 60)
        // GPS jumps past first threshold by 50m
        e.update(elapsed: 110, meters: 450)
        XCTAssertEqual(e.results.count, 1)
        XCTAssertEqual(e.results[0].meters, 400, accuracy: 1e-9)
        // 200m to 450m is 250m in 50s -> 200m takes 40s -> boundary at 60 + 40 = 100s
        XCTAssertEqual(e.results[0].seconds, 100, accuracy: 1e-9)
        // Overshoot of 10s and 50m carried into second 400m step
        XCTAssertEqual(e.seconds, 10, accuracy: 1e-9)
        XCTAssertEqual(e.distance, 50, accuracy: 1e-9)
    }

    // MARK: - Cooldown & Finish Semantics

    func testBeginCooldownFromWarmupBodyAndCooldownStageBodyStep() {
        // 1. Body step that itself has stage == .cooldown should still allow beginCooldown()!
        let planWithCooldownStep = Plan(name: "CustomCD", blocks: [
            .step(Step(stage: .hard, trigger: .time(60))),
            .step(Step(stage: .cooldown, trigger: .time(120)))
        ], warmup: 60, cooldown: 300)

        var e = Engine(plan: planWithCooldownStep)
        e.update(elapsed: 120, meters: 300) // warmup (60) + hard (60) -> now on body .cooldown step
        XCTAssertEqual(e.phase, .body)
        XCTAssertEqual(e.current?.stage, .cooldown)

        e.update(elapsed: 140, meters: 340) // 20s into body .cooldown step
        e.beginCooldown()
        XCTAssertEqual(e.phase, .cooldown)
        XCTAssertEqual(e.current?.trigger, .time(300))
        XCTAssertNil(e.upcoming)
        XCTAssertEqual(e.results.count, 3)
        XCTAssertEqual(e.results[2].seconds, 20)
        XCTAssertFalse(e.results[2].completed)

        // Calling beginCooldown again while already in .cooldown is a no-op
        let snapshot = e
        e.beginCooldown()
        XCTAssertEqual(e, snapshot)

        e.update(elapsed: 440, meters: 900)
        XCTAssertTrue(e.finished)
        XCTAssertFalse(e.completedAsPlanned) // ended body early!

        // 2. beginCooldown() from warmup at 0s/0m emits no empty split
        var fromWarmup = Engine(plan: planWithCooldownStep)
        fromWarmup.beginCooldown()
        XCTAssertEqual(fromWarmup.phase, .cooldown)
        XCTAssertTrue(fromWarmup.results.isEmpty)
        fromWarmup.update(elapsed: 300, meters: 500)
        XCTAssertTrue(fromWarmup.finished)
        XCTAssertFalse(fromWarmup.completedAsPlanned)

        // 3. beginCooldown() when plan.cooldown == 0 delegates to finish()
        var noCD = Engine(plan: Plan.presets[0])
        noCD.update(elapsed: 50, meters: 150)
        noCD.beginCooldown()
        XCTAssertEqual(noCD.phase, .finished)
        XCTAssertTrue(noCD.finished)
        XCTAssertEqual(noCD.results.count, 1)
        XCTAssertFalse(noCD.results[0].completed)
        XCTAssertFalse(noCD.completedAsPlanned)
    }

    func testFinishBehaviorStructuredAndOpen() {
        // Structured finished immediately at 0s/0m -> no split, not completedAsPlanned
        var e1 = Engine(plan: Plan.presets[0])
        e1.finish()
        XCTAssertEqual(e1.phase, .finished)
        XCTAssertTrue(e1.finished)
        XCTAssertTrue(e1.results.isEmpty)
        XCTAssertFalse(e1.completedAsPlanned)

        // Structured whose final step is manual -> finishing after effort completes it
        let manualEnd = Plan(name: "ManualEnd", steps: [
            Step(stage: .hard, trigger: .time(60)),
            Step(stage: .walk, trigger: .manual)
        ], rounds: 1, finalRecovery: true)
        var e2 = Engine(plan: manualEnd)
        e2.update(elapsed: 60, meters: 250)
        e2.update(elapsed: 100, meters: 300)
        e2.finish()
        XCTAssertTrue(e2.finished)
        XCTAssertEqual(e2.results.count, 2)
        XCTAssertTrue(e2.results.allSatisfy(\.completed))
        XCTAssertTrue(e2.completedAsPlanned)

        // Open plan finished at 0s/0m -> empty results, not completedAsPlanned
        var openEmpty = Engine(plan: Plan.presets[4])
        openEmpty.finish()
        XCTAssertTrue(openEmpty.finished)
        XCTAssertTrue(openEmpty.results.isEmpty)
        XCTAssertFalse(openEmpty.completedAsPlanned)

        // Open plan finished after manual effort -> completedAsPlanned == true
        var openDone = Engine(plan: Plan.presets[4])
        openDone.update(elapsed: 120, meters: 400)
        openDone.finish()
        XCTAssertTrue(openDone.finished)
        XCTAssertEqual(openDone.results.count, 1)
        XCTAssertTrue(openDone.results[0].completed)
        XCTAssertTrue(openDone.completedAsPlanned)
    }

    func testOpenPlanRoundAndBodyIndexTracking() {
        var plan = Plan.presets[4] // 2 manual steps
        plan.cooldown = 60
        var e = Engine(plan: plan)
        XCTAssertNil(e.totalBodySteps)
        XCTAssertEqual(e.totalRounds, 1)

        // Cycle 1: positions 0, 1 -> round 1
        XCTAssertEqual(e.bodyIndex, 1)
        XCTAssertEqual(e.round, 1)
        e.update(elapsed: 30, meters: 100)
        e.next()
        XCTAssertEqual(e.bodyIndex, 2)
        XCTAssertEqual(e.round, 1)
        e.update(elapsed: 60, meters: 150)
        e.next()

        // Cycle 2: position 2 -> round 2
        XCTAssertEqual(e.bodyIndex, 3)
        XCTAssertEqual(e.round, 2)
        e.update(elapsed: 90, meters: 250)
        e.beginCooldown()
        XCTAssertEqual(e.phase, .cooldown)
        XCTAssertNil(e.bodyIndex)
        e.update(elapsed: 150, meters: 350)
        XCTAssertTrue(e.finished)
        XCTAssertTrue(e.completedAsPlanned)
    }

    // MARK: - NaN, Division-by-Zero, Huge Input & Cap Safety

    func testNaNInfinityAndHugeSampleSafety() {
        var e = Engine(plan: Plan.presets[3]) // Strong Kilometers
        e.update(elapsed: 60, meters: 200)
        let before = e

        // Non-finite and out-of-range elapsed readings rejected completely
        e.update(elapsed: .nan, meters: 300)
        e.update(elapsed: .infinity, meters: 300)
        e.update(elapsed: -.infinity, meters: 300)
        e.update(elapsed: Engine.maxSampleValue, meters: 300)
        e.update(elapsed: 1e15, meters: 300)
        e.update(elapsed: -10, meters: 300)
        XCTAssertEqual(e, before)

        // Non-finite or huge meters clamped to existing meters while valid time advances
        e.update(elapsed: 90, meters: .nan)
        XCTAssertEqual(e.elapsed, 90)
        XCTAssertEqual(e.meters, 200)
        e.update(elapsed: 100, meters: .infinity)
        XCTAssertEqual(e.elapsed, 100)
        XCTAssertEqual(e.meters, 200)
        e.update(elapsed: 110, meters: Engine.maxSampleValue)
        XCTAssertEqual(e.elapsed, 110)
        XCTAssertEqual(e.meters, 200)
        e.update(elapsed: 120, meters: -500)
        XCTAssertEqual(e.elapsed, 120)
        XCTAssertEqual(e.meters, 200)
    }

    func testDivisionByZeroGuardAtExactBoundary() throws {
        // Case 1: Distance crosses while dt == 0 (elapsed unchanged)
        let plan1 = Plan(name: "DistZeroDt", steps: [
            Step(stage: .hard, trigger: .distance(200)),
            Step(stage: .easy, trigger: .distance(200))
        ])
        var e1 = Engine(plan: plan1)
        e1.update(elapsed: 0, meters: 400)
        XCTAssertTrue(e1.finished)
        XCTAssertTrue(e1.elapsed.isFinite)
        XCTAssertTrue(e1.meters.isFinite)
        XCTAssertEqual(e1.results.count, 2)

        // Case 2: Time crosses while dm == 0 (meters unchanged)
        let plan2 = Plan(name: "TimeZeroDm", steps: [
            Step(stage: .hard, trigger: .time(30)),
            Step(stage: .easy, trigger: .time(30))
        ])
        var e2 = Engine(plan: plan2)
        e2.update(elapsed: 60, meters: 0)
        XCTAssertTrue(e2.finished)
        XCTAssertTrue(e2.elapsed.isFinite)
        XCTAssertTrue(e2.meters.isFinite)
        XCTAssertEqual(e2.results.count, 2)

        // Case 3: Restored checkpoint already sitting at boundary (elapsed == startTime + length, dt == 0)
        let boundaryJSON = """
        {
          "plan": {
            "id": "94B73CEE-ED69-44C5-BFF2-000000000099",
            "name": "Boundary",
            "blocks": [{"step": {"_0": {"id": "94B73CEE-ED69-44C5-BFF2-000000000100", "stage": "hard", "trigger": {"time": {"_0": 10}}}}}],
            "warmup": 0,
            "cooldown": 0,
            "open": false
          },
          "elapsed": 10.0,
          "meters": 50.0,
          "results": [],
          "phase": "body",
          "finished": false,
          "bodyPosition": 0,
          "endedEarly": false,
          "startTime": 0.0,
          "startMeters": 0.0
        }
        """.data(using: .utf8)!
        var e3 = try JSONDecoder().decode(Engine.self, from: boundaryJSON)
        e3.update(elapsed: 10.0, meters: 60.0)
        XCTAssertTrue(e3.finished)
        XCTAssertTrue(e3.elapsed.isFinite)
        XCTAssertTrue(e3.meters.isFinite)
        XCTAssertEqual(e3.elapsed, 10.0)
        XCTAssertEqual(e3.meters, 50.0)
    }

    func testMaxSplitsCapPreventsInfiniteLoopOnOpenPlan() {
        let openTimed = Plan(name: "Open1s", steps: [
            Step(stage: .hard, trigger: .time(1))
        ], open: true)
        var e = Engine(plan: openTimed)
        e.update(elapsed: 500_000, meters: 1_000_000)
        XCTAssertTrue(e.finished)
        XCTAssertEqual(e.phase, .finished)
        XCTAssertEqual(e.results.count, Engine.maxSplits)
        XCTAssertEqual(e.elapsed, Double(Engine.maxSplits), accuracy: 1e-6)
        XCTAssertEqual(e.meters, Double(Engine.maxSplits) * 2.0, accuracy: 1e-3)
    }

    func testMaxSplitsCapOnStructuredPlanWithBookends() {
        // 10,000 body steps + warmup + cooldown = 10,002 steps > maxSplits (10,000)
        let tenSteps = Array(repeating: Block.step(Step(stage: .hard, trigger: .time(1))), count: 10)
        let plan = Plan(
            name: "HugeStructured",
            blocks: [.repeatBlock(rounds: 1_000, items: tenSteps, finalRecovery: true)],
            warmup: 10,
            cooldown: 10
        )
        XCTAssertTrue(plan.isValid)
        var e = Engine(plan: plan)
        e.update(elapsed: 50_000, meters: 100_000)
        XCTAssertTrue(e.finished)
        XCTAssertEqual(e.results.count, Engine.maxSplits)
        XCTAssertFalse(e.completedAsPlanned) // hit cap before cooldown finished
    }

    // MARK: - Checkpoints: JSON, PropertyList, Legacy v1 & Corruption

    func testCheckpointRoundTripJSONAndPropertyListAllPhases() throws {
        let nested = Plan(name: "Checkpointed", blocks: [
            .repeatBlock(rounds: 2, items: [
                .repeatBlock(rounds: 2, items: [
                    .step(Step(stage: .hard, trigger: .time(60))),
                    .step(Step(stage: .easy, trigger: .time(30)))
                ], finalRecovery: false),
                .step(Step(stage: .walk, trigger: .time(60)))
            ], finalRecovery: false)
        ], warmup: 60, cooldown: 60)

        let checkpoints: [Engine] = [
            // .warmup
            {
                var e = Engine(plan: nested)
                e.update(elapsed: 25, meters: 50)
                return e
            }(),
            // .body (nested)
            {
                var e = Engine(plan: nested)
                e.update(elapsed: 200, meters: 550)
                return e
            }(),
            // .cooldown
            {
                var e = Engine(plan: nested)
                e.update(elapsed: 430, meters: 1100)
                return e
            }(),
            // .finished
            {
                var e = Engine(plan: nested)
                e.update(elapsed: 600, meters: 1500)
                return e
            }()
        ]

        XCTAssertEqual(checkpoints.map(\.phase), [.warmup, .body, .cooldown, .finished])

        for original in checkpoints {
            let json = try JSONEncoder().encode(original)
            let fromJSON = try JSONDecoder().decode(Engine.self, from: json)
            XCTAssertEqual(fromJSON, original)

            let plist = try PropertyListEncoder().encode(original)
            let fromPlist = try PropertyListDecoder().decode(Engine.self, from: plist)
            XCTAssertEqual(fromPlist, original)
        }
    }

    func testLegacyV1CheckpointDecodingAllStates() throws {
        struct LegacyPlanV1: Codable {
            var id: UUID
            var name: String
            var steps: [Step]
            var rounds: Int
            var finalRecovery: Bool
            var warmup: Int
            var cooldown: Int
            var open: Bool
        }
        struct LegacyEngineV1: Codable {
            var plan: LegacyPlanV1
            var elapsed: Double
            var meters: Double
            var results: [Split]
            var finished: Bool
            var startTime: Double
            var startMeters: Double
            var forcedCooldown: Bool
        }

        let hard = Step(stage: .hard, trigger: .time(60))
        let easy = Step(stage: .easy, trigger: .time(30))
        let legacyPlan = LegacyPlanV1(
            id: UUID(), name: "V1 Run", steps: [hard, easy],
            rounds: 2, finalRecovery: false, warmup: 60, cooldown: 60, open: false
        )
        let warmupSplit = Split(step: Step(id: Plan.warmupStepID, stage: .warmup, trigger: .time(60)), seconds: 60, meters: 150, completed: true)
        let hardSplit = Split(step: hard, seconds: 60, meters: 250, completed: true)
        let easySplit = Split(step: easy, seconds: 30, meters: 90, completed: true)
        let cooldownSplit = Split(step: Step(id: Plan.cooldownStepID, stage: .cooldown, trigger: .time(60)), seconds: 60, meters: 150, completed: true)

        // 1. In warmup
        let v1Warmup = LegacyEngineV1(
            plan: legacyPlan, elapsed: 20, meters: 50, results: [],
            finished: false, startTime: 0, startMeters: 0, forcedCooldown: false
        )
        let decodedWarmup = try JSONDecoder().decode(Engine.self, from: JSONEncoder().encode(v1Warmup))
        XCTAssertEqual(decodedWarmup.phase, .warmup)
        XCTAssertEqual(decodedWarmup.current?.stage, .warmup)
        XCTAssertEqual(decodedWarmup.upcoming?.stage, .hard)

        // 2. Mid-body (after warmup + hard1 -> on easy1) via PropertyList too
        let v1Body = LegacyEngineV1(
            plan: legacyPlan, elapsed: 130, meters: 430, results: [warmupSplit, hardSplit],
            finished: false, startTime: 120, startMeters: 400, forcedCooldown: false
        )
        let decodedBody = try PropertyListDecoder().decode(Engine.self, from: PropertyListEncoder().encode(v1Body))
        XCTAssertEqual(decodedBody.phase, .body)
        XCTAssertEqual(decodedBody.bodyIndex, 2)
        XCTAssertEqual(decodedBody.current?.stage, .easy)
        XCTAssertEqual(decodedBody.round, 1)

        // 3. Forced cooldown active
        let v1ForcedCD = LegacyEngineV1(
            plan: legacyPlan, elapsed: 140, meters: 450, results: [warmupSplit, hardSplit],
            finished: false, startTime: 120, startMeters: 400, forcedCooldown: true
        )
        var decodedForcedCD = try JSONDecoder().decode(Engine.self, from: JSONEncoder().encode(v1ForcedCD))
        XCTAssertEqual(decodedForcedCD.phase, .cooldown)
        XCTAssertNil(decodedForcedCD.upcoming)
        decodedForcedCD.update(elapsed: 180, meters: 550)
        XCTAssertTrue(decodedForcedCD.finished)
        XCTAssertFalse(decodedForcedCD.completedAsPlanned)

        // 4. Finished complete (all 5 splits: warmup, hard, easy, hard, cooldown)
        let v1Complete = LegacyEngineV1(
            plan: legacyPlan, elapsed: 270, meters: 890,
            results: [warmupSplit, hardSplit, easySplit, hardSplit, cooldownSplit],
            finished: true, startTime: 270, startMeters: 890, forcedCooldown: false
        )
        let decodedComplete = try JSONDecoder().decode(Engine.self, from: JSONEncoder().encode(v1Complete))
        XCTAssertEqual(decodedComplete.phase, .finished)
        XCTAssertTrue(decodedComplete.completedAsPlanned)

        // 5. Finished early (only 2 splits)
        let v1Early = LegacyEngineV1(
            plan: legacyPlan, elapsed: 120, meters: 400,
            results: [warmupSplit, hardSplit],
            finished: true, startTime: 120, startMeters: 400, forcedCooldown: false
        )
        let decodedEarly = try JSONDecoder().decode(Engine.self, from: JSONEncoder().encode(v1Early))
        XCTAssertEqual(decodedEarly.phase, .finished)
        XCTAssertFalse(decodedEarly.completedAsPlanned)
    }

    func testCorruptCheckpointsRejected() throws {
        var validEngine = Engine(plan: Plan.presets[0])
        validEngine.update(elapsed: 100, meters: 300)
        let validJSON = try JSONEncoder().encode(validEngine)
        let baseDict = try XCTUnwrap(try JSONSerialization.jsonObject(with: validJSON) as? [String: Any])

        func assertCorrupt(_ mutate: (inout [String: Any]) -> Void, line: UInt = #line) {
            var copy = baseDict
            mutate(&copy)
            do {
                let data = try JSONSerialization.data(withJSONObject: copy)
                _ = try JSONDecoder().decode(Engine.self, from: data)
                XCTFail("Expected corrupt checkpoint to throw DecodingError.dataCorrupted", line: line)
            } catch DecodingError.dataCorrupted {
                // expected
            } catch {
                XCTFail("Unexpected error type: \(error)", line: line)
            }
        }

        // Negative elapsed / meters / startTime / startMeters
        assertCorrupt { $0["elapsed"] = -1.0 }
        assertCorrupt { $0["meters"] = -5.0 }
        assertCorrupt { $0["startTime"] = -1.0 }
        assertCorrupt { $0["startMeters"] = -1.0 }

        // startTime > elapsed and startMeters > meters
        assertCorrupt { $0["startTime"] = 120.0 }
        assertCorrupt { $0["startMeters"] = 350.0 }

        // phase / finished disagreement
        assertCorrupt { $0["phase"] = "finished"; $0["finished"] = false }
        assertCorrupt { $0["phase"] = "body"; $0["finished"] = true }

        // Negative bodyPosition or out of range
        assertCorrupt { $0["bodyPosition"] = -1 }
        assertCorrupt { $0["bodyPosition"] = 99 }

        // Active warmup/cooldown phase when plan has 0 warmup/cooldown
        assertCorrupt { $0["phase"] = "warmup" }
        assertCorrupt { $0["phase"] = "cooldown" }

        // Invalid plan with finished == false
        assertCorrupt {
            var badPlan = ($0["plan"] as? [String: Any]) ?? [:]
            badPlan["name"] = ""
            $0["plan"] = badPlan
            $0["finished"] = false
            $0["phase"] = "body"
        }

        // Split with negative seconds or meters
        let badSplitJSON = try JSONEncoder().encode([Split(step: Plan.presets[0].steps[0], seconds: -5, meters: 10, completed: true)])
        let badSplitObj = try JSONSerialization.jsonObject(with: badSplitJSON)
        assertCorrupt { $0["results"] = badSplitObj }

        let badSplitMetersJSON = try JSONEncoder().encode([Split(step: Plan.presets[0].steps[0], seconds: 5, meters: -10, completed: true)])
        let badSplitMetersObj = try JSONSerialization.jsonObject(with: badSplitMetersJSON)
        assertCorrupt { $0["results"] = badSplitMetersObj }

        // Non-finite binary plist values (NaN / Infinity)
        struct RawEngine: Encodable {
            let plan: Plan
            let elapsed: Double
            let meters: Double
            let results: [Split]
            let phase: Engine.Phase
            let finished: Bool
            let bodyPosition: Int
            let endedEarly: Bool
            let startTime: Double
            let startMeters: Double
        }
        let plistEncoder = PropertyListEncoder()
        plistEncoder.outputFormat = .binary
        let nanEngine = RawEngine(
            plan: Plan.presets[0], elapsed: .nan, meters: 0, results: [],
            phase: .body, finished: false, bodyPosition: 0, endedEarly: false, startTime: 0, startMeters: 0
        )
        let nanData = try plistEncoder.encode(nanEngine)
        XCTAssertThrowsError(try PropertyListDecoder().decode(Engine.self, from: nanData)) { error in
            guard case DecodingError.dataCorrupted = error else {
                return XCTFail("Expected dataCorrupted, got \(error)")
            }
        }

        let infSplitEngine = RawEngine(
            plan: Plan.presets[0], elapsed: 100, meters: 300,
            results: [Split(step: Plan.presets[0].steps[0], seconds: .infinity, meters: 100, completed: true)],
            phase: .body, finished: false, bodyPosition: 1, endedEarly: false, startTime: 100, startMeters: 300
        )
        let infData = try plistEncoder.encode(infSplitEngine)
        XCTAssertThrowsError(try PropertyListDecoder().decode(Engine.self, from: infData)) { error in
            guard case DecodingError.dataCorrupted = error else {
                return XCTFail("Expected dataCorrupted, got \(error)")
            }
        }
    }

    func testSkipWarmupAndCooldownViaNext() {
        var plan = Plan(name: "Short", steps: [Step(stage: .hard, trigger: .time(60))], warmup: 300, cooldown: 180)
        var e = Engine(plan: plan)
        e.update(elapsed: 30, meters: 60)
        e.next() // skip warmup
        XCTAssertEqual(e.phase, .body)
        XCTAssertEqual(e.results.count, 1)
        XCTAssertFalse(e.results[0].completed)

        e.update(elapsed: 90, meters: 310) // complete hard
        XCTAssertEqual(e.phase, .cooldown)
        XCTAssertTrue(e.results[1].completed)

        e.update(elapsed: 120, meters: 360)
        e.next() // skip cooldown
        XCTAssertEqual(e.phase, .finished)
        XCTAssertTrue(e.finished)
        XCTAssertFalse(e.results[2].completed)
        XCTAssertFalse(e.completedAsPlanned)

        // Ensure plan value semantics unchanged
        plan.warmup = 0
        XCTAssertEqual(e.plan.warmup, 300)
    }

    func testInvalidPlanCheckpointRoundTripAndLegacyV1CorruptRejection() throws {
        // Validly finished invalid-plan engine round-trips cleanly
        let invalidEngine = Engine(plan: Plan(name: "Bad", steps: []))
        XCTAssertTrue(invalidEngine.finished)
        XCTAssertEqual(invalidEngine.phase, .finished)
        XCTAssertFalse(invalidEngine.completedAsPlanned)

        let bytes = try JSONEncoder().encode(invalidEngine)
        let decoded = try JSONDecoder().decode(Engine.self, from: bytes)
        XCTAssertEqual(decoded, invalidEngine)

        // Legacy v1 corrupt cases
        struct LegacyPlanV1: Codable {
            var id: UUID
            var name: String
            var steps: [Step]
            var rounds: Int
            var finalRecovery: Bool
            var warmup: Int
            var cooldown: Int
            var open: Bool
        }
        struct LegacyEngineV1: Codable {
            var plan: LegacyPlanV1
            var elapsed: Double
            var meters: Double
            var results: [Split]
            var finished: Bool
            var startTime: Double
            var startMeters: Double
            var forcedCooldown: Bool
        }

        let step = Step(stage: .hard, trigger: .time(60))
        let split = Split(step: step, seconds: 60, meters: 250, completed: true)

        // Legacy v1 forcedCooldown == true with cooldown == 0
        let badForced = LegacyEngineV1(
            plan: LegacyPlanV1(id: UUID(), name: "NoCD", steps: [step], rounds: 2, finalRecovery: true, warmup: 0, cooldown: 0, open: false),
            elapsed: 60, meters: 250, results: [split], finished: false, startTime: 60, startMeters: 250, forcedCooldown: true
        )
        XCTAssertThrowsError(try JSONDecoder().decode(Engine.self, from: JSONEncoder().encode(badForced))) { error in
            guard case DecodingError.dataCorrupted = error else { return XCTFail("Expected dataCorrupted, got \(error)") }
        }

        // Legacy v1 unfinished past end of plan
        let badPastEnd = LegacyEngineV1(
            plan: LegacyPlanV1(id: UUID(), name: "Short", steps: [step], rounds: 1, finalRecovery: true, warmup: 0, cooldown: 0, open: false),
            elapsed: 120, meters: 500, results: [split, split], finished: false, startTime: 120, startMeters: 500, forcedCooldown: false
        )
        XCTAssertThrowsError(try JSONDecoder().decode(Engine.self, from: JSONEncoder().encode(badPastEnd))) { error in
            guard case DecodingError.dataCorrupted = error else { return XCTFail("Expected dataCorrupted, got \(error)") }
        }

        // Legacy v1 invalid plan while unfinished
        let badInvalid = LegacyEngineV1(
            plan: LegacyPlanV1(id: UUID(), name: "", steps: [], rounds: 1, finalRecovery: true, warmup: 0, cooldown: 0, open: false),
            elapsed: 0, meters: 0, results: [], finished: false, startTime: 0, startMeters: 0, forcedCooldown: false
        )
        XCTAssertThrowsError(try JSONDecoder().decode(Engine.self, from: JSONEncoder().encode(badInvalid))) { error in
            guard case DecodingError.dataCorrupted = error else { return XCTFail("Expected dataCorrupted, got \(error)") }
        }
    }

    func testExactTenThousandStepsStructuredPlanCompletesAsPlanned() {
        let tenSteps = Array(repeating: Block.step(Step(stage: .hard, trigger: .time(1))), count: 10)
        let plan = Plan(name: "Exact10k", blocks: [.repeatBlock(rounds: 1_000, items: tenSteps, finalRecovery: true)])
        var e = Engine(plan: plan)
        e.update(elapsed: 10_000, meters: 30_000)
        XCTAssertTrue(e.finished)
        XCTAssertEqual(e.results.count, 10_000)
        XCTAssertTrue(e.completedAsPlanned)
    }
}
