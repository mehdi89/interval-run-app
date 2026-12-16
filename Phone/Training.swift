import Foundation
import RunCore

extension Record {
    var eligibleForTraining: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains(where: { ["--training-example", "--race-example"].contains($0) }) { return isSimulated }
        #endif
        return !isSimulated
    }
}

struct TrainingIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension Date {
    var trainingDay: Date { Calendar.current.startOfDay(for: self) }
    var weekdayIndex: Int { (Calendar.current.component(.weekday, from: self) + 5) % 7 + 1 }
    func addingDays(_ days: Int) -> Date { Calendar.current.date(byAdding: .day, value: days, to: self) ?? self }
}

struct RunGoal: Codable, Equatable, Sendable {
    enum Level: String, CaseIterable, Codable, Sendable { case new = "New", returning = "Returning", regular = "Regular" }
    enum Aim: String, CaseIterable, Codable, Sendable {
        case finish = "Finish comfortably", steady = "Run without stopping", time = "Hit a time"
    }
    var metres = 10000.0
    var aim = Aim.finish
    var targetSeconds: Int?
    var event: Date?
    var level = Level.returning
    var usualRuns: Int?
    var weeklyFrequency: Int {
        get { usualRuns ?? 3 }
        set { usualRuns = newValue }
    }
    var days: Set<Int> = [2, 4, 7]
    var limit = 40
    var baselineMinutes = 15
    var baselineID: UUID?
    var needsRun = false
    var walkBreaks: Bool?
    var started = Date()

    var valid: Bool {
        (100...500000).contains(metres) && !days.isEmpty && days.isSubset(of: Set(1...7)) &&
        (0...7).contains(weeklyFrequency) && (10...240).contains(limit) && (1...240).contains(baselineMinutes) &&
        (1...86400).contains(targetSeconds ?? 1) && started.safeTrainingDate && (event?.safeTrainingDate ?? true)
    }

    func title(_ miles: Bool) -> String {
        let distance = metres / (miles ? RunFormat.metersPerMile : 1000)
        return distance.formatted(.number.precision(.fractionLength(0...2))) + " " + RunFormat.unit(miles)
    }

    var initialMinutes: Int {
        let cap = level == .new ? 15 : level == .returning ? 25 : 45
        return min(limit, cap, max(1, baselineMinutes))
    }

    func reservedForRace(_ date: Date) -> Bool {
        guard let event else { return false }
        return (0...1).contains(date.days(to: event))
    }

    func week(start: Date, longest: Int, after previous: Date? = nil) -> [PlannedRun] {
        var runs: [PlannedRun] = []
        for offset in 0..<7 {
            let day = start.trainingDay.addingDays(offset)
            guard days.contains(day.weekdayIndex), event.map({ day < $0.trainingDay.addingDays(-1) }) ?? true else { continue }
            if let last = runs.last?.day ?? previous, day < last.trainingDay.addingDays(2) { continue }
            let minutes = needsRun ? min(12, limit) : min(limit, longest)
            let walking = (walkBreaks ?? (level == .new)) || needsRun
            runs.append(PlannedRun.easy(on: day, minutes: minutes, walking: walking, baseline: needsRun))
            if needsRun || runs.count == min(3, max(1, weeklyFrequency)) { break }
        }
        // The longest effort is the only variable. Leave the shorter days stable.
        for i in runs.indices.dropLast() {
            let short = event == nil || initialMinutes < 15 ? initialMinutes : (initialMinutes * 3 / 4) / 5 * 5
            runs[i] = .easy(on: runs[i].day, minutes: min(short, longest), walking: walkBreaks ?? (level == .new))
        }
        return runs
    }
}

extension Date {
    var safeTrainingDate: Bool { (-2208988800...7258118400).contains(timeIntervalSince1970) }
}

