import Foundation
import RunCore

struct TrainingRoutine: Codable, Equatable, Sendable {
    var automatic = true
    var backups = Set<Int>()
    var reminders = false
    var hour = 7
    var minute = 0
    var lead = 30

    var valid: Bool {
        backups.isSubset(of: Set(1...7)) && (0..<24).contains(hour) && (0..<60).contains(minute) && (0...1440).contains(lead)
    }

    func start(on day: Date) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day.trainingDay
    }

    func reminder(for day: Date) -> Date {
        start(on: day).addingTimeInterval(-60 * Double(lead))
    }
}

extension TrainingSchedule {
    // Later runs in a dated plan stay locked until one starting run has a check-in.
    // Reuse the next forecast slot, including for calendars saved before this repair.
    mutating func recoverAssessment(history: [Record], now: Date) {
        guard let goal, goal.needsRun, let race = goal.event?.trainingDay, !paused, !reached else { return }
        let assessments = sessions.filter {
            !$0.pinned && $0.day >= goal.started.trainingDay && $0.plan.sourceWorkoutID == nil
        }
        guard !assessments.isEmpty, assessments.allSatisfy({ $0.skipped && $0.record(in: history) == nil }),
              let index = sessions.firstIndex(where: {
                  !$0.pinned && !$0.skipped && $0.day >= max(now.trainingDay, goal.started.trainingDay) &&
                  $0.day < race.addingDays(-1) && $0.record(in: history) == nil
              }) else { return }
        let slot = sessions[index]
        var assessment = PlannedRun.easy(on: slot.day, minutes: min(12, goal.limit, slot.minutes),
                                         walking: true, baseline: true)
        assessment.plan.id = slot.id
        assessment.lastMissedOn = slot.lastMissedOn
        sessions[index] = assessment
    }

    mutating func recordMiss(_ run: PlannedRun) {
        guard !run.pinned, let index = sessions.firstIndex(where: { $0.id == run.id }) else { return }
        let day = run.day.trainingDay
        sessions[index].lastMissedOn = day
        if !missedDays.contains(day) {
            missedDates = Array((missedDays + [day]).suffix(365))
        }
    }
}

extension TrainingState {
    @discardableResult
    mutating func undoChange(history: [Record], now: Date = .now) -> Bool {
        guard let undo else { return false }
        let recorded = Set(history.filter { $0.eligibleForTraining && $0.engine.elapsed > 0 }.map(\.engine.plan.id))
        let restored = undo.sessions.filter { recorded.contains($0.id) }
        guard restored == schedule.sessions.filter({ recorded.contains($0.id) }) else { return false }
        schedule = undo
        self.undo = nil
        _ = log.popLast()
        // Reopening the app on the same day must not immediately undo the user's undo.
        automaticHoldUntil = now.trainingDay.addingDays(1)
        revision = UUID()
        return true
    }

    /// Only the active week is mutable. Enumerate up to three generated sessions,
    /// preferring the fewest changes, then the smallest shift in days.
    private func placement(_ run: PlannedRun, requested: Date?, history: [Record],
                           now: Date, in original: TrainingSchedule) -> TrainingSchedule? {
        guard let goal = original.goal else { return nil }
        let today = now.trainingDay
        let anchor = goal.event == nil ? original.weekStart : goal.started.trainingDay
        let start = anchor.addingDays(max(0, anchor.days(to: run.day)) / 7 * 7)
        let end = min(start.addingDays(7), goal.event?.trainingDay.addingDays(-1) ?? .distantFuture)
        guard today < end else { return nil }
        let done = Set(history.filter { $0.eligibleForTraining && $0.engine.elapsed > 0 }.map(\.engine.plan.id))
        let adjustable = original.sessions.filter {
            $0.id == run.id || (!$0.skipped && !$0.pinned && !done.contains($0.id) &&
                $0.day >= max(start, today) && $0.day < end && $0.day >= run.day)
        }
        guard (1...3).contains(adjustable.count), adjustable.first?.id == run.id else { return nil }
        let ids = Set(adjustable.map(\.id))
        var blocked = Set(original.missedDays.map(\.trainingDay))
        func protect(_ date: Date) {
            let day = date.trainingDay
            blocked.formUnion([day.addingDays(-1), day, day.addingDays(1)])
        }
        for fixed in original.sessions where !fixed.skipped && !ids.contains(fixed.id) {
            if fixed.day >= start.addingDays(-1) && fixed.day < end.addingDays(1) { protect(fixed.day) }
        }
        for record in history where record.eligibleForTraining && record.date >= start.addingDays(-1) && record.date <= now {
            protect(record.date)
        }
        let days = goal.days.union(routine.backups)
        let choices = (0..<7).map { start.addingDays($0) }.filter {
            $0 >= today && $0 < end && days.contains($0.weekdayIndex) && !blocked.contains($0)
        }
        var bestCost = Int.max
        var best: [Date] = []
        func assign(_ selected: [Date], cost: Int) {
            guard cost < bestCost else { return }
            guard selected.count < adjustable.count else { best = selected; bestCost = cost; return }
            let next = adjustable[selected.count]
            for date in choices {
                if let last = selected.last, date < last.addingDays(2) { continue }
                if next.id == run.id, let requested {
                    guard date == requested.trainingDay else { continue }
                } else {
                    guard date >= next.day.trainingDay, next.id != run.id || date > next.day.trainingDay else { continue }
                    // Do not rebook into a time slot that has already passed today.
                    if date == today && date != next.day.trainingDay && routine.start(on: today) <= now { continue }
                }
                let shift = abs(date.days(to: next.day))
                assign(selected + [date], cost: cost + (shift == 0 ? 0 : 30 + shift))
            }
        }
        assign([], cost: 0)
        guard best.count == adjustable.count else { return nil }
        var output = original
        for (session, day) in zip(adjustable, best) {
            guard let index = output.sessions.firstIndex(where: { $0.id == session.id }) else { return nil }
            output.sessions[index].day = day
            output.sessions[index].skipped = false
        }
        output.sessions.sort { $0.day < $1.day }
        return output
    }

