import XCTest
import Foundation
@testable import RunCore

final class PlanTests: XCTestCase {
    func testAllSixPresetsMatchSpecAndDeterministicIDs() {
        XCTAssertEqual(Plan.presets.count, 6)

        let expectedSummaries = [
            "4 rounds · 25 min",
            "8 rounds · 8 min + manual",
            "12 rounds · 12 min",
            "5 rounds · 5 km + 4 min",
            "Free-form intervals",
            "13 min"
        ]
        let expectedNames = [
            "Norwegian 4×4",
            "Hill Repeats",
            "The 30/30",
            "Strong Kilometers",
            "Fartlek",
            "The Pyramid"
        ]
        let expectedBodyCounts = [7, 15, 24, 9, 2, 9]
        let expectedHardCounts = [4, 8, 12, 5, 0, 5]
        let expectedOmitLast = [true, true, false, true, false, false]

        for i in 0..<6 {
            let plan = Plan.presets[i]
            XCTAssertTrue(plan.isValid, "Preset \(i) should be valid")
            XCTAssertEqual(plan.name, expectedNames[i])
            XCTAssertEqual(plan.summary, expectedSummaries[i])
            XCTAssertEqual(plan.bodyStepCount, expectedBodyCounts[i])
            XCTAssertEqual(plan.expectedHardCount, expectedHardCounts[i])
            XCTAssertEqual(plan.omitLast, expectedOmitLast[i])
            XCTAssertTrue(plan.isSingleFlatBlock)
            XCTAssertFalse(plan.hasMultipleOrNestedBlocks)
            XCTAssertEqual(plan.id.uuidString, String(format: "94B73CEE-ED69-44C5-BFF2-%012d", i + 1))
        }

        // Verify deterministic repeat block IDs for wrapped presets
        for index in [0, 1, 2, 3, 5] {
            guard case .repeatBlock(let rb) = Plan.presets[index].blocks.first else {
                return XCTFail("Expected wrapped repeat block for preset \(index)")
            }
            XCTAssertEqual(rb.id.uuidString, String(format: "94B73CEE-ED69-44C5-BFF2-%012d", (index + 1) * 1000))
        }
        // Fartlek is unwrapped flat steps
        XCTAssertTrue(Plan.presets[4].open)
        XCTAssertEqual(Plan.presets[4].blocks.count, 2)
        XCTAssertTrue(Plan.presets[4].blocks.allSatisfy {
            if case .step = $0 { return true }
            return false
        })
        // Pyramid uses finalRecovery = false semantically
        XCTAssertFalse(Plan.presets[5].finalRecovery)
    }

