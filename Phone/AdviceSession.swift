import Foundation
import RunCore

enum AdviceTopic: String, CaseIterable, Identifiable, Sendable {
    case analysis, workout, plan, goal
    var id: String { rawValue }
    var title: String {
        switch self {
        case .analysis: "Analyze a run"
        case .workout: "Adjust a workout"
        case .plan: "Rework my plan"
        case .goal: "Revisit my goal"
        }
    }
    var detail: String {
        switch self {
        case .analysis: "Pace, splits and how you finished"
        case .workout: "Shorten one upcoming easy run"
        case .plan: "Adjust the remaining weeks"
        case .goal: "Check your target or explore a change"
        }
    }
    var symbol: String {
        switch self {
        case .analysis: "waveform.path.ecg"
        case .workout: "clock"
        case .plan: "calendar"
        case .goal: "flag"
        }
    }

    var prompt: String {
        switch self {
        case .analysis: "How consistent was my effort? Did I finish strong?"
        case .workout: "Can I shorten this run while keeping my other runs as planned?"
        case .plan: "Which upcoming runs could I shorten while keeping my goal and running days?"
        case .goal: "Am I on track for my goal? What could I change if I’m falling behind?"
        }
    }

    var followUp: String {
        switch self {
        case .analysis: "What else stands out in my splits?"
        case .workout: "Can you suggest a smaller change to this workout?"
        case .plan: "What if I only change my next few runs?"
        case .goal: "What if I keep the same date and change my aim?"
        }
    }
}

/// A short, one-use reference links each response to its exact preview. No record IDs
/// or private workout names leave the app. Only locally validated edits are actionable.
struct AdviceSession: Identifiable, Sendable {
    struct Draft: Sendable {
        var topic: AdviceTopic
        var question: String
        var recordID: UUID?
        var runID: UUID?
        var includePace = false
        var window = AdviceRequest.Window.seven
        var from = Date().addingDays(-6)
        var through = Date()
        var previous: String?

        init(_ topic: AdviceTopic, recordID: UUID? = nil, runID: UUID? = nil) {
            self.topic = topic
            question = topic.prompt
            self.recordID = recordID
            self.runID = runID
        }
    }

    struct Reply: Sendable {
        let answer: String
        let edits: [String]
        let schedule: TrainingSchedule?
        var summary: String { ([answer] + edits).joined(separator: "\n") }
    }

    let id = UUID()
    let draft: Draft
    let facts: [String]
    let sessions: [PlannedRun]
    let miles: Bool
    private let revision: UUID
    private let records: [UUID]
    private let requestedDay: Date
    private let timeZone: TimeZone

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    static func dateKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func completed(_ history: [Record], now: Date = .now) -> [Record] {
        history.filter { $0.eligibleForTraining && $0.engine.finished && $0.engine.elapsed > 0 && $0.date <= now }
            .sorted { $0.date > $1.date }
    }

    static func upcoming(_ state: TrainingState, history: [Record], now: Date = .now) -> [PlannedRun] {
        let schedule = state.schedule
        guard let goal = schedule.goal, !goal.needsRun, !schedule.paused, !schedule.reached,
              history.filter({ $0.eligibleForTraining && $0.date <= now }).max(by: { $0.date < $1.date })
                .flatMap({ state.checkins[$0.id] }) != .pain else { return [] }
        return schedule.pending(in: history, now: now).filter { run in
            !run.pinned && !run.plan.open && (1...240).contains(run.minutes) &&
            run.plan.steps.allSatisfy { $0.stage == .easy || $0.stage == .walk }
        }
    }

