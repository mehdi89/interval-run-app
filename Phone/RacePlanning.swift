import Foundation
import RunCore

struct RaceWeek: Identifiable, Sendable {
    let index: Int
    let start: Date
    let end: Date
    let phase: String
    let sessions: [PlannedRun]
    var id: Int { index }
}

extension Date {
    func days(to other: Date) -> Int {
        Calendar.current.dateComponents([.day], from: trainingDay, to: other.trainingDay).day ?? 0
    }
}

extension PlannedRun {
    var minimumAdviceMinutes: Int {
        let preserved = plan.steps.contains { $0.stage == .walk } ? 2 : 1
        return min(minutes, max(preserved, minutes * 3 / 4))
    }

    /// Changes only generated sessions. Keep the workout ID used by Watch and history.
    func resized(minutes: Int) -> PlannedRun {
        guard !pinned, (1...240).contains(minutes), minutes != self.minutes else { return self }
        var copy = self
        let walk = plan.steps.contains { $0.stage == .walk } || plan.name == "Easy run / walk"
        copy.plan = Self.easy(on: day, minutes: minutes, walking: walk, baseline: plan.sourceWorkoutID == nil).plan
        copy.plan.id = id
        copy.plan.name = plan.name
        copy.plan.sourceWorkoutID = plan.sourceWorkoutID
        return copy
    }
}

extension TrainingSchedule {
    var raceWeeks: [RaceWeek] {
        guard let goal, let end = goal.event?.trainingDay else { return [] }
        let start = goal.started.trainingDay
        let length = start.days(to: end)
        guard (1...1826).contains(length) else { return [] }
        let groups = Dictionary(grouping: sessions.filter { $0.day >= start && $0.day < end }) {
            start.days(to: $0.day) / 7
        }
        return (0..<((length + 6) / 7)).map { index in
            let first = start.addingDays(index * 7)
            return RaceWeek(index: index, start: first, end: min(first.addingDays(6), end.addingDays(-1)),
                            phase: Self.phase(index, remaining: length - index * 7), sessions: groups[index] ?? [])
        }
    }

    private static func phase(_ index: Int, remaining: Int) -> String {
        if remaining <= 7 { return "Race week" }
        if remaining <= 14 { return "Taper" }
        if index == 0 { return "Settle in" }
        if index % 4 == 3 { return "Recovery" }
        return index == 1 ? "Base" : "Build"
    }

    /// Future weeks are conservative forecasts. Never infer readiness or increase the
    /// accepted duration to make the deadline. Repeated check-ins can prompt a new review.
    mutating func fillCalendar(from start: Date, previous: Date?) {
        guard var template = goal, let race = template.event?.trainingDay else { return }
        let anchor = template.started.trainingDay
        guard (1...1826).contains(anchor.days(to: race)) else { return }
        var protected = Set<Date>()
        func reserve(_ date: Date) {
            let day = date.trainingDay
            protected.formUnion([day.addingDays(-1), day, day.addingDays(1)])
        }
        reserve(race)
        if let previous { reserve(previous) }
        for session in sessions where !session.skipped { reserve(session.day) }
        var cursor = max(start.trainingDay, anchor)
        var assessment = template.needsRun && !sessions.contains {
            !$0.pinned && $0.day >= anchor && $0.plan.sourceWorkoutID == nil
        }
        if template.needsRun && !assessment {
            template.walkBreaks = true
            template.baselineMinutes = min(12, template.limit)
        }
        while cursor < race {
            let index = anchor.days(to: cursor) / 7
            let end = min(anchor.addingDays((index + 1) * 7), race)
            let phase = Self.phase(index, remaining: cursor.days(to: race))
            let factor: Int
            switch phase {
            case "Race week": factor = 55
            case "Taper": factor = 75
            case "Recovery": factor = 80
            default: factor = 100
            }
            let cap = assessment ? min(12, template.limit) : template.initialMinutes
            let longest = max(1, cap * factor / 100)
            let count = max(1, min(template.weeklyFrequency, 3))
            var slots: [Date] = []
            while cursor < end {
                if slots.count < count && template.days.contains(cursor.weekdayIndex) && !protected.contains(cursor) {
                    slots.append(cursor)
                    reserve(cursor)
                }
                cursor = cursor.addingDays(1)
            }
            for day in slots {
                let short = cap >= 15 ? max(5, cap * 3 / 20 * 5) : cap
                let planned = day == slots.last ? longest : max(1, short * factor / 100)
                let duration = assessment ? min(12, template.limit) : planned
                let walk = assessment || (template.walkBreaks ?? (template.level == .new))
                sessions.append(.easy(on: day, minutes: duration, walking: walk, baseline: assessment))
                if assessment {
                    assessment = false
                    template.walkBreaks = true
                    template.baselineMinutes = duration
                    template.needsRun = false
                }
            }
        }
        sessions.sort { $0.day < $1.day }
        projectedThrough = race
    }