    func testStepValidationBounds() {
        XCTAssertTrue(Step(stage: .hard, trigger: .time(1)).isValid)
        XCTAssertTrue(Step(stage: .hard, trigger: .time(Plan.maxDurationSeconds)).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .time(0)).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .time(-10)).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .time(Plan.maxDurationSeconds + 1)).isValid)

        XCTAssertTrue(Step(stage: .hard, trigger: .distance(1)).isValid)
        XCTAssertTrue(Step(stage: .hard, trigger: .distance(Plan.maxDistanceMeters)).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .distance(0)).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .distance(0.99)).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .distance(-5)).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .distance(Plan.maxDistanceMeters + 1)).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .distance(.nan)).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .distance(.infinity)).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .distance(-.infinity)).isValid)

        XCTAssertTrue(Step(stage: .walk, trigger: .manual).isValid)
        XCTAssertTrue(Step(stage: .hard, trigger: .manual, pace: 240, heart: 170).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .manual, pace: 0).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .manual, pace: -1).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .manual, heart: 0).isValid)
        XCTAssertFalse(Step(stage: .hard, trigger: .manual, heart: -10).isValid)
    }

    func testPlanValidationBoundsNameAndBookends() {
        let validStep = Step(stage: .hard, trigger: .time(60))
        XCTAssertFalse(Plan(name: "", steps: [validStep]).isValid)
        XCTAssertFalse(Plan(name: "   \n\t ", steps: [validStep]).isValid)
        XCTAssertTrue(Plan(name: "A", steps: [validStep], warmup: 0, cooldown: 0).isValid)
        XCTAssertTrue(Plan(name: "A", steps: [validStep], warmup: Plan.maxDurationSeconds, cooldown: Plan.maxDurationSeconds).isValid)
        XCTAssertFalse(Plan(name: "A", steps: [validStep], warmup: -1).isValid)
        XCTAssertFalse(Plan(name: "A", steps: [validStep], warmup: Plan.maxDurationSeconds + 1).isValid)
        XCTAssertFalse(Plan(name: "A", steps: [validStep], cooldown: -1).isValid)
        XCTAssertFalse(Plan(name: "A", steps: [validStep], cooldown: Plan.maxDurationSeconds + 1).isValid)
    }

    func testPlanValidationBlockAndRoundLimits() {
        let hard = Step(stage: .hard, trigger: .time(30))
        XCTAssertFalse(Plan(name: "Empty", blocks: []).isValid)
        XCTAssertFalse(Plan(name: "EmptyRB", blocks: [.repeatBlock(rounds: 2, items: [])]).isValid)

        let thousand = Array(repeating: Block.step(hard), count: Plan.maxItemsPerBlock)
        XCTAssertTrue(Plan(name: "MaxItems", blocks: thousand).isValid)
        let thousandOne = Array(repeating: Block.step(hard), count: Plan.maxItemsPerBlock + 1)
        XCTAssertFalse(Plan(name: "TooManyItems", blocks: thousandOne).isValid)

        XCTAssertFalse(Plan(name: "ZeroRounds", blocks: [.repeatBlock(rounds: 0, items: [.step(hard)])]).isValid)
        XCTAssertFalse(Plan(name: "NegRounds", blocks: [.repeatBlock(rounds: -3, items: [.step(hard)])]).isValid)
        XCTAssertTrue(Plan(name: "MaxRounds", blocks: [.repeatBlock(rounds: Plan.maxRounds, items: [.step(hard)])]).isValid)
        XCTAssertFalse(Plan(name: "OverMaxRounds", blocks: [.repeatBlock(rounds: Plan.maxRounds + 1, items: [.step(hard)])]).isValid)
    }

    func testPlanValidationMaxExpandedStepsCap() {
        let hard = Step(stage: .hard, trigger: .time(10))
        let easy = Step(stage: .easy, trigger: .time(10))

        // Exactly 10,000 expanded steps: 1000 rounds * 10 steps = 10,000
        let tenSteps = Array(repeating: Block.step(hard), count: 10)
        let exactCap = Plan(name: "ExactCap", blocks: [.repeatBlock(rounds: 1_000, items: tenSteps, finalRecovery: true)])
        XCTAssertTrue(exactCap.isValid)
        XCTAssertEqual(exactCap.bodyStepCount, 10_000)

        // 10,001 expanded steps -> invalid
        let overCap = Plan(name: "OverCap", blocks: [
            .repeatBlock(rounds: 1_000, items: tenSteps, finalRecovery: true),
            .step(hard)
        ])
        XCTAssertFalse(overCap.isValid)
        XCTAssertEqual(overCap.bodyStepCount, 0)

        // 10,001 before omitting final recovery -> 10,000 after omitting -> valid
        var itemsForExactOmit: [Block] = Array(
            repeating: .repeatBlock(rounds: 100, items: Array(repeating: .step(hard), count: 10), finalRecovery: true),
            count: 10
        )
        itemsForExactOmit.append(.step(easy))
        let exactAfterOmit = Plan(name: "ExactAfterOmit", blocks: [
            .repeatBlock(rounds: 1, items: itemsForExactOmit, finalRecovery: false)
        ])
        XCTAssertTrue(exactAfterOmit.isValid)
        XCTAssertEqual(exactAfterOmit.bodyStepCount, 10_000)
    }

    func testPlanValidationNestingDepthFiveValidSixInvalid() {
        let leaf = Block.step(Step(stage: .hard, trigger: .time(30)))

        func nested(depth: Int) -> Block {
            var current = leaf
            for _ in 0..<depth {
                current = .repeatBlock(rounds: 2, items: [current], finalRecovery: true)
            }
            return current
        }

        let depth5 = Plan(name: "Depth5", blocks: [nested(depth: 5)])
        XCTAssertTrue(depth5.isValid)
        XCTAssertEqual(depth5.bodyStepCount, 32)
        XCTAssertEqual(depth5.expectedHardCount, 32)

        let depth6 = Plan(name: "Depth6", blocks: [nested(depth: 6)])
        XCTAssertFalse(depth6.isValid)
        XCTAssertEqual(depth6.bodyStepCount, 0)
        XCTAssertEqual(depth6.expectedHardCount, 0)
        XCTAssertNil(depth6.bodyStep(at: 0))
    }

    func testPlanValidationExponentialDoSRejectedInstantly() {
        let leaf = Block.step(Step(stage: .hard, trigger: .time(10)))
        var bomb = leaf
        // 1000^5 = 10^15 steps at legal nesting depth 5
        for _ in 0..<5 {
            bomb = .repeatBlock(rounds: Plan.maxRounds, items: [bomb], finalRecovery: true)
        }
        let dosPlan = Plan(name: "Bomb", blocks: [bomb])
        XCTAssertFalse(dosPlan.isValid)
        XCTAssertEqual(dosPlan.bodyStepCount, 0)
        XCTAssertEqual(dosPlan.expectedHardCount, 0)
        XCTAssertNil(dosPlan.bodyStep(at: 0))
        XCTAssertEqual(dosPlan.summary, "Check intervals")

        // Int.max rounds rejected cleanly without overflow
        let intMaxPlan = Plan(name: "Overflow", blocks: [
            .repeatBlock(rounds: Int.max, items: [leaf, leaf], finalRecovery: true)
        ])
        XCTAssertFalse(intMaxPlan.isValid)
    }

    func testPlanValidationRepeatBlockZeroAfterOmitFinalRecovery() {
        let easy = Step(stage: .easy, trigger: .time(60))
        let walk = Step(stage: .walk, trigger: .time(60))
        let hard = Step(stage: .hard, trigger: .time(60))

        // Top-level RepeatBlock collapsing to 0 steps
        XCTAssertFalse(Plan(name: "ZeroEasy", blocks: [.repeatBlock(rounds: 1, items: [.step(easy)], finalRecovery: false)]).isValid)
        XCTAssertFalse(Plan(name: "ZeroWalk", blocks: [.repeatBlock(rounds: 1, items: [.step(walk)], finalRecovery: false)]).isValid)

        // Nested RepeatBlock collapsing to 0 steps invalidates whole plan even with sibling valid steps
        let nestedZero = Plan(name: "NestedZero", blocks: [
            .step(hard),
            .repeatBlock(rounds: 1, items: [.step(easy)], finalRecovery: false)
        ])
        XCTAssertFalse(nestedZero.isValid)

        // Single hard step with finalRecovery = false does NOT omit, stays valid
        let singleHard = Plan(name: "SingleHard", blocks: [.repeatBlock(rounds: 1, items: [.step(hard)], finalRecovery: false)])
        XCTAssertTrue(singleHard.isValid)
        XCTAssertEqual(singleHard.bodyStepCount, 1)
    }

    func testRepeatBlockOmitsFinalRecoveryRules() {
        let hard = Step(stage: .hard, trigger: .time(60))
        let easy = Step(stage: .easy, trigger: .time(60))
        let walk = Step(stage: .walk, trigger: .time(60))
        let warmup = Step(stage: .warmup, trigger: .time(60))
        let cooldown = Step(stage: .cooldown, trigger: .time(60))

        XCTAssertTrue(RepeatBlock(rounds: 2, items: [.step(hard), .step(easy)], finalRecovery: false).omitsFinalRecovery)
        XCTAssertTrue(RepeatBlock(rounds: 2, items: [.step(hard), .step(walk)], finalRecovery: false).omitsFinalRecovery)
        XCTAssertFalse(RepeatBlock(rounds: 2, items: [.step(hard), .step(easy)], finalRecovery: true).omitsFinalRecovery)
        XCTAssertFalse(RepeatBlock(rounds: 2, items: [.step(easy), .step(hard)], finalRecovery: false).omitsFinalRecovery)
        XCTAssertFalse(RepeatBlock(rounds: 2, items: [.step(hard), .step(warmup)], finalRecovery: false).omitsFinalRecovery)
        XCTAssertFalse(RepeatBlock(rounds: 2, items: [.step(hard), .step(cooldown)], finalRecovery: false).omitsFinalRecovery)

        // Trailing item is a nested repeatBlock, not a step -> does not omit
        let inner = Block.repeatBlock(rounds: 2, items: [.step(hard), .step(easy)], finalRecovery: false)
        XCTAssertFalse(RepeatBlock(rounds: 2, items: [.step(hard), inner], finalRecovery: false).omitsFinalRecovery)
    }

    func testMultipleTopLevelRepeatBlocksExpansionAndProgress() {
        let block1ID = UUID()
        let block2ID = UUID()
        let h1 = Step(stage: .hard, trigger: .time(120))
        let e1 = Step(stage: .easy, trigger: .time(60))
        let midWalk = Step(stage: .walk, trigger: .time(180))
        let h2 = Step(stage: .hard, trigger: .distance(400))
        let w2 = Step(stage: .walk, trigger: .time(90))

        let plan = Plan(name: "Combo", blocks: [
            .repeatBlock(id: block1ID, rounds: 3, items: [.step(h1), .step(e1)], finalRecovery: false),
            .step(midWalk),
            .repeatBlock(id: block2ID, rounds: 2, items: [.step(h2), .step(w2)], finalRecovery: true)
        ])

        XCTAssertTrue(plan.isValid)
        XCTAssertFalse(plan.isSingleFlatBlock)
        XCTAssertTrue(plan.hasMultipleOrNestedBlocks)
        // Block 1: 3*2 - 1 = 5; midWalk: 1; Block 2: 2*2 = 4 -> total 10
        XCTAssertEqual(plan.bodyStepCount, 10)
        XCTAssertEqual(plan.expectedHardCount, 5)

        // Check block 1 last step (index 4 = hard round 3)
        let step4 = plan.bodyStep(at: 4)
        XCTAssertEqual(step4?.step, h1)
        XCTAssertEqual(step4?.repeats, [RepeatProgress(blockID: block1ID, round: 3, totalRounds: 3)])

        // Check standalone midWalk (index 5)
        let step5 = plan.bodyStep(at: 5)
        XCTAssertEqual(step5?.step, midWalk)
        XCTAssertEqual(step5?.repeats, [])

        // Check block 2 final walk (index 9 = walk round 2)
        let step9 = plan.bodyStep(at: 9)
        XCTAssertEqual(step9?.step, w2)
        XCTAssertEqual(step9?.repeats, [RepeatProgress(blockID: block2ID, round: 2, totalRounds: 2)])

        XCTAssertNil(plan.bodyStep(at: -1))
        XCTAssertNil(plan.bodyStep(at: 10))
    }

    func testNestedRepeatBlocksExpansionAndRepeatStack() {
        let outerID = UUID()
        let innerID = UUID()
        let hard = Step(stage: .hard, trigger: .time(60))
        let easy = Step(stage: .easy, trigger: .time(30))
        let setRest = Step(stage: .walk, trigger: .time(180))

        // 2 sets of (3x (60s hard, 30s easy without final easy) + 180s set rest without final set rest)
        let plan = Plan(name: "2x3 Sets", blocks: [
            .repeatBlock(id: outerID, rounds: 2, items: [
                .repeatBlock(id: innerID, rounds: 3, items: [.step(hard), .step(easy)], finalRecovery: false),
                .step(setRest)
            ], finalRecovery: false)
        ])

        XCTAssertTrue(plan.isValid)
        XCTAssertTrue(plan.hasMultipleOrNestedBlocks)
        // Each set = 5 (inner) + 1 (setRest) = 6; 2 sets - 1 omitted final setRest = 11
        XCTAssertEqual(plan.bodyStepCount, 11)
        XCTAssertEqual(plan.expectedHardCount, 6)

        let expectedStages: [Stage] = [
            .hard, .easy, .hard, .easy, .hard, .walk,
            .hard, .easy, .hard, .easy, .hard
        ]
        for i in 0..<11 {
            XCTAssertEqual(plan.bodyStep(at: i)?.step.stage, expectedStages[i], "Index \(i)")
        }

        // Index 0: outer 1/2, inner 1/3
        XCTAssertEqual(plan.bodyStep(at: 0)?.repeats, [
            RepeatProgress(blockID: outerID, round: 1, totalRounds: 2),
            RepeatProgress(blockID: innerID, round: 1, totalRounds: 3)
        ])
        // Index 5 (setRest): outer 1/2 only
        XCTAssertEqual(plan.bodyStep(at: 5)?.repeats, [
            RepeatProgress(blockID: outerID, round: 1, totalRounds: 2)
        ])
        // Index 10 (last hard): outer 2/2, inner 3/3
        XCTAssertEqual(plan.bodyStep(at: 10)?.repeats, [
            RepeatProgress(blockID: outerID, round: 2, totalRounds: 2),
            RepeatProgress(blockID: innerID, round: 3, totalRounds: 3)
        ])
        XCTAssertNil(plan.bodyStep(at: 11))
    }

    func testBackwardsCompatiblePropertiesFlatAndMulti() {
        let hard = Step(stage: .hard, trigger: .time(60))
        let easy = Step(stage: .easy, trigger: .time(30))

        // Start flat (rounds = 1, finalRecovery = true)
        var plan = Plan(name: "Flat", steps: [hard, easy])
        XCTAssertTrue(plan.isSingleFlatBlock)
        XCTAssertEqual(plan.rounds, 1)
        XCTAssertTrue(plan.finalRecovery)
        XCTAssertFalse(plan.omitLast)
        XCTAssertEqual(plan.steps, [hard, easy])

        // Setting rounds > 1 wraps flat items
        plan.rounds = 4
        XCTAssertTrue(plan.isSingleFlatBlock)
        XCTAssertEqual(plan.rounds, 4)
        XCTAssertTrue(plan.finalRecovery)
        XCTAssertEqual(plan.bodyStepCount, 8)

        // Setting finalRecovery = false updates repeat block
        plan.finalRecovery = false
        XCTAssertTrue(plan.omitLast)
        XCTAssertEqual(plan.bodyStepCount, 7)

        // Toggling open + rounds = 1 unwraps to flat steps (matching WorkoutEditor flow)
        plan.open = true
        plan.rounds = 1
        XCTAssertEqual(plan.rounds, 1)
        XCTAssertFalse(plan.omitLast)
        XCTAssertEqual(plan.bodyStepCount, 2)
        XCTAssertEqual(plan.steps, [hard, easy])

        // Setting finalRecovery = false on flat structured plan wraps in 1-round RepeatBlock
        var single = Plan(name: "Single", steps: [hard, easy], rounds: 1, finalRecovery: true)
        single.finalRecovery = false
        XCTAssertFalse(single.finalRecovery)
        XCTAssertTrue(single.omitLast)
        XCTAssertEqual(single.bodyStepCount, 1)

        // Multi-block exposes leaf steps, rounds == 1, finalRecovery == true, omitLast == false
        let multi = Plan(name: "Multi", blocks: [
            .repeatBlock(rounds: 2, items: [.step(hard)]),
            .repeatBlock(rounds: 3, items: [.step(easy)])
        ])
        XCTAssertTrue(multi.hasMultipleOrNestedBlocks)
        XCTAssertEqual(multi.steps, [hard, easy])
        XCTAssertEqual(multi.rounds, 1)
        XCTAssertTrue(multi.finalRecovery)
        XCTAssertFalse(multi.omitLast)
    }

    func testPreviewStepsStructuredTruncatedAndOpen() {
        var norwegian = Plan.presets[0]
        norwegian.warmup = 600
        norwegian.cooldown = 300
        let full = norwegian.previewSteps(limit: 40)
        XCTAssertEqual(full.count, 9)
        XCTAssertEqual(full.first?.stage, .warmup)
        XCTAssertEqual(full.first?.id, Plan.warmupStepID)
        XCTAssertEqual(full.last?.stage, .cooldown)
        XCTAssertEqual(full.last?.id, Plan.cooldownStepID)

        // Truncated plan drops cooldown and caps at limit
        var longPlan = Plan(name: "Long", steps: [
            Step(stage: .hard, trigger: .time(30)),
            Step(stage: .easy, trigger: .time(30))
        ], rounds: 30, finalRecovery: true, warmup: 300, cooldown: 300)
        let truncated = longPlan.previewSteps(limit: 40)
        XCTAssertEqual(truncated.count, 40)
        XCTAssertEqual(truncated.first?.stage, .warmup)
        XCTAssertNotEqual(truncated.last?.stage, .cooldown)

        // Exact fit with cooldown: 39 body + 1 cooldown = 40
        longPlan.warmup = 0
        longPlan.rounds = 20
        longPlan.finalRecovery = false // 39 body steps
        let exact = longPlan.previewSteps(limit: 40)
        XCTAssertEqual(exact.count, 40)
        XCTAssertEqual(exact.last?.stage, .cooldown)

        // Open plan shows one pass + bookends
        var fartlek = Plan.presets[4]
        fartlek.warmup = 300
        fartlek.cooldown = 180
        let openPreview = fartlek.previewSteps(limit: 40)
        XCTAssertEqual(openPreview.map(\.stage), [.warmup, .hard, .easy, .cooldown])

        // Limit 0 or invalid returns empty
        XCTAssertTrue(norwegian.previewSteps(limit: 0).isEmpty)
        XCTAssertTrue(Plan(name: "", steps: []).previewSteps().isEmpty)
    }

    func testPlanMatchesIgnoresUUIDsAndStructuralNesting() {
        let hard = Step(stage: .hard, trigger: .time(60), pace: 240, heart: 175)
        let easy = Step(stage: .easy, trigger: .time(30))

        let repeated = Plan(name: "Repeated", blocks: [
            .repeatBlock(rounds: 2, items: [.step(hard), .step(easy)], finalRecovery: false)
        ], warmup: 300, cooldown: 180)

        let flattened = Plan(name: "Flat Equivalent", blocks: [
            .step(Step(stage: .hard, trigger: .time(60), pace: 240, heart: 175)),
            .step(Step(stage: .easy, trigger: .time(30))),
            .step(Step(stage: .hard, trigger: .time(60), pace: 240, heart: 175))
        ], warmup: 300, cooldown: 180)

        XCTAssertTrue(repeated.matches(flattened))
        XCTAssertTrue(flattened.matches(repeated))

        var diffWarmup = flattened
        diffWarmup.warmup = 600
        XCTAssertFalse(repeated.matches(diffWarmup))

        var diffOpen = flattened
        diffOpen.open = true
        XCTAssertFalse(repeated.matches(diffOpen))

        // Invalid plans never match even themselves
        let invalid = Plan(name: "", steps: [hard])
        XCTAssertFalse(invalid.matches(invalid))
    }

    func testPlanSummariesAllShapes() {
        // Open with bookends
        var fartlek = Plan.presets[4]
        XCTAssertEqual(fartlek.summary, "Free-form intervals")
        fartlek.warmup = 600
        fartlek.cooldown = 300
        XCTAssertEqual(fartlek.summary, "Free-form · 15 min")
        fartlek.cooldown = 45
        XCTAssertEqual(fartlek.summary, "Free-form · 10:45")

        // Single nested outer repeat -> "sets"
        let hard = Step(stage: .hard, trigger: .time(60))
        let easy = Step(stage: .easy, trigger: .time(30))
        let walk = Step(stage: .walk, trigger: .time(180))
        let nested = Plan(name: "Sets", blocks: [
            .repeatBlock(rounds: 3, items: [
                .repeatBlock(rounds: 4, items: [.step(hard), .step(easy)], finalRecovery: false),
                .step(walk)
            ], finalRecovery: false)
        ])
        // Per set = 4*60 + 3*30 = 330s; 3 sets = 990s + 2*180s = 1350s = 22:30
        XCTAssertEqual(nested.summary, "3 sets · 22:30")

        // Multiple top-level blocks -> "efforts"
        let multi = Plan(name: "Multi", blocks: [
            .repeatBlock(rounds: 3, items: [.step(hard), .step(easy)], finalRecovery: false),
            .repeatBlock(rounds: 2, items: [.step(Step(stage: .hard, trigger: .distance(400))), .step(Step(stage: .walk, trigger: .manual))], finalRecovery: false)
        ])
        // 5 hard efforts, 800m, 4 min (3*60 + 2*30 = 240s = 4 min), 1 manual
        XCTAssertEqual(multi.summary, "5 efforts · 800 m + 4 min + manual")

        // Single round where only manual step is omitted -> does NOT show "+ manual"
        let omittedManual = Plan(name: "NoManual", blocks: [
            .repeatBlock(rounds: 1, items: [.step(hard), .step(Step(stage: .walk, trigger: .manual))], finalRecovery: false)
        ])
        XCTAssertEqual(omittedManual.summary, "1 min")

        // Invalid plan
        XCTAssertEqual(Plan(name: "", steps: [hard]).summary, "Check intervals")

        // Multi-block with 1 hard effort and 0 hard efforts
        let oneEffort = Plan(name: "OneEffort", blocks: [
            .repeatBlock(rounds: 2, items: [.step(easy)], finalRecovery: true),
            .step(hard)
        ])
        XCTAssertEqual(oneEffort.summary, "1 effort · 2 min")

        let zeroEfforts = Plan(name: "ZeroEfforts", blocks: [
            .repeatBlock(rounds: 2, items: [.step(easy)], finalRecovery: true),
            .step(walk)
        ])
        XCTAssertEqual(zeroEfforts.summary, "4 min")
    }

    func testPlanCodableV2JSONAndPropertyListRoundTrip() throws {
        let nested = Plan(name: "Nested Combo", blocks: [
            .repeatBlock(rounds: 2, items: [
                .repeatBlock(rounds: 3, items: [
                    .step(Step(stage: .hard, trigger: .distance(400), pace: 210, heart: 180)),
                    .step(Step(stage: .easy, trigger: .time(90)))
                ], finalRecovery: false),
                .step(Step(stage: .walk, trigger: .manual))
            ], finalRecovery: false),
            .step(Step(stage: .hard, trigger: .time(60)))
        ], warmup: 600, cooldown: 300, open: false)

        let plans = Plan.presets + [nested]

        let json = try JSONEncoder().encode(plans)
        let decodedJSON = try JSONDecoder().decode([Plan].self, from: json)
        XCTAssertEqual(decodedJSON, plans)

        let plist = try PropertyListEncoder().encode(plans)
        let decodedPlist = try PropertyListDecoder().decode([Plan].self, from: plist)
        XCTAssertEqual(decodedPlist, plans)
    }

    func testPlanCodableLegacyV1JSONAndPropertyListMigration() throws {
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

        let planID = UUID()
        let step1 = Step(stage: .hard, trigger: .time(240), pace: 240)
        let step2 = Step(stage: .easy, trigger: .time(180))

        let legacyStructured = LegacyPlanV1(
            id: planID, name: "Old 4x4", steps: [step1, step2],
            rounds: 4, finalRecovery: false, warmup: 600, cooldown: 300, open: false
        )
        let legacyOpen = LegacyPlanV1(
            id: UUID(), name: "Old Fartlek", steps: [
                Step(stage: .hard, trigger: .manual),
                Step(stage: .easy, trigger: .manual)
            ],
            rounds: 1, finalRecovery: true, warmup: 0, cooldown: 120, open: true
        )

        // JSON legacy migration
        let jsonData = try JSONEncoder().encode([legacyStructured, legacyOpen])
        let decodedJSON1 = try JSONDecoder().decode([Plan].self, from: jsonData)
        let decodedJSON2 = try JSONDecoder().decode([Plan].self, from: jsonData)
        XCTAssertEqual(decodedJSON1, decodedJSON2) // deterministic repeat block ID

        XCTAssertEqual(decodedJSON1[0].rounds, 4)
        XCTAssertFalse(decodedJSON1[0].finalRecovery)
        XCTAssertTrue(decodedJSON1[0].omitLast)
        XCTAssertEqual(decodedJSON1[0].bodyStepCount, 7)
        XCTAssertEqual(decodedJSON1[0].steps, [step1, step2])
        XCTAssertTrue(decodedJSON1[0].isSingleFlatBlock)

        XCTAssertTrue(decodedJSON1[1].open)
        XCTAssertEqual(decodedJSON1[1].blocks.count, 2)
        XCTAssertEqual(decodedJSON1[1].bodyStepCount, 2)

        // PropertyList legacy migration
        let plistData = try PropertyListEncoder().encode([legacyStructured, legacyOpen])
        let decodedPlist = try PropertyListDecoder().decode([Plan].self, from: plistData)
        XCTAssertEqual(decodedPlist, decodedJSON1)
    }

    func testBlockConvenienceFactoryAndIdentifiable() {
        let step = Step(stage: .hard, trigger: .time(45))
        let stepBlock = Block.step(step)
        XCTAssertEqual(stepBlock.id, step.id)

        let rbID = UUID()
        let rbBlock = Block.repeatBlock(id: rbID, rounds: 3, items: [stepBlock], finalRecovery: true)
        XCTAssertEqual(rbBlock.id, rbID)
        if case .repeatBlock(let rb) = rbBlock {
            XCTAssertEqual(rb.rounds, 3)
            XCTAssertTrue(rb.finalRecovery)
            XCTAssertEqual(rb.items, [stepBlock])
        } else {
            XCTFail("Expected .repeatBlock case")
        }
    }
}