    init(_ draft: Draft, state: TrainingState, history: [Record], miles: Bool, now: Date = .now) throws {
        self.draft = draft
        self.miles = miles
        revision = state.revision
        records = history.map(\.id)
        requestedDay = now.trainingDay
        timeZone = .current
        let completed = Self.completed(history, now: now)
        if draft.topic == .analysis {
            guard let run = completed.first(where: { $0.id == draft.recordID }) else {
                throw TrainingIssue("Choose a completed run from History.")
            }
            facts = Self.splitFacts(run.engine, includePace: draft.includePace, miles: miles)
            sessions = []
            return
        }

        let dates = draft.window.dates(from: draft.from, through: draft.through, now: now)
        let selected = completed.filter { dates.contains($0.date) }
        guard let goal = state.schedule.goal else { throw TrainingIssue("Set a goal in My plan first.") }
        var context = AdviceRequest.summary(state: state, records: selected, dates: dates,
                                            includePace: draft.includePace, miles: miles)
        context.append("Time available · \(goal.limit) min per run")
        if let distance = selected.filter({ state.checkins[$0.id] == .comfortable }).map(\.engine.meters).max(),
           distance > 0 {
            context.append("Longest comfortable run · " + RunFormat.distance(distance, miles: miles))
        }
        let previous = state.schedule.sessions.filter {
            dates.contains($0.day) && $0.day.trainingDay < now.trainingDay && !$0.pinned
        }
        if !previous.isEmpty {
            let done = previous.filter { $0.record(in: selected) != nil }.count
            context.append("Planned runs recorded · \(done) of \(previous.count)")
        }
        if draft.topic == .plan || draft.topic == .goal {
            let missed = state.schedule.missedDays.filter(dates.contains)
            if !missed.isEmpty { context.append("Missed dates · " + missed.map(Self.dateKey).joined(separator: ", ")) }
            if dates.contains(now), !selected.isEmpty {
                var scoped = state
                scoped.schedule.sessions.removeAll { !dates.contains($0.day) }
                let outlook = scoped.outlook(history: selected, now: now)
                context.append("Outlook for this period · " + outlook.title)
                for check in outlook.checks where dates.contains(check.date) {
                    context.append("Distance check · \(RunFormat.distance(check.actual, miles: miles)) of \(RunFormat.distance(check.target, miles: miles))")
                }
            }
        }
        let eligible = Self.upcoming(state, history: history, now: now)
        switch draft.topic {
        case .workout:
            guard let run = eligible.first(where: { $0.id == draft.runID }) else {
                throw TrainingIssue("Choose an upcoming easy run. Completed, paused, first and trainer runs stay protected.")
            }
            sessions = [run]
        case .plan:
            guard !eligible.isEmpty else {
                throw TrainingIssue("No editable runs. Check My plan or complete your first check-in.")
            }
            sessions = eligible
        case .goal:
            guard !state.schedule.paused && !state.schedule.reached else {
                throw TrainingIssue("Review your paused or completed goal in My plan first.")
            }
            sessions = []
            context.append("Target distance · \(Int(goal.metres.rounded())) m")
            context.append("Date of review · " + Self.dateKey(now))
            context.append("Upcoming easy runs · \(eligible.count)")
        case .analysis: sessions = []
        }
        if draft.topic == .plan || draft.topic == .workout {
            context.append("Remaining easy runs in this request · \(sessions.count)")
        }
        facts = context
    }

    static func splitFacts(_ engine: Engine, includePace: Bool, miles: Bool) -> [String] {
        func stats(seconds: Double, meters: Double) -> String {
            var text = RunFormat.clock(seconds)
            guard meters > 0 else { return text + " · distance unavailable" }
            text += " · " + RunFormat.distance(meters, miles: miles)
            if includePace {
                text += " · " + RunFormat.pace(seconds * 1000 / meters, miles: miles) + " min/" + RunFormat.unit(miles)
            }
            return text
        }
        var items = ["Total · " + stats(seconds: engine.elapsed, meters: engine.meters)]
        let splits = engine.results
        let abbreviated = splits.count > 60
        for (index, split) in splits.enumerated() {
            if abbreviated, index == 30 { items.append("\(splits.count - 60) middle splits omitted") }
            if abbreviated && index >= 30 && index < splits.count - 30 { continue }
            let label = "\(index + 1). \(split.step.stage.title)" + (split.completed ? "" : " (partial)")
            items.append(label + " · " + stats(seconds: split.seconds, meters: split.meters))
        }
        return items
    }

    var reference: String { "Interval Run · " + id.uuidString.prefix(8) }
    var shareable: Bool {
        let content = draft.question.trimmingCharacters(in: .whitespacesAndNewlines)
        return !content.isEmpty && content.count <= 1000
    }

    static func sessionDescription(_ run: PlannedRun) -> String {
        let style = run.plan.steps.contains { $0.stage == .walk } ? "run / walk" : "easy"
        return "\(dateKey(run.day)) · \(style) · \(run.minutes) min (minimum \(run.minimumAdviceMinutes))"
    }