    /// Do not send provisional workouts to the Watch while awaiting a first check-in.
    func pending(in history: [Record], now: Date = .now) -> [PlannedRun] {
        guard !paused, !reached else { return [] }
        let done = Set(history.lazy.filter { $0.eligibleForTraining && $0.engine.elapsed > 0 }.map(\.engine.plan.id))
        let today = now.trainingDay
        let assessment = goal?.needsRun == true
        return sessions.filter { run in
            !run.skipped && run.day.trainingDay >= today && run.day.trainingDay != goal?.event?.trainingDay && !done.contains(run.id) &&
            (run.pinned || ((!assessment || run.plan.sourceWorkoutID == nil) &&
                (goal?.event.map { run.day.trainingDay < $0.trainingDay } ?? true)))
        }
    }
}

struct DistanceCheck: Identifiable, Sendable {
    let date: Date
    let actual: Double
    let target: Double
    var id: Date { date }
}

struct RaceOutlook: Sendable {
    let title: String
    let reason: String
    let completed: Int
    let due: Int
    let checks: [DistanceCheck]
}

extension TrainingState {
    func outlook(history: [Record], now: Date = .now) -> RaceOutlook {
        guard let goal = schedule.goal else {
            return RaceOutlook(title: "No goal yet", reason: "Set a goal to track progress.", completed: 0, due: 0, checks: [])
        }
        let today = now.trainingDay
        let records = history.filter { $0.eligibleForTraining && $0.date <= now }
        let finished = Set(records.filter { $0.engine.completedAsPlanned }.map(\.engine.plan.id))
        let windowStart = max(goal.started.trainingDay, today.addingDays(-27))
        let recent = schedule.sessions.filter { run in
            guard !run.pinned else { return false }
            // A missed run is due even after a move. One session ID earns at most one completion.
            if let missed = run.lastMissedOn, missed >= windowStart, missed <= today { return true }
            return run.day >= windowStart &&
                (run.day < today || finished.contains(run.id) || (run.day.trainingDay == today && run.skipped))
        }
        let count = recent.filter { finished.contains($0.id) }.count
        // Best comfortable distances per week, compared against the next unachieved
        // milestone as of that week. Missing measurements never count as zero distance.
        let measured = measured(in: records).filter { $0.engine.meters.isFinite }
        let groups = Dictionary(grouping: measured) {
            goal.started.trainingDay.addingDays(max(0, goal.started.days(to: $0.date) / 7) * 7)
        }
        var best = 0.0
        let steps = [1000.0, 2500, 5000, 7500, 10000, 15000, 21097.5, 30000, 42195]
        var checks: [DistanceCheck] = []
        for key in groups.keys.sorted() {
            guard let high = groups[key]?.max(by: { $0.engine.meters < $1.engine.meters }) else { continue }
            let target = min(goal.metres, steps.first(where: { $0 > best }) ?? goal.metres)
            best = max(best, high.engine.meters)
            if high.date >= today.addingDays(-28) {
                checks.append(DistanceCheck(date: high.date, actual: high.engine.meters, target: target))
            }
        }
        // Compare only the three weekly checks a runner can see in the outlook.
        checks = Array(checks.suffix(3))
        func result(_ title: String, _ reason: String) -> RaceOutlook {
            RaceOutlook(title: title, reason: reason, completed: count, due: recent.count, checks: checks)
        }
        if schedule.reached || goalEffort(in: records) != nil {
            return result("Goal reached", "Your goal is marked complete or you recorded a matching effort.")
        }
        if schedule.paused { return result("Paused", "Your schedule is paused. Resume when ready.") }
        if let event = goal.event, event.trainingDay <= today {
            return event.trainingDay == today ? result("Race day", "Your training calendar ends today.")
            : result("Race date passed", "Review your result or choose a new goal.")
        }
        if recent.count >= 3 && count * 3 < recent.count * 2 {
            return result("At risk", "Fewer than two in three scheduled runs were completed in the last four weeks.")
        }
        guard checks.count >= 2, !goal.needsRun else {
            return result("Too early to tell", "Check in after comfortable distance-tracked runs in two different weeks.")
        }
        let recentBest = checks.map(\.actual).max() ?? 0
        guard let first = checks.first, let last = checks.last else { return result("Too early to tell", "No distance trend yet.") }
        if last.actual < first.actual && last.actual < goal.metres {
            return result("At risk", "Your latest comfortable distance is below the first check shown here.")
        }
        if checks.count == 3 && checks.filter({ $0.actual >= $0.target }).count < 2 {
            return result("At risk", "You fell short of at least two of the last three distance targets.")
        }
        // Compare the measured trend with the remaining gap. This is an explanation
        // of the current trajectory, never a suggested increase in training load.
        if let event = goal.event, last.actual < goal.metres {
            let observed = (last.actual - first.actual) / Double(max(1, first.date.days(to: last.date)))
            let gap = (goal.metres - last.actual) / Double(max(1, today.days(to: event)))
            if observed < gap {
                return result("At risk", "At the recent rate of change, your comfortable distance falls short by race day.")
            }
        }
        if goal.aim == .time, let target = goal.targetSeconds,
           !measured.contains(where: { $0.engine.meters >= recentBest && $0.engine.elapsed / $0.engine.meters <= Double(target) / goal.metres }) {
            return result("Pace gap", "Your longest comfortable run was slower than your target pace.")
        }
        guard recent.count >= 2, count * 4 >= recent.count * 3, recentBest >= goal.metres || last.actual > first.actual else {
            return result("Building", "Keep checking in. Distance or attendance is still short of a consistent trend.")
        }
        return result("On track so far", "At least three in four sessions completed. Your comfortable distance is progressing.")
    }

    /// Once dated workouts already exist, replace only the next affected run, not a second week.
    func recoveryChange(history: [Record], now: Date) -> TrainingChange? {
        guard let goal = schedule.goal,
              let last = history.first(where: { $0.eligibleForTraining && $0.date >= goal.started && $0.date <= now }),
              schedule.recoveryRecordID != last.id, checkins[last.id] == .hard || !last.engine.completedAsPlanned,
              let next = schedule.pending(in: history, now: now).first(where: { !$0.pinned && $0.minutes > $0.minimumAdviceMinutes }),
              let index = schedule.sessions.firstIndex(where: { $0.id == next.id }) else { return nil }
        var proposed = schedule
        let shorter = next.resized(minutes: next.minimumAdviceMinutes)
        proposed.sessions[index] = shorter
        proposed.recoveryRecordID = last.id
        return TrainingChange(revision: revision, title: "A lighter next run",
                              reason: "Your last run felt very hard or ended early. Keep the date and shorten this one effort.",
                              schedule: proposed, changed: [shorter], previousMinutes: next.minutes,
                              historyIDs: Set(history.map(\.id)), day: now.trainingDay)
    }
}