    mutating func editRun(_ run: PlannedRun, day: Date, minutes: Int, history: [Record], now: Date = .now) throws {
        let day = day.trainingDay
        guard let index = schedule.sessions.firstIndex(where: { $0.id == run.id }), schedule.sessions[index] == run,
              run.record(in: history) == nil, day >= now.trainingDay, day.safeTrainingDate else {
            throw TrainingIssue("This run has changed or finished. Reopen the schedule to choose another.")
        }
        var proposed = schedule
        if let goal = proposed.goal, !run.pinned {
            if goal.needsRun, run.skipped, run.plan.sourceWorkoutID == nil,
               proposed.sessions.contains(where: {
                   !$0.pinned && !$0.skipped && $0.day >= goal.started.trainingDay && $0.plan.sourceWorkoutID == nil
               }) {
                throw TrainingIssue("Adjust the current starting run instead, or undo the skip.")
            }
            let cap = goal.needsRun && run.plan.sourceWorkoutID == nil ? min(12, goal.limit) : goal.limit
            guard (1...cap).contains(minutes), goal.event.map({ day < $0.trainingDay }) ?? true else {
                throw TrainingIssue("Use 1–\(cap) minutes and choose a day before the event.")
            }
        } else if run.pinned && minutes != run.minutes {
            throw TrainingIssue("Only the date can change for a trainer workout.")
        }
        if day != run.day.trainingDay || run.skipped {
            guard proposed.goal?.reservedForRace(day) != true else {
                throw TrainingIssue("Keep race day and the day before it free.")
            }
            if !run.pinned, let goal = proposed.goal, day != run.day.trainingDay,
               !goal.days.union(routine.backups).contains(day.weekdayIndex) {
                throw TrainingIssue("Choose a running day, or add a backup day in Routine.")
            }
            if !run.pinned, let goal = proposed.goal {
                let anchor = goal.event == nil ? proposed.weekStart : goal.started.trainingDay
                let start = anchor.addingDays(max(0, anchor.days(to: day)) / 7 * 7)
                let end = start.addingDays(7)
                let others = proposed.sessions.filter {
                    $0.id != run.id && !$0.skipped && !$0.pinned && $0.day >= start && $0.day < end
                }
                guard others.count < max(1, min(3, goal.weeklyFrequency)) else {
                    throw TrainingIssue("That week already has all your runs. Choose a different week.")
                }
            }
            let gap = !proposed.sessions.contains { $0.id != run.id && !$0.skipped && abs($0.day.days(to: day)) < 2 }
                && !history.contains { $0.eligibleForTraining && abs($0.date.days(to: day)) < 2 }
            if gap {
                proposed.sessions[index].day = day
                proposed.sessions[index].skipped = false
            } else if !run.pinned, let revised = placement(run, requested: day, history: history, now: now, in: proposed) {
                proposed = revised
            } else { throw TrainingIssue("Choose an open date with a rest day on either side.") }
        }
        if run.day.trainingDay < now.trainingDay { proposed.recordMiss(run) }
        if let i = proposed.sessions.firstIndex(where: { $0.id == run.id }) {
            proposed.sessions[i] = proposed.sessions[i].resized(minutes: minutes)
        }
        proposed.sessions.sort { $0.day < $1.day }
        guard schedule != proposed else { return }
        accept(proposed, label: changeLabel(proposed, fallback: "Updated \(run.plan.name) to \(minutes) min"))
    }

