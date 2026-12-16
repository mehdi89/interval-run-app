import Foundation
import XCTest
import UserNotifications
import RunCore
@testable import IntervalRun

final class RaceEngineTests: XCTestCase {
    private let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 15))!

    private func plan(days: Int = 56, assessment: Bool = false) throws -> TrainingState {
        var goal = RunGoal()
        goal.level = .regular
        goal.started = start
        goal.event = start.addingDays(days)
        goal.metres = 42195
        goal.aim = .steady
        goal.limit = 60
        goal.needsRun = assessment
        goal.baselineMinutes = 40
        var state = TrainingState()
        state.routine.backups = [3,5]
        try state.schedule.replaceGoal(goal, history: [])
        return state
    }

    private func completed(_ run: PlannedRun, meters: Double = 4200) -> Record {
        var e = Engine(plan: run.plan)
        e.update(elapsed: Double(run.minutes * 60), meters: meters)
        return Record(id: UUID(), date: run.day, engine: e, heart: [], averageHeart: nil, energy: nil, samples: [])
    }

    func testCalendarIncludesEveryDateButNeverRaceDay() throws {
        for length in [1, 4, 39, 56, 120, 366, 540] {
            let state = try plan(days: length)
            let s = state.schedule
            let weeks = s.raceWeeks
            XCTAssertEqual(weeks.count, (length + 6) / 7)
            XCTAssertEqual(weeks.flatMap(\.sessions), s.sessions)
            XCTAssertEqual(weeks.last?.end, start.addingDays(length-1))
            for (i, week) in weeks.enumerated() {
                XCTAssertEqual(week.start, start.addingDays(i * 7))
                XCTAssertLessThanOrEqual(week.sessions.count, 3)
                XCTAssertTrue(week.sessions.allSatisfy { $0.minutes <= 40 && $0.day >= week.start && $0.day <= week.end })
            }
            XCTAssertTrue(s.sessions.allSatisfy { $0.day < start.addingDays(length - 1) && [2,4,7].contains($0.day.weekdayIndex) })
            XCTAssertEqual(Set(s.sessions.map(\.id)).count, s.sessions.count)
            XCTAssertTrue(zip(s.sessions, s.sessions.dropFirst()).allSatisfy { $0.day.days(to: $1.day) >= 2 })
        }
        let s = try plan().schedule
        XCTAssertEqual(s.raceWeeks[0].sessions.map(\.minutes), [30,30,40])
        XCTAssertLessThan(s.raceWeeks[7].sessions.last!.minutes, s.sessions[2].minutes)
        XCTAssertThrowsError(try plan(days: 1827))
    }

    func testCalendarLegacyPlanAndUndatedRoundTrip() throws {
        var state = try plan()
        state.schedule.sessions = Array(state.schedule.sessions.prefix(3))
        state.schedule.projectedThrough = nil
        state.savedRoutine = nil
        let raw = try JSONEncoder().encode(state)
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("savedRoutine"))
        var decoded = try JSONDecoder().decode(TrainingState.self, from: raw)
        XCTAssertEqual(decoded.routine, TrainingRoutine())
        XCTAssertTrue(decoded.reconcile(history: [], now: start))
        XCTAssertEqual(Array(decoded.schedule.sessions.prefix(3)), state.schedule.sessions)
        XCTAssertEqual(decoded.schedule.sessions.count, 24)
        XCTAssertFalse(decoded.reconcile(history: [], now: start))
        var goal = try XCTUnwrap(decoded.schedule.goal)
        goal.event = nil
        try decoded.schedule.replaceGoal(goal, history: [])
        XCTAssertEqual(decoded.schedule.sessions.count, 3)
        XCTAssertTrue(decoded.schedule.raceWeeks.isEmpty)
        XCTAssertFalse(decoded.reconcile(history: [], now: start))
    }

    func testCalendarUpgradeKeepsExactlyOneFirstAssessment() throws {
        var state = try plan(assessment: true)
        state.schedule.sessions = Array(state.schedule.sessions.prefix(1))
        state.schedule.projectedThrough = nil
        state.routine.reminders = true
        let first = try XCTUnwrap(state.schedule.sessions.first)
        XCTAssertTrue(state.reconcile(history: [], now: start))
        XCTAssertEqual(state.schedule.pending(in: [], now: start), [first])
        XCTAssertTrue(state.reminders(history: [completed(first)], now: start).isEmpty)
        XCTAssertNil(state.schedule.next(in: [completed(first)], now: start))
    }

    func testCalendarAssessmentKeepsForecastOffWatchUntilCheckIn() throws {
        var state = try plan(assessment: true)
        XCTAssertEqual(state.schedule.raceWeeks.count, 8)
        XCTAssertTrue(state.schedule.sessions.allSatisfy { $0.minutes <= 12 })
        let pending = state.schedule.pending(in: [], now: start)
        XCTAssertEqual(pending.count, 1)
        let first = try XCTUnwrap(pending.first)
        XCTAssertEqual(first.minutes, 12)
        let result = completed(first)
        XCTAssertNil(state.schedule.next(in: [result], now: start))
        state.checkins[result.id] = .comfortable
        let review = try XCTUnwrap(state.suggestion(history: [result], now: start))
        XCTAssertFalse(try XCTUnwrap(review.schedule.goal).needsRun)
        XCTAssertEqual(review.schedule.raceWeeks.count, 8)
        XCTAssertEqual(review.schedule.sessions.first?.id, first.id)
        XCTAssertTrue(review.changed.allSatisfy { $0.minutes <= 12 && $0.day >= self.start.addingDays(2) })
        XCTAssertNotNil(review.schedule.next(in: [result], now: start))
    }

    func testMissedAssessmentKeepsOneStartableRunAndCheckIn() throws {
        var state = try plan(assessment: true)
        state.routine.backups = []
        state.routine.reminders = true
        let original = state.schedule
        try state.markMissed(original.sessions[0], history: [], now: start)
        XCTAssertTrue(state.schedule.sessions[0].skipped)
        XCTAssertEqual(state.schedule.goal, original.goal)
        XCTAssertEqual(state.schedule.sessions.map(\.id), original.sessions.map(\.id))
        XCTAssertEqual(state.schedule.sessions.map(\.day), original.sessions.map(\.day))
        let next = try XCTUnwrap(state.schedule.next(in: [], now: start))
        XCTAssertEqual(next.id, original.sessions[1].id)
        XCTAssertNil(next.plan.sourceWorkoutID)
        XCTAssertEqual(state.schedule.pending(in: [], now: start), [next])
        XCTAssertEqual(state.reminders(history: [], now: start).map(\.start), [state.routine.start(on: next.day)])
        let result = completed(next)
        state.checkins[result.id] = .hard
        XCTAssertFalse(state.reconcile(history: [result], now: next.day.addingDays(1)))
        XCTAssertNil(state.schedule.next(in: [result], now: next.day))
        let review = try XCTUnwrap(state.suggestion(history: [result], now: next.day))
        XCTAssertEqual(review.schedule.goal?.needsRun, false)
        XCTAssertTrue(review.changed.allSatisfy { $0.minutes <= 9 })
        XCTAssertTrue(state.undoChange(history: [], now: start))
        XCTAssertEqual(state.schedule, original)
    }

    func testMissedAssessmentRecoversOnRolloverAndUpgrade() throws {
        for previouslySkipped in [false, true] {
            var state = try plan(assessment: true)
            state.routine.backups = []
            state.schedule.sessions[0].skipped = previouslySkipped
            let today = start.addingDays(7)
            XCTAssertTrue(state.reconcile(history: [], now: today))
            let next = try XCTUnwrap(state.schedule.next(in: [], now: today))
            XCTAssertEqual(next.day, today)
            XCTAssertNil(next.plan.sourceWorkoutID)
            XCTAssertFalse(state.reconcile(history: [], now: today))
        }
    }

    func testMissedAssessmentRepeatedSkipDoesNotUnlockOtherForecasts() throws {
        var state = try plan(assessment: true)
        state.routine.automatic = false
        let first = state.schedule.sessions[0]
        try state.markMissed(first, history: [], now: start)
        XCTAssertThrowsError(try state.editRun(state.schedule.sessions[0], day: start, minutes: 12,
                                               history: [], now: start))
        let second = try XCTUnwrap(state.schedule.next(in: [], now: start))
        try state.markMissed(second, history: [], now: second.day)
        let next = try XCTUnwrap(state.schedule.next(in: [], now: second.day))
        XCTAssertEqual(next.id, state.schedule.sessions[2].id)
        XCTAssertEqual(state.schedule.pending(in: [], now: second.day), [next])
        let result = completed(next)
        state.checkins[result.id] = .comfortable
        let review = try XCTUnwrap(state.suggestion(history: [result], now: next.day))
        XCTAssertEqual(review.schedule.goal?.baselineID, result.id)
    }

    func testCalendarFirstHardCheckInIsConsumedOnce() throws {
        var state = try plan(assessment: true)
        let r = completed(try XCTUnwrap(state.schedule.sessions.first))
        state.checkins[r.id] = .hard
        let new = try XCTUnwrap(state.suggestion(history: [r], now: start))
        XCTAssertTrue(new.changed.allSatisfy { $0.minutes <= 9 })
        state.accept(new.schedule, label: "Checked in")
        XCTAssertNil(state.suggestion(history: [r], now: start))
    }

    func testRebookingManualAndAutomaticWithUndoAndNoDuplicates() throws {
        var state = try plan()
        let old = state.schedule
        try state.markMissed(old.sessions[0], history: [], now: start)
        XCTAssertEqual(state.schedule.current.map(\.day), [1,3,5].map { start.addingDays($0) })
        XCTAssertEqual(state.schedule.missedDays, [start])
        XCTAssertEqual(old.goal, state.schedule.goal)
        XCTAssertEqual(old.sessions.map(\.plan), state.schedule.sessions.map(\.plan))
        XCTAssertTrue(state.log.last?.contains("→") == true)
        state.undoChange(history: [], now: start)
        XCTAssertEqual(old, state.schedule)
        XCTAssertTrue(state.reconcile(history: [], now: start.addingDays(1)))
        XCTAssertEqual(state.schedule.sessions[0].day, start.addingDays(1))
        XCTAssertFalse(state.reconcile(history: [], now: start.addingDays(1)))
        state.undoChange(history: [], now: start.addingDays(1))
        XCTAssertFalse(state.reconcile(history: [], now: start.addingDays(1)))
        XCTAssertEqual(state.schedule, old)
        state.routine.automatic = false
        XCTAssertFalse(state.reconcile(history: [], now: start.addingDays(2)))
        try state.markMissed(old.sessions[0], history: [], now: start)
        XCTAssertTrue(state.schedule.sessions[0].skipped)
        XCTAssertEqual(state.schedule.sessions[1], old.sessions[1])
    }

    func testRebookingCannotUndoARecordedSessionOrPinOnRaceDay() throws {
        var s = try plan()
        XCTAssertFalse(s.schedule.canPlace(start.addingDays(56)))
        XCTAssertFalse(s.schedule.canPlace(start.addingDays(55)))
        var nearRace = try plan(days: 6)
        XCTAssertEqual(nearRace.schedule.sessions.count, 2)
        nearRace.routine.backups = []
        let last = try XCTUnwrap(nearRace.schedule.sessions.last)
        XCTAssertThrowsError(try nearRace.editRun(last, day: start.addingDays(5), minutes: 15, history: [], now: start))
        try nearRace.markMissed(last, history: [], now: last.day)
        XCTAssertTrue(nearRace.schedule.sessions.last?.skipped == true)
        try s.markMissed(s.schedule.sessions[0], history: [], now: start)
        let recorded = completed(s.schedule.sessions[0])
        let calendar = s.schedule
        XCTAssertFalse(s.undoChange(history: [recorded], now: start.addingDays(1)))
        XCTAssertEqual(s.schedule, calendar)
        let two = PlannedRun.easy(on: start, minutes: 2, walking: true)
        XCTAssertThrowsError(try AdviceRequest.resize(two, to: 1))
        XCTAssertEqual(try AdviceRequest.resize(two, to: 2), two)
    }

    func testRebookingNoRoomRepeatedMissAndPinned() throws {
        var state = try plan()
        state.schedule.sessions[1].pinned = true
        let old = state.schedule
        try state.markMissed(old.sessions[0], history: [], now: start)
        XCTAssertTrue(state.schedule.sessions[0].skipped)
        XCTAssertEqual(state.schedule.sessions[1], old.sessions[1])
        XCTAssertThrowsError(try state.markMissed(old.sessions[1], history: [], now: start.addingDays(2)))
        XCTAssertThrowsError(try state.markMissed(old.sessions[0], history: [], now: start))
        XCTAssertThrowsError(try state.markMissed(old.sessions[2], history: [], now: start))
        state = try plan()
        let history = [completed(state.schedule.sessions[0])]
        XCTAssertThrowsError(try state.markMissed(state.schedule.sessions[0], history: history, now: start))
        for offset in 1...56 {
            _ = state.reconcile(history: history, now: start.addingDays(offset))
            let active = state.schedule.sessions.filter { !$0.skipped }
            XCTAssertTrue(zip(active, active.dropFirst()).allSatisfy { $0.day.days(to: $1.day) >= 2 })
            XCTAssertTrue(active.allSatisfy { $0.day < self.start.addingDays(56) })
            XCTAssertEqual(state.schedule.sessions.count, 24)
        }
        XCTAssertEqual(state.schedule.sessions.filter { !$0.skipped }.map(\.id), [history[0].engine.plan.id])
        XCTAssertEqual(state.schedule.goal, old.goal)
    }

    func testRebookingRespectsDisabledAndPastTimesAndSafetyCheckIn() throws {
        var s = try plan()
        var t = s
        let first = s.schedule.sessions[0]
        s.routine.backups = []
        try s.markMissed(first, history: [], now: start)
        XCTAssertTrue(s.schedule.sessions[0].skipped)
        s = t
        XCTAssertTrue(s.reconcile(history: [], now: start.addingDays(1).addingTimeInterval(8 * 3600)))
        XCTAssertTrue(s.schedule.sessions[0].skipped)
        let previous = completed(.easy(on: start.addingDays(-2), minutes: 20, walking: false))
        t.checkins[previous.id] = .pain
        XCTAssertFalse(t.reconcile(history: [previous], now: start.addingDays(1)))
    }

    func testRebookingDirectEditPreservesIdentityAndConstraints() throws {
        var state = try plan()
        var limited = state
        var goal = try XCTUnwrap(limited.schedule.goal)
        goal.weeklyFrequency = 2
        try limited.schedule.replaceGoal(goal, history: [])
        let opening = try XCTUnwrap(limited.schedule.sessions.first)
        XCTAssertThrowsError(try limited.editRun(opening, day: start.addingDays(12), minutes: 20, history: [], now: start))
        XCTAssertEqual(limited.schedule.sessions.first, opening)
        let old = state.schedule
        let first = old.sessions[0]
        XCTAssertThrowsError(try state.editRun(first, day: start, minutes: 61, history: [], now: start))
        XCTAssertThrowsError(try state.editRun(first, day: start.addingDays(56), minutes: 10, history: [], now: start))
        XCTAssertThrowsError(try state.editRun(first, day: start.addingDays(1), minutes: 10, history: [completed(first)], now: start))
        try state.editRun(first, day: start.addingDays(1), minutes: 20, history: [], now: start)
        XCTAssertEqual(state.schedule.sessions[0].minutes, 20)
        XCTAssertEqual(state.schedule.sessions[0].id, first.id)
        XCTAssertEqual(state.schedule.current.map(\.day), [1,3,5].map { start.addingDays($0) })
        XCTAssertEqual(state.schedule.goal, old.goal)
        XCTAssertThrowsError(try state.editRun(first, day: start, minutes: 10, history: [], now: start))
    }

    func testReminderConsentDateMoveCompletionPauseAndDisable() throws {
        var state = try plan()
        XCTAssertTrue(state.reminders(history: [], now: start).isEmpty)
        state.routine.reminders = true
        let original = state.reminders(history: [], now: start)
        XCTAssertEqual(original.count, 24)
        let first = try XCTUnwrap(original.first)
        XCTAssertEqual(first.fire, start.addingTimeInterval(6.5 * 3600))
        XCTAssertEqual(first.start, start.addingTimeInterval(7 * 3600))
        XCTAssertTrue(first.id.hasPrefix(RunReminder.prefix))
        let request = first.request()
        XCTAssertEqual((request.trigger as? UNCalendarNotificationTrigger)?.dateComponents.minute, 30)
        XCTAssertTrue(request.content.body.contains("30"))
        XCTAssertFalse(request.content.body.contains("42195"))
        let firstRun = state.schedule.sessions[0]
        try state.markMissed(firstRun, history: [], now: start)
        let updated = state.reminders(history: [], now: start)
        XCTAssertEqual(updated.first?.id, first.id)
        XCTAssertEqual(updated.first?.fire, first.fire.addingDays(1))
        let recordedOnWatch = completed(firstRun)
        XCTAssertFalse(state.reminders(history: [recordedOnWatch], now: start).contains { $0.id == first.id })
        XCTAssertFalse(state.reminders(history: [], now: start, excluding: firstRun.id).contains { $0.id == first.id })
        state.schedule.paused = true
        XCTAssertTrue(state.reminders(history: [], now: start).isEmpty)
        state.schedule.paused = false
        state.routine.reminders = false
        XCTAssertTrue(state.reminders(history: [], now: start).isEmpty)
    }

    func testReminderBackupRoundTripAndQueueBounds() throws {
        var state = try plan(days: 365)
        state.routine.hour = 0
        state.routine.lead = 15
        state.routine.reminders = true
        let decoded = try JSONDecoder().decode(TrainingState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.routine, state.routine)
        let queue = decoded.reminders(history: [], now: start)
        XCTAssertEqual(queue.count, 48)
        XCTAssertEqual(queue.first?.fire, start.addingDays(2).addingTimeInterval(-900))
        state.routine.hour = 99
        XCTAssertTrue(state.reminders(history: [], now: start).isEmpty)
    }

    func testOutlookMeasuredEvidenceOnlyAndNoCompletionCreditForMoves() throws {
        var s = try plan()
        let early = s.outlook(history: [], now: start)
        XCTAssertEqual(early.title, "Too early to tell")
        try s.markMissed(s.schedule.sessions[0], history: [], now: start)
        XCTAssertEqual(s.outlook(history: [], now: start).completed, 0)
        let history = s.schedule.sessions.prefix(6).enumerated().map { completed($1, meters: 5000 + Double($0) * 300) }
        for r in history { s.checkins[r.id] = .comfortable }
        let now = start.addingDays(12)
        let verdict = s.outlook(history: history, now: now)
        XCTAssertEqual(verdict.completed, 6)
        XCTAssertEqual(verdict.checks.map(\.actual), [5600, 6500])
        XCTAssertEqual(verdict.title, "At risk")
        s.schedule.goal?.metres = 10000
        XCTAssertEqual(s.outlook(history: history, now: now).title, "On track so far")
        XCTAssertEqual(s.outlook(history: [], now: now).completed, 0)
        s.schedule.paused = true
        XCTAssertEqual(s.outlook(history: history, now: now).title, "Paused")
    }

    func testOutlookKeepsOverdueRunInAttendanceUntilCompletedExactlyOnce() throws {
        var state = try plan()
        let now = start.addingDays(1)
        let original = state.schedule.sessions[0]
        XCTAssertEqual(state.outlook(history: [], now: now).due, 1)
        var manual = state
        try manual.editRun(original, day: now, minutes: 25, history: [], now: now)
        XCTAssertEqual(manual.outlook(history: [], now: now).due, 1)
        XCTAssertTrue(state.reconcile(history: [], now: now))
        let moved = state.schedule.sessions[0]
        XCTAssertEqual(moved.day, now)
        XCTAssertEqual(moved.id, original.id)
        let replay = try JSONDecoder().decode(TrainingState.self, from: JSONEncoder().encode(state))
        let pending = replay.outlook(history: [], now: now)
        XCTAssertEqual(pending.due, 1)
        XCTAssertEqual(pending.completed, 0)
        let credited = replay.outlook(history: [completed(moved)], now: now)
        XCTAssertEqual(credited.due, 1)
        XCTAssertEqual(credited.completed, 1)
        XCTAssertEqual(replay.outlook(history: [], now: now.addingDays(1)).due, 1)
    }

    func testOutlookUsesOnlyDisplayedChecksWhenOlderWeekWouldReverseTrend() throws {
        var state = try plan()
        state.schedule.goal?.event = nil
        state.schedule.goal?.metres = 10000
        let distances = [4200.0, 5400, 6800, 5200]
        let runs = distances.indices.map { PlannedRun.easy(on: start.addingDays(7 * $0), minutes: 40, walking: false) }
        state.schedule.sessions = runs
        let records = runs.enumerated().map { completed($1, meters: distances[$0]) }
        for record in records { state.checkins[record.id] = .comfortable }
        let verdict = state.outlook(history: records, now: start.addingDays(23))
        XCTAssertEqual(verdict.completed, 4)
        XCTAssertEqual(verdict.checks.map(\.actual), [5400, 6800, 5200])
        XCTAssertEqual(verdict.title, "At risk")
    }

    func testCalendarHardCheckinIsReviewedOnlyOnce() throws {
        var state = try plan()
        let effort = completed(state.schedule.sessions[0])
        state.checkins[effort.id] = .hard
        let change = try XCTUnwrap(state.suggestion(history: [effort], now: start))
        XCTAssertEqual(change.changed.count, 1)
        XCTAssertLessThan(change.changed[0].minutes, state.schedule.sessions[1].minutes)
        state.accept(change.schedule, label: "Easy")
        XCTAssertNil(state.suggestion(history: [effort], now: start))
        XCTAssertEqual(state.schedule.sessions.first?.id, effort.engine.plan.id)
    }
}
