import SwiftUI
import Charts
import RunCore

struct SessionLine: View {
    let session: PlannedRun
    var miles: Bool
    var done: Bool = false
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: done ? "checkmark" : session.skipped ? "minus" : session.pinned ? "pin.fill" : "figure.run")
                .font(.headline).frame(width: 42, height: 42)
                .background((done ? RunTheme.lime : RunTheme.recovery).opacity(0.22), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(session.day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())).font(.headline)
                Text(session.plan.name + " · " + RunFormat.summary(session.plan, miles: miles))
                    .font(.subheadline).foregroundStyle(.secondary)
                if done { Text("Completed").font(.caption.bold()) }
                else if session.skipped { Text("Skipped").font(.caption.bold()) }
                else if session.pinned { Text("Trainer session").font(.caption.bold()) }
                else if Calendar.current.isDateInToday(session.day) { Text("Today").font(.caption.bold()) }
            }
            Spacer(minLength: 0)
        }.accessibilityElement(children: .combine)
    }
}

struct GoalStrip: View {
    @ObservedObject var coach: Coach
    @AppStorage("paceMiles") private var miles = false
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let plan = coach.training.schedule
        let week = plan.current
        let best = coach.training.measured(in: coach.history).map(\.engine.meters).max()
        VStack(alignment: .leading, spacing: 14) {
            let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            row {
                Text(plan.goal.map { $0.title(miles) + " goal" } ?? "My plan").font(.headline)
                if !type.isAccessibilitySize { Spacer() }
                Text(plan.reached ? "Goal reached" : plan.paused ? "Paused" : "Week \(plan.week)")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            }
            if !type.isAccessibilitySize {
                HStack(spacing: 2) {
                    ForEach(0..<7, id: \.self) { i in
                        let day = plan.weekStart.addingDays(i)
                        let session = week.first { Calendar.current.isDate($0.day, inSameDayAs: day) && !$0.skipped }
                        let done = session?.record(in: coach.history) != nil
                        let today = Calendar.current.isDateInToday(day)
                        VStack(spacing: 6) {
                            Text(day.formatted(.dateTime.weekday(.narrow))).font(.caption2.bold())
                            ZStack {
                                Circle().fill(today ? RunTheme.lime : Color.secondary.opacity(0.14))
                                if done { Image(systemName: "checkmark").font(.caption.bold()) }
                                else { Text(day.formatted(.dateTime.day())).font(.caption.bold()) }
                            }.foregroundStyle(today ? .black : Color.primary)
                                .frame(width: 30, height: 30)
                                .overlay(Circle().strokeBorder(session != nil ? RunTheme.recovery : .clear, lineWidth: 1.5))
                        }.frame(maxWidth: .infinity)
                    }
                }.accessibilityHidden(true)
            }
            Divider()
            if let best {
                Label("Longest comfortable run · " + RunFormat.distance(best, miles: miles), systemImage: "chart.line.uptrend.xyaxis")
                    .font(.footnote.bold())
            } else {
                Text("\(week.filter { $0.record(in: coach.history) != nil }.count) of \(week.count) this week · View plan")
                    .font(.subheadline)
            }
        }.padding(.vertical, 8).accessibilityElement(children: .combine)
    }
}