struct PlannedRun: Codable, Equatable, Sendable, Identifiable {
    var day: Date
    var plan: Plan
    var pinned = false
    var skipped = false
    // Remains attached to the same session across moves, edits and backup restores.
    var lastMissedOn: Date?
    var id: UUID { plan.id }

    static func easy(on day: Date, minutes: Int, walking: Bool, baseline: Bool = false) -> Self {
        var steps: [Step] = []
        if walking {
            for i in 0..<minutes {
                steps.append(Step(stage: i.isMultiple(of: 2) ? .easy : .walk, trigger: .time(60)))
            }
        } else {
            steps = [Step(stage: .easy, trigger: .time(minutes * 60))]
        }
        let name = baseline ? "First run / walk" : walking ? "Easy run / walk" : "Easy run"
        var plan = Plan(name: name, steps: steps)
        // Comparable automatic sessions still require identical stages, triggers and targets.
        if !baseline { plan.sourceWorkoutID = UUID(uuidString: "D0962AA8-70D2-4FB8-9866-ABD06CA35CDC") }
        return Self(day: day, plan: plan)
    }

    var minutes: Int {
        plan.steps.reduce(0) { result, step in
            if case let .time(t) = step.trigger { return result + t / 60 }
            return result
        }
    }

    func record(in history: [Record]) -> Record? {
        history.first { $0.eligibleForTraining && $0.engine.plan.id == id && $0.engine.elapsed > 0 }
    }
}

enum RunFeeling: String, CaseIterable, Codable, Sendable {
    case comfortable = "Comfortable", expected = "About right", hard = "Very hard", pain = "Pain or illness"
}

struct TrainingSchedule: Codable, Equatable, Sendable {
    var goal: RunGoal?
    var sessions: [PlannedRun] = []
    var paused = false
    var reached = false
    var week = 1
    var weekStart = Date().trainingDay
    // Optional for libraries written before the full-calendar release.
    var projectedThrough: Date?
    var recoveryRecordID: UUID?
    var missedDates: [Date]?
    var missedDays: [Date] { missedDates ?? [] }

    var current: [PlannedRun] {
        sessions.filter { $0.day >= weekStart && $0.day < weekStart.addingDays(7) }
    }

    func next(in history: [Record], now: Date = Date()) -> PlannedRun? {
        guard !paused, !reached else { return nil }
        return pending(in: history, now: now).first
    }

    func canPlace(_ day: Date, excluding id: UUID? = nil) -> Bool {
        guard goal?.reservedForRace(day) != true else { return false }
        return !sessions.contains {
            $0.id != id && !$0.skipped && $0.day.trainingDay == day.trainingDay
        }
    }

    mutating func replaceGoal(_ newGoal: RunGoal, history: [Record]) throws {
        guard newGoal.valid else { throw TrainingIssue("Review the goal and available days.") }
        let day = newGoal.started.trainingDay
        if let event = newGoal.event?.trainingDay, event <= day || event > day.addingDays(1826) {
            throw TrainingIssue("Choose a future race within five years.")
        }
        let retained = sessions.filter { $0.pinned || $0.day < day || $0.record(in: history) != nil }
        let previous = history.filter { $0.eligibleForTraining && $0.date <= newGoal.started }.map(\.date).max()
        if let event = newGoal.event?.trainingDay {
            guard !retained.contains(where: { $0.pinned && !$0.skipped && newGoal.reservedForRace($0.day) }) else {
                throw TrainingIssue("Move the trainer session on race day or the day before it first.")
            }
            var calendar = TrainingSchedule(goal: newGoal, sessions: retained, weekStart: day)
            calendar.fillCalendar(from: day, previous: previous)
            guard calendar.sessions.count > retained.count || day.days(to: event) == 1 else {
                throw TrainingIssue("Choose more available days or a later date to leave space between runs.")
            }
            self = calendar
            return
        }
        let generated = newGoal.week(start: day, longest: newGoal.initialMinutes, after: previous)
        let available = generated.filter { run in !retained.contains { !$0.skipped && abs($0.day.timeIntervalSince(run.day)) < 36 * 3600 } }
        guard !available.isEmpty else { throw TrainingIssue("Choose more available days or a later date to leave space between runs.") }
        self = TrainingSchedule(goal: newGoal, sessions: (retained + available).sorted { $0.day < $1.day }, weekStart: day)
    }
}