    var prompt: String {
        let format: String
        switch draft.topic {
        case .analysis:
            format = "Analyze only these splits. Compare equal efforts and report missing data honestly. End at the reference line."
        case .workout, .plan:
            format = """
            Only shorten the listed easy sessions within their minute limits. Preserve walk breaks, effort, days and goal.
            After the reference, write one line per changed run using its exact date, a middle dot and whole minutes, like YYYY-MM-DD · 25 min. Omit unchanged runs.
            """
        case .goal:
            format = """
            Discuss the goal based on available evidence. Do not give a probability or guarantee. Never alter availability or intensify workouts.
            After the reference, include only proposed changes, one per line without bullets. Keep all fields unchanged unless the runner asks for a revision.
            Use the field name, a spaced middle dot ( · ) and the new value. Allowed fields and values:
            Race day — a future date formatted YYYY-MM-DD, within five years.
            Distance — whole metres followed by a space and m.
            Aim — Finish comfortably or Run without stopping. Do not propose a new time target.
            """
        }
        var parts = ["I’m using Interval Run. " + draft.question.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let previous = draft.previous { parts.append("Prior reply for comparison only:\n" + previous) }
        parts += facts + sessions.map(Self.sessionDescription)
        parts.append("""
        Write a short plain-language response of at most 150 words. No links or markdown. Do not invent missing measurements or give medical advice.
        Write this exact reference on its own line after your explanation:
        \(reference)
        \(format)
        """)
        return parts.joined(separator: "\n")
    }

    func matches(_ state: TrainingState, history: [Record], now: Date = .now) -> Bool {
        revision == state.revision && records == history.map(\.id) && requestedDay == now.trainingDay && timeZone == .current
    }

    func review(_ answer: String, state: TrainingState, history: [Record], now: Date = .now) throws -> Reply {
        guard matches(state, history: history, now: now) else {
            throw TrainingIssue("Your plan or history changed. Ask again with the latest details.")
        }
        let invalid = TrainingIssue("This reply doesn’t match the request. Copy the entire answer, including the Interval Run line, or ask again.")
        guard answer.utf8.count <= 65_536,
              answer.unicodeScalars.allSatisfy({ !$0.properties.isBidiControl && ($0 == "\r" || $0 == "\n" || $0 == "\t" ||
                  !CharacterSet.controlCharacters.contains($0)) }) else { throw invalid }
        let lines = answer.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let split = lines.firstIndex(of: reference), split > 0 else { throw invalid }
        let explanation = lines.prefix(split).joined(separator: "\n")
        guard explanation.count <= 2500 else { throw invalid }
        let edits = Array(lines.dropFirst(split + 1))
        guard !edits.isEmpty else { return Reply(answer: explanation, edits: [], schedule: nil) }
        var fields = [String: String]()
        for line in edits {
            let parts = line.components(separatedBy: " · ")
            guard parts.count == 2, fields[parts[0]] == nil else { throw invalid }
            fields[parts[0]] = parts[1]
        }
        var schedule = state.schedule
        switch draft.topic {
        case .analysis: throw invalid
        case .goal:
            guard var goal = schedule.goal, Set(fields.keys).isSubset(of: ["Distance", "Aim", "Race day"]) else { throw invalid }
            if let aim = fields["Aim"] {
                guard let value = RunGoal.Aim(rawValue: aim), value != .time else { throw invalid }
                goal.aim = value
                goal.targetSeconds = nil
            }
            if let value = fields["Distance"] {
                guard value.hasSuffix(" m"), let metres = Int(value.dropLast(2)), (100...500000).contains(metres) else { throw invalid }
                goal.metres = Double(metres)
            }
            if let raw = fields["Race day"] {
                let pieces = raw.split(separator: "-").compactMap { Int($0) }
                guard pieces.count == 3, (1900...2200).contains(pieces[0]), (1...12).contains(pieces[1]),
                      (1...31).contains(pieces[2]),
                      let date = Self.calendar.date(from: DateComponents(year: pieces[0], month: pieces[1], day: pieces[2])),
                      Self.dateKey(date) == raw, date.trainingDay > now.trainingDay,
                      date.trainingDay <= now.trainingDay.addingDays(1826) else { throw invalid }
                goal.event = date
            }
            guard goal.valid else { throw invalid }
            if goal.event?.trainingDay != schedule.goal?.event?.trainingDay {
                goal.started = now
                try schedule.replaceGoal(goal, history: history)
            } else {
                schedule.goal = goal
            }
        case .workout, .plan:
            for (key, value) in fields {
                guard value.hasSuffix(" min"), let minutes = Int(value.dropLast(4)),
                      let run = sessions.first(where: { Self.dateKey($0.day) == key }),
                      let index = schedule.sessions.firstIndex(where: { $0.id == run.id }),
                      schedule.sessions[index] == run, run.record(in: history) == nil else { throw invalid }
                schedule.sessions[index] = try AdviceRequest.resize(run, to: minutes)
            }
        }
        return Reply(answer: explanation, edits: edits, schedule: schedule == state.schedule ? nil : schedule)
    }
}