struct GoalProgress: View {
    @ObservedObject var coach: Coach
    @AppStorage("paceMiles") private var miles = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let records = coach.training.measured(in: coach.history)
        let best = records.map(\.engine.meters).max()
        let week = coach.training.schedule.current
        VStack(alignment: .leading, spacing: 9) {
            Text("Longest comfortable run").font(.subheadline.bold()).foregroundStyle(.secondary)
            if let first = records.first, let best {
                Text(RunFormat.distance(best, miles: miles)).font(.largeTitle.bold())
                if let last = records.last, records.count > 1 {
                    Text("+" + RunFormat.distance(best - first.engine.meters, miles: miles, showZero: true)
                         + " since your first · \(records.count) runs").font(.footnote.weight(.medium))
                    Text(first.date.formatted(date: .abbreviated, time: .omitted) + " – " +
                        last.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                    Chart(records) { run in
                        LineMark(x: .value("Date", run.date), y: .value(RunFormat.unit(miles), run.engine.meters / (miles ? RunFormat.metersPerMile : 1000)))
                            .symbol(.circle)
                            .foregroundStyle(scheme == .dark ? RunTheme.lime : Color.green)
                            .accessibilityLabel(run.date.formatted(date: .abbreviated, time: .omitted))
                            .accessibilityValue(RunFormat.distance(run.engine.meters, miles: miles))
                    }.frame(height: 118)
                } else { Text("One run sets your baseline.").font(.subheadline) }
            } else {
                Text("Check in after a comfortable run with distance tracking to start your trend.")
                    .font(.subheadline)
            }
            if !week.isEmpty {
                Text("\(week.filter { $0.record(in: coach.history) != nil }.count) of \(week.count) sessions this week")
                    .font(.footnote.weight(.medium))
            }
        }.padding(.vertical, 6)
    }
}

struct MyPlan: View {
    @ObservedObject var coach: Coach
    @State private var edit = false
    @State private var change: TrainingChange?
    @State private var issue: String?
    @AppStorage("paceMiles") private var miles = false
    private var schedule: TrainingSchedule { coach.training.schedule }
    private var suggestion: TrainingChange? { coach.training.suggestion(history: coach.history) }

    var body: some View {
        List {
            if let goal = schedule.goal {
                Section {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(goal.title(miles) + " goal").font(.largeTitle.bold())
                        Text(goal.aim.rawValue + (goal.targetSeconds.map { " · " + RunFormat.duration($0) } ?? ""))
                        if let event = goal.event { Text(event.formatted(date: .long, time: .omitted)).font(.subheadline) }
                        if let milestone = coach.training.milestone(in: coach.history), !schedule.reached {
                            Text("Next milestone · " + RunFormat.distance(milestone, miles: miles))
                                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        }
                        if schedule.reached { Label("Goal reached", systemImage: "flag.checkered") }
                        else if schedule.paused { Label("Plan paused", systemImage: "pause.circle") }
                        else if goal.needsRun {
                            Text("Finish your first run, then check in from History. Missed it? Move it below or mark a recent easy run comfortable.").font(.footnote)
                        }
                    }
                }.listRowBackground(Color.clear)
                if !schedule.reached, let run = coach.training.goalEffort(in: coach.history) {
                    Section {
                        TrainingNote(title: "Target recorded", detail: RunFormat.distance(run.engine.meters, miles: miles) + " · " + RunFormat.clock(run.engine.elapsed) + ". Mark your goal reached or keep training.", color: RunTheme.lime)
                        Button("Confirm goal reached") { update("Goal reached") { $0.reached = true } }
                    }
                }
                Section { GoalProgress(coach: coach) }
            }

            let completed = schedule.current.filter { $0.record(in: coach.history) != nil }.count
            Section {
                ForEach(schedule.current) { run in session(run) }
                if schedule.current.isEmpty { Text("No sessions this week.").foregroundStyle(.secondary) }
            } header: {
                Text("Week \(schedule.week) · \(completed) of \(schedule.current.count) done")
            }
            let other = schedule.sessions.filter { ($0.day >= schedule.weekStart.addingDays(7) ||
                $0.day < schedule.weekStart && ($0.day >= Date().trainingDay ||
                    schedule.goal?.needsRun == true && !$0.pinned && $0.day >= (schedule.goal?.started.trainingDay ?? .distantFuture))) }
            if !other.isEmpty {
                Section("Other scheduled runs") { ForEach(other) { run in session(run) } }
            }
            if let latest = coach.history.first(where: { $0.eligibleForTraining && $0.date >= (schedule.goal?.started ?? .distantFuture) }) {
                NavigationLink {
                    EffortView(coach: coach, record: latest)
                } label: {
                    Label(coach.training.checkins[latest.id]?.rawValue ?? "Check in after your run", systemImage: "heart.text.square")
                }
            }
            if let last = coach.training.log.last, coach.training.undo != nil {
                Section {
                    Text(last)
                    Button("Undo change", systemImage: "arrow.uturn.backward") {
                        var state = coach.training
                        guard let undo = state.undo else { return }
                        state.schedule = undo
                        state.undo = nil
                        _ = state.log.popLast()
                        coach.saveTraining(state)
                    }.accessibilityIdentifier("plan.undo")
                }
            }
            Section {
                Button(schedule.goal == nil ? "Set a goal" : "Edit goal & schedule", systemImage: "flag") { edit = true }
                if !schedule.reached {
                    Button(schedule.paused ? "Resume plan" : "Pause plan", systemImage: schedule.paused ? "play" : "pause") {
                        update(schedule.paused ? "Resumed" : "Paused") { $0.paused.toggle() }
                    }
                    if schedule.goal != nil {
                        Button("Mark goal reached", systemImage: "flag.checkered") {
                            update("Goal reached") { $0.reached = true }
                        }
                    }
                }
                NavigationLink { AdviceView(coach: coach) } label: { Label("Ask ChatGPT", systemImage: "sparkles") }
                NavigationLink { TrainingLibraryView(coach: coach) } label: { Label("Training files", systemImage: "doc") }
            }
        }
        .navigationTitle("My plan").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if let suggestion {
                RunAction(title: "Review next week", icon: "arrow.triangle.2.circlepath", identifier: "plan.review") {
                    change = suggestion
                }
            }
        }
        .sheet(isPresented: $edit) { GoalSetup(coach: coach) }
        .sheet(item: $change) { value in NavigationStack { ChangeReview(coach: coach, change: value) } }
        .trainingError($issue)
    }

    @ViewBuilder private func session(_ run: PlannedRun) -> some View {
        if let record = run.record(in: coach.history) {
            Button { coach.selected = record } label: { SessionLine(session: run, miles: miles, done: true) }
        } else {
            NavigationLink {
                SessionDetail(coach: coach, run: run)
            } label: { SessionLine(session: run, miles: miles) }
                .accessibilityIdentifier("plan.session")
        }
    }

    private func update(_ title: String, mutation: (inout TrainingSchedule) -> Void) {
        var updated = schedule
        mutation(&updated)
        var state = coach.training
        state.accept(updated, label: title)
        coach.saveTraining(state)
    }
}

