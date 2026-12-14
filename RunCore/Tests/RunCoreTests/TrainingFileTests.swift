import XCTest
@testable import RunCore

final class TrainingFileTests: XCTestCase {
    func testCoachExampleIsAValidTwoWeekPlan() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let example = try TrainingFile.parse(Data(contentsOf: project.appendingPathComponent("Examples/saturday.json")))
        XCTAssertEqual(example.kind, .plan)
        XCTAssertEqual(example.schedule?.map(\.week), [1, 2])
        XCTAssertEqual(example.schedule?.map(\.day), [6, 6])
        let plan = try XCTUnwrap(example.workouts?.first?.makePlan())
        XCTAssertEqual(plan.bodyStepCount, 8)
        XCTAssertEqual(plan.warmup + plan.cooldown, 600)
        XCTAssertEqual(try TrainingFile.parse(example.data()), example)
    }

    func testNativeRoundTrip() throws {
        let nested = Plan(name: "Sets", blocks: [.repeatBlock(rounds: 3, items: [
            .repeatBlock(rounds: 2, items: [
                .step(Step(stage: .hard, trigger: .distance(800), pace: 320, heart: 145)),
                .step(Step(stage: .walk, trigger: .manual))
            ])
        ])], warmup: 80, cooldown: 90)
        for var plan in Plan.presets + [nested] {
            plan.scheduledDay = Date()
            plan.sourceWorkoutID = UUID()
            let file = TrainingFile(kind: .workout, title: plan.name, workouts: [.init(plan, id: "w1")])
            let data = try file.data()
            let imported = try XCTUnwrap(TrainingFile.parse(data).workouts?.first?.makePlan())
            XCTAssertTrue(imported.matches(plan))
            XCTAssertEqual(TrainingFile.Workout(imported, id: "w1"), file.workouts?.first)
            XCTAssertNotEqual(imported.id, plan.id)
            XCTAssertNil(imported.scheduledDay)
            XCTAssertNil(imported.sourceWorkoutID)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(plan.id.uuidString))
        }
    }

    func testDocumentContractAndLimits() throws {
        let valid = #"{"schema":"interval-run.training/v1","kind":"plan","title":"Strides","workouts":[{"id":"x","name":"Jog","blocks":[{"repeat":3,"steps":[{"stage":"easy","seconds":30}],"finalRecovery":true}]}],"schedule":[{"week":1,"day":6,"workout":"x"}]}"#
        XCTAssertNoThrow(try TrainingFile.parse(Data(valid.utf8)))
        for (a,b) in [("v1","v9"),("30","-1"),("30","30,\"manual\":true"),("30","30,\"action\":\"send\""),
                      ("\"day\":6","\"day\":8"),("\"repeat\":3","\"repeat\":2000"),("\"id\":\"x\"","\"id\":\"z\"")] {
            XCTAssertThrowsError(try TrainingFile.parse(Data(valid.replacingOccurrences(of: a, with: b).utf8)))
        }
        XCTAssertThrowsError(try TrainingFile.parse(Data(repeating: 91, count: 10000)))
        XCTAssertThrowsError(try TrainingFile.parse(Data(repeating: 32, count: 1_000_001)))
    }

    func testCoachTextKeepsLineBreaksAndJoinedCharacters() throws {
        var plan = Plan.presets[0]
        plan.name = "Club 🏃‍♀️ " + String(repeating: "a", count: 110)
        var file = TrainingFile(kind: .workout, title: plan.name, workouts: [.init(plan, id: "w")])
        file.author = " "
        file.notes = "هفته‌ی اول\nSecond line\t🏃‍♀️"
        XCTAssertEqual(try TrainingFile.parse(file.data()), file)
        file.notes = "hidden\u{202e}direction"
        XCTAssertThrowsError(try file.data())
        file.notes = "control\u{0}text"
        XCTAssertThrowsError(try file.data())
    }
}
