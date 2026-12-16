import Foundation
import CryptoKit
import RunCore

struct AdviceRequest: Sendable {
    enum Question: String, CaseIterable, Sendable {
        case adjust = "Adjust a run", week = "Plan a week", goal = "Set a goal"
    }
    enum Window: String, CaseIterable, Sendable {
        case seven = "7 days", fifteen = "15 days", month = "1 month", custom = "Custom"
        func dates(from: Date, through: Date, now: Date) -> Range<Date> {
            let end = (self == .custom ? min(through, now) : now).trainingDay.addingDays(1)
            let start: Date
            switch self {
            case .seven: start = end.addingDays(-7)
            case .fifteen: start = end.addingDays(-15)
            case .month: start = Calendar.current.date(byAdding: .month, value: -1, to: end) ?? end.addingDays(-30)
            case .custom: start = from.trainingDay
            }
            return min(start, end)..<end
        }
    }
    let question: Question
    let example: TrainingFile
    let facts: [String]
    let instruction: String
    let proposal: TrainingChange?
    let count: Int

    init(state: TrainingState, history: [Record], question: Question, dates: Range<Date>,
         includePace: Bool, miles: Bool, now: Date = .now) throws {
        self.question = question
        let records = history.filter {
            $0.eligibleForTraining && $0.engine.finished && $0.engine.elapsed > 0 && dates.contains($0.date) && $0.date <= now
        }
        guard !records.isEmpty else { throw TrainingIssue("No recorded runs in this period. Choose a wider range.") }
        count = records.count
        let measured = records.filter { $0.engine.meters > 0 }
        var info = Self.summary(state: state, records: records, dates: dates, includePace: includePace, miles: miles)
        let signature = [state.revision.uuidString, question.rawValue, String(dates.lowerBound.timeIntervalSince1970),
                         String(dates.upperBound.timeIntervalSince1970), String(includePace), String(miles),
                         records.map { $0.id.uuidString }.sorted().joined()].joined(separator: "|")
        let token = SHA256.hash(data: Data(signature.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        var file: TrainingFile
        if question == .goal {
            let longest = measured.filter { state.checkins[$0.id] == .comfortable }.map(\.engine.meters).max()
            guard let longest else { throw TrainingIssue("Mark a measured run as comfortable in History to set a starting point.") }
            info.append("Longest comfortable run · \(RunFormat.distance(longest, miles: miles))")
            file = TrainingFile(kind: .goal, title: "Distance milestone")
            file.targetMetres = min(500000, max(100, longest.rounded()))
            file.aim = "finish"
            instruction = "Suggest a realistic distance milestone in metres. Only change targetMetres. No time prediction."
            proposal = nil
        } else {
            let selection = question == .adjust ? state.singleAdjustment(history: history, now: now)
                                                : state.suggestion(history: history, now: now)
            guard let next = selection, !next.changed.isEmpty else {
                if question == .adjust { throw TrainingIssue("No upcoming easy run to adjust. Check My plan or choose Plan a week.") }
                throw TrainingIssue("Set an active goal and finish the starting run before asking for a week.")
            }
            let runs = next.changed
            guard runs.allSatisfy({ $0.minutes > 0 }) else { throw TrainingIssue("Choose an easy session first.") }
            var slots = [TrainingFile.Slot]()
            var workouts = [TrainingFile.Workout]()
            for (i, run) in runs.enumerated() {
                let ref = "run\(i+1)"
                let cap = run.minutes
                slots.append(.init(week: 1, day: run.day.weekdayIndex, workout: ref))
                workouts.append(.init(Plan(name: "Easy effort", steps: [Step(stage: .easy, trigger: .time(cap * 60))]), id: ref))
                info.append("Day \(run.day.weekdayIndex) · \(run.minimumAdviceMinutes)–\(cap) easy minutes" +
                            (run.plan.steps.contains { $0.stage == .walk } ? " with walk breaks" : ""))
            }
            file = TrainingFile(kind: question == .adjust ? .revision : .plan, title: "Upcoming training", workouts: workouts, schedule: slots)
            instruction = "Suggest \(question == .adjust ? "one easy run" : "a week of easy runs"). Day 1 is Monday. Only change seconds in whole minutes within the listed limits. Keep any walk breaks. No extra days or intensity."
            proposal = next
        }
        file.base = token
        try file.validate()
        facts = info
        example = file
    }

    static func summary(state: TrainingState, records: [Record], dates: Range<Date>,
                        includePace: Bool, miles: Bool) -> [String] {
        let distance = records.reduce(0.0) { $0 + $1.engine.meters }
        let days = Calendar.current.dateComponents([.day], from: dates.lowerBound, to: dates.upperBound).day ?? 0
        var info = ["\(days) \(days == 1 ? "day" : "days") · \(records.count) \(records.count == 1 ? "run" : "runs")" +
                    (distance > 0 ? " · \(RunFormat.distance(distance, miles: miles)) measured" : "")]
        if let goal = state.schedule.goal {
            info.append("Goal · \(goal.title(miles)) · \(goal.aim.rawValue)")
            if let time = goal.targetSeconds { info.append("Target · " + RunFormat.clock(Double(time))) }
            if let event = goal.event { info.append("Race day · " + AdviceSession.dateKey(event)) }
        }
        if includePace && distance > 0 {
            let elapsed = records.filter { $0.engine.meters > 0 }.reduce(0.0) { $0 + $1.engine.elapsed }
            info.append("Overall pace · \(RunFormat.pace(elapsed * 1000 / distance, miles: miles)) min/\(RunFormat.unit(miles))")
        }
        if let last = records.max(by: { $0.date < $1.date }), let effort = state.checkins[last.id], effort != .pain {
            info.append("Last effort · " + effort.rawValue)
        }
        return info
    }

    static func resize(_ original: PlannedRun, to minutes: Int) throws -> PlannedRun {
        guard (1...240).contains(original.minutes),
              (original.minimumAdviceMinutes...original.minutes).contains(minutes),
              !original.skipped, !original.pinned, !original.plan.open,
              original.plan.steps.allSatisfy({ $0.stage == .easy || $0.stage == .walk }) else {
            throw TrainingIssue("That change exceeds the limits for this run. Nothing was saved.")
        }
        return original.resized(minutes: minutes)
    }

    var prompt: String {
        get throws {
            let json = String(decoding: try example.data(), as: UTF8.self)
            return ([instruction] + facts + ["Return only one JSON object matching this example. Keep base unchanged. No markdown or links.", json]).joined(separator: "\n")
        }
    }

    enum Response {
        case milestone(Double)
        case week(TrainingChange)
    }

    func review(_ data: Data) throws -> Response {
        let file = try TrainingFile.parse(data)
        guard file.base == example.base else { throw TrainingIssue("This reply belongs to a different request. Copy a fresh prompt.") }
        var expected = example
        let invalid = TrainingIssue("Only the requested values may change. Keep the same days, units and effort limits.")
        if question == .goal {
            expected.targetMetres = file.targetMetres
            guard expected == file, let metres = file.targetMetres else { throw invalid }
            return .milestone(metres)
        }
        guard var proposal, let items = file.workouts, items.count == example.workouts?.count else { throw invalid }
        guard items.count == proposal.changed.count else { throw invalid }
        for (i, item) in items.enumerated() {
            let plan = try item.makePlan()
            let original = proposal.changed[i]
            guard let step = plan.steps.first, case let .time(seconds) = step.trigger, seconds % 60 == 0,
                  (original.minimumAdviceMinutes...original.minutes).contains(seconds / 60) else { throw invalid }
            expected.workouts?[i] = TrainingFile.Workout(
                Plan(name: "Easy effort", steps: [Step(stage: .easy, trigger: .time(seconds))]), id: "run\(i+1)")
            let run = try Self.resize(original, to: seconds / 60)
            guard let index = proposal.schedule.sessions.firstIndex(where: { $0.id == original.id }) else { throw invalid }
            proposal.schedule.sessions[index] = run
            proposal.changed[i] = run
        }
        guard expected == file else { throw invalid }
        return .week(proposal)
    }
}

extension TrainingState {
    mutating func importTemplate(_ file: TrainingFile, into plans: inout [Plan], start: Date?) throws {
        try file.validate()
        guard file.base == nil, file.kind == .plan || file.kind == .workout else {
            throw TrainingIssue("Review AI replies in Ask ChatGPT using the original request.")
        }
        var templates = [String: Plan]()
        var additions = [Plan]()
        for workout in file.workouts ?? [] {
            let plan = try workout.makePlan()
            if let existing = (plans + additions).first(where: {
                TrainingFile.Workout($0, id: workout.id) == TrainingFile.Workout(plan, id: workout.id)
            }) {
                templates[workout.id] = existing
            } else {
                templates[workout.id] = plan
                additions.append(plan)
            }
        }
        if let start {
            var updated = schedule
            let entries = file.schedule ?? file.workouts?.prefix(1).map {
                TrainingFile.Slot(week: 1, day: start.weekdayIndex, workout: $0.id)
            } ?? []
            for slot in entries {
                let day = start.trainingDay.addingDays((slot.week - 1) * 7 + slot.day - start.weekdayIndex)
                guard day >= Date().trainingDay, updated.canPlace(day), var plan = templates[slot.workout] else {
                    throw TrainingIssue("A date has passed or overlaps a run. Choose another week or save a copy only.")
                }
                guard updated.goal?.days.contains(day.weekdayIndex) ?? true else {
                    throw TrainingIssue("This falls on a protected rest day. Edit available days or save the template only.")
                }
                plan.sourceWorkoutID = plan.id
                plan.id = UUID()
                updated.sessions.append(PlannedRun(day: day, plan: plan, pinned: true))
            }
            updated.sessions.sort { $0.day < $1.day }
            accept(updated, label: "Scheduled " + file.title)
        }
        if file.kind == .plan && !library.contains(file) { library.append(file) }
        plans.insert(contentsOf: additions, at: 0)
        revision = UUID()
    }
}