private struct SessionDetail: View {
    @ObservedObject var coach: Coach
    let run: PlannedRun
    @State private var day: Date
    @Environment(\.dismiss) private var dismiss
    @AppStorage("paceMiles") private var miles = false
    @State private var issue: String?

    init(coach: Coach, run: PlannedRun) {
        self.coach = coach
        self.run = run
        _day = State(initialValue: max(run.day, Date().trainingDay))
    }

    var body: some View {
        Form {
            SessionLine(session: run, miles: miles)
            Text(run.pinned ? "Follow the trainer’s instructions. The original template stays unchanged." : "Keep an easy, conversational effort. Walk whenever you need to.")
            DatePicker("Run day", selection: $day, in: Date().trainingDay..., displayedComponents: .date)
            Button("Move to this day") { update(move: true) }
            Button(run.skipped ? "Restore session" : "Skip session") { update(move: false) }
            NavigationLink("View workout") {
                WorkoutEditor(plan: run.plan, editing: false, coach: coach, onSave: {})
            }
        }.navigationTitle(run.plan.name).trainingError($issue)
    }

    private func update(move: Bool) {
        var state = coach.training
        var plan = state.schedule
        guard let index = plan.sessions.firstIndex(where: { $0.id == run.id }) else { return }
        let date = move ? day.trainingDay : run.day
        if move || run.skipped {
            guard plan.canPlace(date, excluding: run.id), date >= Date().trainingDay else {
                issue = "Choose a free upcoming day."
                return
            }
        }
        plan.sessions[index].day = date
        plan.sessions[index].skipped = move ? false : !run.skipped
        plan.sessions.sort { $0.day < $1.day }
        state.accept(plan, label: move ? "Moved a run" : "Updated this week")
        if coach.saveTraining(state) { dismiss() }
    }
}