    private func changeLabel(_ proposed: TrainingSchedule, fallback: String) -> String {
        let previous = Dictionary(schedule.sessions.map { ($0.id, $0.day) }, uniquingKeysWith: { a, _ in a })
        let shifts = proposed.sessions.compactMap { session -> String? in
            guard let old = previous[session.id], old.trainingDay != session.day.trainingDay else { return nil }
            let style = Date.FormatStyle().month(.abbreviated).day()
            return old.formatted(style) + " → " + session.day.formatted(style)
        }
        return shifts.isEmpty ? fallback : "Routine updated · " + shifts.joined(separator: " · ")
    }

    private func mayAdapt(_ history: [Record], now: Date) -> Bool {
        guard !schedule.paused, !schedule.reached, schedule.goal != nil else { return false }
        let last = history.first { $0.eligibleForTraining && $0.date <= now }
        return last.flatMap { checkins[$0.id] } != .pain
    }

    private func afterMiss(_ run: PlannedRun, history: [Record], now: Date,
                           in original: TrainingSchedule) -> TrainingSchedule {
        var revised = original
        if routine.automatic && mayAdapt(history, now: now),
           let replacement = placement(run, requested: nil, history: history, now: now, in: original) {
            revised = replacement
        } else if let i = revised.sessions.firstIndex(where: { $0.id == run.id }) {
            revised.sessions[i].skipped = true
        }
        revised.recordMiss(run)
        revised.recoverAssessment(history: history, now: now)
        return revised
    }

    mutating func markMissed(_ run: PlannedRun, history: [Record], now: Date = .now) throws {
        guard !run.pinned, !run.skipped, run.day.trainingDay <= now.trainingDay,
              schedule.sessions.contains(run), run.record(in: history) == nil else {
            throw TrainingIssue("Only a due, unfinished training run can be marked missed.")
        }
        let revised = afterMiss(run, history: history, now: now, in: schedule)
        let fallback = routine.automatic && mayAdapt(history, now: now)
            ? "Missed run · No backup day fits around rest days. Other runs stay in place."
            : "Missed run · Other runs stay in place."
        accept(revised, label: changeLabel(revised, fallback: fallback))
    }

    /// On day rollover or activation, extend old one-week calendars and process a
    /// missed day once. No launch-time assumptions about workouts still recording.
    @discardableResult
    mutating func reconcile(history: [Record], now: Date = .now) -> Bool {
        guard let goal = schedule.goal, !schedule.paused, !schedule.reached else { return false }
        let today = now.trainingDay
        let original = schedule
        if let race = goal.event?.trainingDay, race > today {
            if schedule.projectedThrough != race {
                let firstNew = max(schedule.weekStart.addingDays(7), today)
                schedule.fillCalendar(from: firstNew, previous: history.first(where: { $0.eligibleForTraining })?.date)
            }
            let offset = max(0, goal.started.days(to: today) / 7)
            schedule.week = offset + 1
            schedule.weekStart = goal.started.trainingDay.addingDays(offset * 7)
        }
        if routine.automatic && (automaticHoldUntil ?? .distantPast) <= now && mayAdapt(history, now: now) {
            let done = Set(history.filter { $0.eligibleForTraining && $0.engine.elapsed > 0 }.map(\.engine.plan.id))
            let overdue = schedule.sessions.filter {
                !$0.pinned && !$0.skipped && $0.day >= goal.started.trainingDay && $0.day.trainingDay < today &&
                !done.contains($0.id) && (!goal.needsRun || $0.plan.sourceWorkoutID == nil)
            }
            if !overdue.isEmpty {
                var proposed = schedule
                for run in overdue { proposed = afterMiss(run, history: history, now: now, in: proposed) }
                let label = changeLabel(proposed, fallback: "Missed \(overdue.count == 1 ? "a run" : "\(overdue.count) runs") · No suitable backup days. No extra sessions added.")
                accept(proposed, label: label)
            }
        }
        schedule.recoverAssessment(history: history, now: now)
        return schedule != original
    }
}
