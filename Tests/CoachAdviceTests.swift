import XCTest
import Foundation
import RunCore
@testable import IntervalRun

final class CoachAdviceTests: XCTestCase {
    private let now = Date().trainingDay.addingTimeInterval(3600)

    private func completed(_ run: PlannedRun) -> Record {
        var engine = Engine(plan: run.plan)
        engine.update(elapsed: Double(run.minutes * 60), meters: 3000)
        return Record(id: UUID(), date: run.day, engine: engine, heart: [137], averageHeart: 137,
                      energy: 601, samples: [212])
    }

    private func seed() -> (TrainingState, [Record]) {
        var goal = RunGoal()
        goal.days = Set(1...7)
        goal.started = now.addingDays(-14)
        goal.event = now.addingDays(35)
        let days = [-2, 0, 2, 4, 6, 9, 15]
        var runs = days.map { PlannedRun.easy(on: now.trainingDay.addingDays($0), minutes: 20, walking: $0 == 2) }
        runs[1].plan.name = "Private sample name"
        runs[3].pinned = true
        runs[4].skipped = true
        let history = [completed(runs[1]), completed(runs[0])]
        let state = TrainingState(schedule: TrainingSchedule(goal: goal, sessions: runs, weekStart: now.trainingDay))
        return (state, history)
    }

    func testSelectedAnalysisIsPrivateReadOnlyAndUnitAware() throws {
        let (state, history) = seed()
        var draft = AdviceSession.Draft(.analysis, recordID: history[0].id)
        let basic = try AdviceSession(draft, state: state, history: history, miles: true, now: now)
        XCTAssertFalse(basic.prompt.contains("Private sample"))
        XCTAssertFalse(basic.prompt.contains(history[0].id.uuidString))
        XCTAssertFalse(basic.prompt.contains("min/mi"))
        XCTAssertFalse(basic.facts.joined().contains("137"))
        XCTAssertFalse(basic.prompt.contains("Goal ·"))
        draft.includePace = true
        let session = try AdviceSession(draft, state: state, history: history, miles: true, now: now)
        XCTAssertTrue(session.prompt.contains("10:44 min/mi"))
        XCTAssertFalse(session.prompt.contains("min/km"))
        let valid = "Your effort was steady.\n\(session.reference)"
        let result = try session.review(valid, state: state, history: history, now: now)
        XCTAssertNil(result.schedule)
        XCTAssertThrowsError(try session.review(valid + "\nAim · Finish comfortably", state: state, history: history, now: now))
        XCTAssertThrowsError(try basic.review(valid, state: state, history: history, now: now))
        XCTAssertThrowsError(try basic.review(String(repeating: "x", count: 66000), state: state, history: history, now: now))
    }

    func testMultipleWeeksRetainIdentityRestWalkBreaksAndCompletedSessions() throws {
        let (state, history) = seed()
        let request = try AdviceSession(.init(.plan), state: state, history: history, miles: false, now: now)
        let editable = request.sessions
        XCTAssertEqual(editable.map(\.id), [2, 5, 6].map { state.schedule.sessions[$0].id })
        let text = "Trim the longer runs.\n\(request.reference)\n"
        let lines = editable.map { AdviceSession.dateKey($0.day) + " · 15 min" }
        let reviewed = try request.review(text + lines.joined(separator: "\n"), state: state, history: history, now: now)
        let result = try XCTUnwrap(reviewed.schedule)
        XCTAssertEqual(result.goal, state.schedule.goal)
        XCTAssertEqual(result.sessions.map(\.minutes), [20, 20, 15, 20, 20, 15, 15])
        XCTAssertEqual(result.sessions.map(\.id), state.schedule.sessions.map(\.id))
        XCTAssertEqual(result.sessions.map(\.day), state.schedule.sessions.map(\.day))
        XCTAssertTrue(result.sessions[2].plan.steps.contains { $0.stage == .walk })
        for index in [0, 1, 3, 4] {
            let key = AdviceSession.dateKey(state.schedule.sessions[index].day)
            XCTAssertThrowsError(try request.review(text + key + " · 15 min", state: state, history: history, now: now))
        }
        let day = AdviceSession.dateKey(editable[0].day)
        for attack in ["\(day) · 14 min", "\(day) · 21 min", lines[0] + "\n" + lines[0], "Aim · Finish comfortably", "not a change"] {
            XCTAssertThrowsError(try request.review(text + attack, state: state, history: history, now: now))
        }
        var updated = state
        updated.revision = UUID()
        XCTAssertThrowsError(try request.review(text + lines[0], state: updated, history: history, now: now))
        XCTAssertThrowsError(try request.review(text + lines[0], state: state, history: [], now: now))
        XCTAssertThrowsError(try request.review(text + lines[0], state: state, history: history, now: now.addingDays(1)))
    }

    func testSingleRunAndFollowUpCannotChangeOtherDays() throws {
        let (state, history) = seed()
        var draft = AdviceSession.Draft(.workout, runID: state.schedule.sessions[5].id)
        let request = try AdviceSession(draft, state: state, history: history, miles: false, now: now)
        XCTAssertEqual(request.sessions.count, 1)
        let line = AdviceSession.dateKey(state.schedule.sessions[5].day) + " · 16 min"
        let prior = try request.review("A smaller run.\n\(request.reference)\n\(line)", state: state, history: history, now: now)
        draft.previous = prior.summary
        draft.question = "Can I save less time?"
        let retry = try AdviceSession(draft, state: state, history: history, miles: false, now: now)
        XCTAssertTrue(retry.prompt.contains(line))
        XCTAssertTrue(retry.prompt.contains("Can I save less time?"))
        XCTAssertFalse(retry.prompt.contains(request.reference))
        let wrong = AdviceSession.dateKey(state.schedule.sessions[2].day) + " · 15 min"
        XCTAssertThrowsError(try retry.review("Move.\n\(retry.reference)\n\(wrong)", state: state, history: history, now: now))
    }

    func testGoalRevisionRequiresValidFutureDateAndLeavesCurrentScheduleUntouched() throws {
        let (state, history) = seed()
        let request = try AdviceSession(.init(.goal), state: state, history: history, miles: false, now: now)
        let reply = "Consider a later date.\n\(request.reference)\n"
        let later = now.addingDays(50).trainingDay
        let change = try request.review(reply + "Race day · \(AdviceSession.dateKey(later))\nAim · Run without stopping",
                                        state: state, history: history, now: now)
        let proposed = try XCTUnwrap(change.schedule)
        XCTAssertEqual(proposed.goal?.event, later)
        XCTAssertEqual(proposed.goal?.aim, .steady)
        XCTAssertEqual(proposed.goal?.metres, state.schedule.goal?.metres)
        XCTAssertEqual(state.schedule.goal?.event, now.addingDays(35))
        XCTAssertTrue(proposed.sessions.contains(state.schedule.sessions[1]))
        XCTAssertTrue(proposed.sessions.contains(state.schedule.sessions[3]))
        for field in ["Race day · 2027-02-31", "Race day · \(AdviceSession.dateKey(now))", "Distance · 999999 m", "Aim · Hit a time", "Limit · 240 min"] {
            XCTAssertThrowsError(try request.review(reply + field, state: state, history: history, now: now))
        }
    }
}