struct EffortView: View {
    @ObservedObject var coach: Coach
    let record: Record
    @Environment(\.dismiss) private var dismiss
    @State private var change: TrainingChange?
    @State private var issue: String?
    @AppStorage("paceMiles") private var miles = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                Text("How did it feel?").font(.largeTitle.bold())
                Text(record.engine.plan.name + " · " + RunFormat.clock(record.engine.elapsed) + " · " +
                     RunFormat.distance(record.engine.meters, miles: miles)).foregroundStyle(.secondary)
                ForEach(RunFeeling.allCases, id: \.self) { feeling in
                    TrainingChoice(title: feeling.rawValue, selected: coach.training.checkins[record.id] == feeling) {
                        var state = coach.training
                        state.checkins[record.id] = feeling
                        if !coach.saveTraining(state) { issue = "Could not save this check-in." }
                    }.accessibilityIdentifier("effort." + feeling.rawValue)
                }
                Text("One fast run alone never raises your training load.").font(.footnote).foregroundStyle(.secondary)
            }.padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Run check-in").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if let next = coach.training.suggestion(history: coach.history), coach.training.checkins[record.id] != nil {
                RunAction(title: "Review next week", icon: "arrow.right", identifier: "effort.review") { change = next }
            } else {
                RunAction(title: "Done", icon: "checkmark") { dismiss() }
            }
        }
        .sheet(item: $change) { value in NavigationStack { ChangeReview(coach: coach, change: value) } }
        .trainingError($issue)
    }
}

struct ChangeReview: View {
    @ObservedObject var coach: Coach
    let change: TrainingChange
    var original: [PlannedRun]? = nil
    var applied: (() -> Void)? = nil
    @AppStorage("paceMiles") private var miles = false
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Week \(change.schedule.week) · Proposed").font(.subheadline.bold())
                Text(original == nil || change.changed.count == 1 ? change.title : "Suggested week").font(.largeTitle.bold())
                if let previous = change.previousMinutes, let longest = change.changed.map(\.minutes).max(), original == nil {
                    HStack {
                        Text("\(previous) min")
                        Image(systemName: "arrow.right")
                        Text("\(longest) min").bold()
                    }.font(.title2).trainingCard()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Longest run, \(previous) to \(longest) minutes")
                }
                ForEach(Array(change.changed.enumerated()), id: \.element.id) { i, run in
                    VStack(alignment: .leading) {
                        SessionLine(session: run, miles: miles)
                        if let original, original.indices.contains(i) {
                            Text("Local suggestion \(original[i].minutes) → \(run.minutes) min").font(.footnote)
                        } else if let prior = coach.training.schedule.current.first(where: {
                            !$0.pinned && $0.day.weekdayIndex == run.day.weekdayIndex
                        }) {
                            Text("This week \(prior.minutes) → \(run.minutes) min").font(.footnote)
                        }
                    }.trainingCard()
                }
                TrainingNote(title: "Why this suggestion?", detail: original == nil ? change.reason :
                               "The reply fits the available days and stays within each local time limit. Check the entire week before accepting.", color: RunTheme.lime)
                Button("Keep current plan") { dismiss() }.frame(maxWidth: .infinity, minHeight: 44)
            }.padding(20)
        }.background(Color(.systemGroupedBackground))
            .navigationTitle("Plan review").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                RunAction(title: "Apply change", icon: "checkmark", identifier: "plan.apply") {
                    var state = coach.training
                    guard change.matches(state, history: coach.history) else { issue = "Your plan or history changed. Review a fresh suggestion."; return }
                    state.accept(change.schedule, label: original == nil ? change.title : "Accepted an AI suggestion")
                    if coach.saveTraining(state) { applied?(); dismiss() }
                }
            }
            .trainingError($issue)
    }
}