struct TrainingChange: Identifiable, Sendable {
    let id = UUID()
    let revision: UUID
    let title: String
    let reason: String
    var schedule: TrainingSchedule
    var changed: [PlannedRun]
    var previousMinutes: Int?
    let historyIDs: Set<UUID>
    let day: Date

    func matches(_ state: TrainingState, history: [Record], now: Date = .now) -> Bool {
        state.revision == revision && day == now.trainingDay && historyIDs == Set(history.map(\.id))
    }
}

struct TrainingState: Codable, Equatable, Sendable {
    var revision = UUID()
    var schedule = TrainingSchedule()
    var undo: TrainingSchedule?
    var checkins: [UUID: RunFeeling] = [:]
    var library: [TrainingFile] = []
    var log: [String] = []
    var savedRoutine: TrainingRoutine?
    var automaticHoldUntil: Date?
    var routine: TrainingRoutine {
        get { savedRoutine ?? TrainingRoutine() }
        set { savedRoutine = newValue }
    }

    mutating func accept(_ new: TrainingSchedule, label: String) {
        undo = schedule
        schedule = new
        log.append(label)
        log = Array(log.suffix(52))
        revision = UUID()
    }

    func recentBaseline(in history: [Record], now: Date = .now) -> Record? {
        history.first {
            $0.eligibleForTraining && $0.date <= now && $0.date > now.addingDays(-28) &&
            $0.engine.completedAsPlanned && $0.engine.elapsed >= 60 && $0.engine.meters > 0 &&
            checkins[$0.id] == .comfortable && !$0.engine.plan.open &&
            $0.engine.plan.steps.allSatisfy { $0.stage == .easy || $0.stage == .walk }
        }
    }

    func measured(in history: [Record]) -> [Record] {
        guard let goal = schedule.goal else { return [] }
        return history.filter {
            $0.eligibleForTraining && $0.engine.completedAsPlanned && $0.engine.meters > 0 &&
            ($0.date >= goal.started || $0.id == goal.baselineID) &&
            checkins[$0.id] == .comfortable
        }.sorted { $0.date < $1.date }
    }

    func milestone(in history: [Record]) -> Double? {
        guard let goal = schedule.goal else { return nil }
        let best = measured(in: history).map(\.engine.meters).max() ?? 0
        return [1000.0, 2500, 5000, 7500, 10000, 15000, 21097.5, 30000, 42195]
            .first { $0 > best && $0 < goal.metres } ?? goal.metres
    }

    func goalEffort(in history: [Record]) -> Record? {
        guard let goal = schedule.goal else { return nil }
        return history.first { record in
            guard record.eligibleForTraining, record.date >= goal.started,
                  record.engine.completedAsPlanned, record.engine.meters >= goal.metres else { return false }
            switch goal.aim {
            case .finish: return true
            case .steady:
                return record.trace.pauses.isEmpty && !record.engine.results.contains { $0.step.stage == .walk }
            case .time: return goal.targetSeconds.map { record.engine.elapsed <= Double($0) } ?? true
            }
        }
    }

    func singleAdjustment(history: [Record], now: Date) -> TrainingChange? {
        guard let goal = schedule.goal, !goal.needsRun, !schedule.paused, !schedule.reached,
              history.filter({ $0.eligibleForTraining && $0.date <= now }).max(by: { $0.date < $1.date })
                .flatMap({ checkins[$0.id] }) != .pain,
              let run = schedule.sessions.first(where: {
                  !$0.pinned && !$0.skipped && $0.day >= now.trainingDay && $0.record(in: history) == nil &&
                  !$0.plan.open && $0.plan.steps.allSatisfy { $0.stage == .easy || $0.stage == .walk }
              }) else { return nil }
        return TrainingChange(revision: revision, title: "Adjust one run", reason: "Only this upcoming easy run can change.",
                              schedule: schedule, changed: [run], previousMinutes: run.minutes,
                              historyIDs: Set(history.map(\.id)), day: now.trainingDay)
    }

    func suggestion(history: [Record], now: Date = Date()) -> TrainingChange? {
        var proposed = schedule
        guard var goal = proposed.goal, !proposed.reached, !proposed.paused else { return nil }
        let latest = history.filter { $0.eligibleForTraining && $0.date >= goal.started && $0.date <= now }
            .sorted { $0.date > $1.date }
        let effort = latest.first.flatMap { checkins[$0.id] }
        if effort == .pain {
            proposed.paused = true
            return TrainingChange(revision: revision, title: "Pause progression",
                                  reason: "You reported pain or illness. Take a break and seek appropriate help before resuming.",
                                  schedule: proposed, changed: [], historyIDs: Set(history.map(\.id)), day: now.trainingDay)
        }
        if goal.event != nil, proposed.projectedThrough != nil, !goal.needsRun {
            return recoveryChange(history: history, now: now)
        }
        guard proposed.weekStart <= now.trainingDay else { return nil }
        let current = proposed.current.filter { !$0.pinned }
        let opening = proposed.sessions.firstIndex { !$0.pinned && $0.day >= goal.started.trainingDay &&
            $0.record(in: history).map { $0.date >= goal.started } != false }
        var first = opening.flatMap { proposed.sessions[$0].record(in: history) }
        if goal.needsRun {
            // After a missed start, the completed assessment may be a later slot.
            if first == nil, let opening, proposed.sessions[opening].skipped {
                first = proposed.sessions.first(where: {
                    !$0.pinned && !$0.skipped && $0.day >= goal.started.trainingDay && $0.plan.sourceWorkoutID == nil
                })?.record(in: latest)
            }
            if first == nil, let opening, proposed.sessions[opening].skipped || proposed.sessions[opening].day < now.trainingDay,
               let alternate = recentBaseline(in: latest, now: now), alternate.id == latest.first?.id {
                first = alternate
                proposed.sessions[opening].skipped = true
            }
            guard let first, checkins[first.id] != nil else { return nil }
        }
        let previous = current.map(\.minutes).max() ?? goal.initialMinutes
        var minutes = previous
        var title = "Hold steady"
        var reason = "Keep a comfortable effort. One fast run alone never increases your training."
        var start = max(now.trainingDay, schedule.weekStart.addingDays(7))
        let lastDay = latest.first?.date
        if goal.needsRun, let first {
            goal.needsRun = false
            goal.baselineID = checkins[first.id] == .comfortable ? first.id : nil
            goal.baselineMinutes = min(goal.limit, max(1, Int(first.engine.elapsed / 60)))
            minutes = goal.initialMinutes
            if !first.engine.completedAsPlanned || checkins[first.id] == .hard { minutes = max(1, minutes * 3 / 4) }
            goal.baselineMinutes = minutes
            start = max(now.trainingDay, first.date.trainingDay.addingDays(2))
            title = "Your starting week"
            reason = "Based on \(RunFormat.clock(first.engine.elapsed)) of running and walking, your check-in and available time."
        } else {
            let finished = current.compactMap { $0.record(in: history) }
            let allDone = !current.isEmpty && finished.count == current.count &&
                finished.allSatisfy { $0.engine.completedAsPlanned }
            let recent = Array(latest.prefix(3))
            let recentEasy = recent.count == 3 && recent.allSatisfy {
                $0.engine.completedAsPlanned && $0.engine.meters > 0 && checkins[$0.id] == .comfortable &&
                $0.date >= now.addingDays(-28) && !$0.engine.plan.open && $0.engine.plan.steps.allSatisfy {
                    $0.stage == .easy || $0.stage == .walk
                }
            }
            if effort == .hard || latest.first?.engine.completedAsPlanned == false {
                minutes = max(1, previous * 3 / 4)
                title = "Make room to recover"
                reason = "Your last effort was difficult or interrupted. Shorten the easy run and leave rest days open."
            } else if goalEffort(in: history) != nil {
                reason = "You covered your target distance. Confirm your goal in My plan or keep the current level."
            } else if let event = goal.event, event.trainingDay < start.addingDays(7) {
                reason = "Your event is close. Keep easy efforts familiar and leave the event day free."
            } else if allDone && recentEasy && previous < goal.limit &&
                        recent.filter({ $0.engine.elapsed >= Double(previous * 60) * 0.9 }).count >= 2 {
                #if DEBUG
                // Duration increases remain a development preview pending qualified coaching review.
                let best = recent.map(\.engine.meters).max() ?? 0
                let target = milestone(in: history) ?? goal.metres
                let increment = min(5, max(1, previous / 10))
                if best < target {
                    minutes = min(goal.limit, previous + increment)
                    title = "A little longer"
                    reason = "Three recent easy sessions felt comfortable, including two near this duration. Only the longest run increases."
                }
                #else
                reason = "Your last three easy efforts felt comfortable. Repeat this duration to keep building consistency."
                #endif
            } else if !allDone {
                reason = "Keep this level until you complete a comparable week. Missed sessions won’t be stacked."
            }
        }
        if schedule.goal?.needsRun == true, goal.event != nil {
            proposed.sessions.removeAll { !$0.pinned && $0.day >= now.trainingDay && $0.record(in: history) == nil }
            let prior = Set(proposed.sessions.map(\.id))
            proposed.goal = goal
            proposed.fillCalendar(from: start, previous: lastDay)
            proposed.recoveryRecordID = first?.id
            let added = proposed.sessions.filter { !prior.contains($0.id) }
            return TrainingChange(revision: revision, title: "Update the remaining plan", reason: reason,
                                  schedule: proposed, changed: added, previousMinutes: previous,
                                  historyIDs: Set(history.map(\.id)), day: now.trainingDay)
        }
        let existing = proposed.sessions.filter { !$0.skipped && $0.day >= start }
        var runs = goal.week(start: start, longest: minutes, after: lastDay).filter { run in
            !existing.contains { abs($0.day.timeIntervalSince(run.day)) < 36 * 3600 } &&
            !proposed.sessions.contains { $0.day < start && !$0.skipped && run.day < $0.day.addingDays(2) }
        }
        guard !runs.isEmpty else { return nil }
        if schedule.goal?.needsRun == false {
            let longestDay = current.last { $0.minutes == previous }?.day.weekdayIndex
            for i in runs.indices {
                let day = runs[i].day
                let prior = current.first { $0.day.weekdayIndex == day.weekdayIndex }
                let duration = day.weekdayIndex == longestDay ? minutes : min(prior?.minutes ?? runs[i].minutes, minutes)
                runs[i] = .easy(on: day, minutes: duration, walking: goal.walkBreaks ?? (goal.level == .new ||
                    prior?.plan.steps.contains { $0.stage == .walk } == true))
            }
            if title == "A little longer", !runs.contains(where: { $0.minutes > previous }) {
                title = "Hold steady"
                reason = "The longest run doesn’t fit around this week’s schedule. Keep the other days familiar."
            }
        }
        proposed.goal = goal
        proposed.weekStart = start
        proposed.week += 1
        proposed.sessions = (proposed.sessions + runs).sorted { $0.day < $1.day }
        return TrainingChange(revision: revision, title: title, reason: reason,
                              schedule: proposed, changed: runs, previousMinutes: previous,
                              historyIDs: Set(history.map(\.id)), day: now.trainingDay)
    }
}
