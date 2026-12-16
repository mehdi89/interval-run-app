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
                        let done = session?.record(in: coach.history)?.engine.completedAsPlanned == true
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
                Text("\(week.filter { $0.record(in: coach.history)?.engine.completedAsPlanned == true }.count) of \(week.count) this week · View plan")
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
                Text("\(week.filter { $0.record(in: coach.history)?.engine.completedAsPlanned == true }.count) of \(week.count) sessions this week")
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
    @Environment(\.dynamicTypeSize) private var size
    private var schedule: TrainingSchedule { coach.training.schedule }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let goal = schedule.goal {
                    GoalBanner(goal: goal, schedule: schedule, miles: miles)
                }
                if let last = coach.training.log.last, coach.training.undo != nil {
                    undoBanner(last)
                }
                if let goal = schedule.goal {
                    OutlookLink(coach: coach, goal: goal)
                }
                if let run = schedule.next(in: coach.history) {
                    NextSession(coach: coach, run: run)
                } else if !schedule.paused && !schedule.reached {
                    placeholder
                }
                if !schedule.sessions.isEmpty || schedule.goal != nil {
                    PlanWeek(coach: coach)
                }
                NavigationLink {
                    AdviceView(coach: coach)
                } label: {
                    Label("Ask ChatGPT", systemImage: "sparkles")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                }
                .buttonStyle(PressFeedbackButtonStyle())
                .accessibilityIdentifier("plan.advice")

                if let goal = schedule.goal {
                    if goal.needsRun {
                        TrainingNote(title: "Starting run", detail: "Check in after your first run to personalize the rest of your schedule.")
                    }
                    if !schedule.reached, let run = coach.training.goalEffort(in: coach.history) {
                        goalConfirmation(run)
                    }
                    if let latest = coach.history.first(where: { $0.eligibleForTraining && $0.date >= goal.started }) {
                        NavigationLink {
                            EffortView(coach: coach, record: latest)
                        } label: {
                            Label(coach.training.checkins[latest.id]?.rawValue ?? "Check in after your run", systemImage: "heart.text.square")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                }
                extraRuns
                managePlan
            }
            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 18)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("My plan").navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    RoutineView(coach: coach)
                } label: {
                    Label("Reminders and automatic changes", systemImage: coach.training.routine.reminders ? "bell.fill" : "bell")
                }
                .accessibilityIdentifier("plan.routine")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let suggestion = coach.training.suggestion(history: coach.history) {
                RunAction(title: suggestion.reviewLabel,
                          icon: "arrow.triangle.2.circlepath", identifier: "plan.review") {
                    change = suggestion
                }
            }
        }
        .sheet(isPresented: $edit) { GoalSetup(coach: coach) }
        .sheet(item: $change) { value in NavigationStack { ChangeReview(coach: coach, change: value) } }
        .trainingError($issue)
    }

    @ViewBuilder private var placeholder: some View {
        if schedule.goal == nil {
            Button("Set a goal", systemImage: "flag.fill") { edit = true }
                .font(.headline).frame(minHeight: 44)
        } else if let date = schedule.goal?.event, date.trainingDay <= Date().trainingDay {
            TrainingNote(title: Calendar.current.isDateInToday(date) ? "Race day" : "Race date passed",
                         detail: "Review your runs or choose a new goal when you’re ready.")
        } else {
            TrainingNote(title: "No upcoming run", detail: "Check in after your last run or review your schedule below.")
        }
    }

    private func undoBanner(_ last: String) -> some View {
        let row = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return row {
            Text(last).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
            Button("Undo", systemImage: "arrow.uturn.backward") {
                var state = coach.training
                guard state.undoChange(history: coach.history) else {
                    issue = "A run has been recorded since this change. Your calendar is unchanged."
                    return
                }
                if !coach.saveTraining(state) { issue = "Could not restore your previous plan." }
            }
            .font(.subheadline.bold()).frame(minHeight: 44)
            .accessibilityIdentifier("plan.undo")
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(RunTheme.lime.opacity(0.16), in: RoundedRectangle(cornerRadius: 18))
    }

    private func goalConfirmation(_ run: Record) -> some View {
        VStack(alignment: .leading) {
            Text("Target recorded").font(.headline)
            Text(RunFormat.distance(run.engine.meters, miles: miles) + " · " + RunFormat.clock(run.engine.elapsed))
            Button("Confirm goal reached") { update("Goal reached") { $0.reached = true } }
                .frame(minHeight: 44)
        }.trainingCard(RunTheme.lime.opacity(0.15))
    }

    // Without a race date the weekly view also needs access to trainer sessions and skipped days.
    @ViewBuilder private var extraRuns: some View {
        let today = Date().trainingDay
        let event = schedule.goal?.event?.trainingDay
        let runs = schedule.sessions.filter { run in
            if let event, let goal = schedule.goal,
               run.day >= goal.started.trainingDay && run.day < event { return false }
            return run.day >= min(today, schedule.weekStart) ||
                (schedule.goal?.needsRun == true && !run.pinned && run.day >= (schedule.goal?.started.trainingDay ?? .distantFuture))
        }
        if !runs.isEmpty {
            Text("Scheduled runs").font(.headline)
            LazyVStack(spacing: 0) {
                ForEach(runs) { run in
                    if run.id != runs.first?.id { Divider() }
                    if let record = run.record(in: coach.history) {
                        Button { coach.selected = record } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                SessionLine(session: run, miles: miles, done: record.engine.completedAsPlanned)
                                if !record.engine.completedAsPlanned { Text("Ended early").font(.footnote) }
                            }.padding(.vertical, 10)
                        }.buttonStyle(.plain)
                    } else {
                        NavigationLink {
                            SessionDetail(coach: coach, run: run)
                        } label: {
                            HStack {
                                SessionLine(session: run, miles: miles)
                                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                            }.padding(.vertical, 10)
                        }.buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private var managePlan: some View {
        VStack(alignment: .leading, spacing: 2) {
            if schedule.goal != nil || !schedule.sessions.isEmpty {
                Button(schedule.goal == nil ? "Set a goal" : "Edit goal & schedule", systemImage: "flag") { edit = true }
                    .frame(minHeight: 44)
            }
            if !schedule.reached && (schedule.goal != nil || !schedule.sessions.isEmpty) {
                Button(schedule.paused ? "Resume plan" : "Pause plan", systemImage: schedule.paused ? "play" : "pause") {
                    update(schedule.paused ? "Resumed" : "Paused") { $0.paused.toggle() }
                }.frame(minHeight: 44)
                if schedule.goal != nil {
                    Button("Mark goal reached", systemImage: "flag.checkered") {
                        update("Goal reached") { $0.reached = true }
                    }.frame(minHeight: 44)
                }
            }
            NavigationLink { TrainingLibraryView(coach: coach) } label: {
                Label("Training files", systemImage: "doc").frame(minHeight: 44)
            }
        }
        .padding(.horizontal, 6)
    }

    private func update(_ title: String, mutation: (inout TrainingSchedule) -> Void) {
        var updated = schedule
        mutation(&updated)
        var state = coach.training
        state.accept(updated, label: title)
        if !coach.saveTraining(state) { issue = "Could not save this change." }
    }
}

struct SessionDetail: View {
    @ObservedObject var coach: Coach
    let run: PlannedRun
    @State private var day: Date
    @State private var minutes: Int
    @Environment(\.dismiss) private var dismiss
    @AppStorage("paceMiles") private var miles = false
    @State private var issue: String?

    init(coach: Coach, run: PlannedRun) {
        self.coach = coach
        self.run = run
        _day = State(initialValue: max(run.day.trainingDay, Date().trainingDay))
        _minutes = State(initialValue: run.minutes)
    }

    private var schedule: TrainingSchedule { coach.training.schedule }
    private var provisional: Bool {
        schedule.goal?.needsRun == true && !run.pinned && run.plan.sourceWorkoutID != nil
    }
    private var limit: Int {
        let cap = schedule.goal?.limit ?? 240
        return schedule.goal?.needsRun == true && run.plan.sourceWorkoutID == nil ? min(12, cap) : cap
    }

    private var dayOptions: [Date] {
        guard let goal = schedule.goal, !run.pinned else { return [] }
        let anchor = goal.event == nil ? schedule.weekStart : goal.started.trainingDay
        let base = anchor.addingDays(max(0, anchor.days(to: max(Date(), run.day))) / 7 * 7)
        let days = goal.days.union(coach.training.routine.backups)
        return (0..<7).map { base.addingDays($0) }.filter {
            $0 >= Date().trainingDay && days.contains($0.weekdayIndex) && $0 < (goal.event?.trainingDay ?? .distantFuture)
        }
    }

    private var updated: Result<TrainingState, Error> {
        Result {
            var state = coach.training
            try state.editRun(run, day: day, minutes: minutes, history: coach.history)
            return state
        }
    }

    var body: some View {
        Form {
            Section {
                SessionLine(session: run, miles: miles)
                if !provisional, run.record(in: coach.history) == nil, schedule.sessions.contains(run) {
                    NavigationLink("View workout") {
                        WorkoutEditor(plan: run.plan, editing: false, coach: coach, onSave: {})
                    }
                }
            } footer: {
                if run.pinned { Text("Only the date can change. Your trainer’s workout stays intact.") }
            }
            if run.record(in: coach.history) != nil || !schedule.sessions.contains(run) {
                Text("This run has changed. Return to your plan for the latest schedule.")
            } else if provisional {
                Label("This run is a preview. Complete your starting run and check in before adjusting later runs.",
                      systemImage: "lock.fill")
            } else {
                Section {
                    DatePicker("Run day", selection: $day, in: Date().trainingDay..., displayedComponents: .date)
                        .accessibilityIdentifier("session.day")
                    if dayOptions.count > 1 {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 74))], spacing: 6) {
                            ForEach(dayOptions, id: \.self) { option in
                                Button {
                                    day = option
                                } label: {
                                    Text(option.formatted(.dateTime.weekday(.abbreviated).day()))
                                        .font(.subheadline.bold())
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .foregroundStyle(day.trainingDay == option ? Color.black : Color.primary)
                                        .background(day.trainingDay == option ? RunTheme.lime : Color(.tertiarySystemGroupedBackground),
                                                    in: RoundedRectangle(cornerRadius: 14))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(option.formatted(date: .complete, time: .omitted))
                                .accessibilityAddTraits(day.trainingDay == option ? .isSelected : [])
                            }
                        }
                    }
                    if !run.pinned {
                        Stepper("\(minutes) min", value: $minutes, in: 1...max(1, limit))
                            .accessibilityIdentifier("session.minutes")
                        let choices = Set([run.minutes - 10, run.minutes - 5, run.minutes, run.minutes + 5])
                            .filter { (1...max(1, limit)).contains($0) }.sorted()
                        if choices.count > 1 {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 58))], spacing: 6) {
                                ForEach(choices, id: \.self) { value in
                                    Button {
                                        minutes = value
                                    } label: {
                                        Text("\(value)m").font(.subheadline.bold())
                                            .frame(maxWidth: .infinity, minHeight: 44)
                                            .foregroundStyle(minutes == value ? Color.black : Color.primary)
                                            .background(minutes == value ? RunTheme.lime : Color(.tertiarySystemGroupedBackground),
                                                        in: RoundedRectangle(cornerRadius: 14))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(value) minutes")
                                    .accessibilityIdentifier("session.length.\(value)")
                                    .accessibilityAddTraits(minutes == value ? .isSelected : [])
                                }
                            }
                        }
                    }
                } header: { Text("Adjust this run") }
                if day.trainingDay != run.day.trainingDay || minutes != run.minutes || run.skipped {
                    review
                }
                if !run.skipped {
                    Section {
                        Button("Skip session", role: .destructive) { skip() }
                    } footer: { Text("Skip leaves other sessions unchanged.") }
                }
                if !run.pinned, !run.skipped, run.day >= Date().trainingDay, !schedule.paused, !schedule.reached {
                    NavigationLink { AdviceView(coach: coach, run: run) } label: {
                        Label("Ask about this run", systemImage: "sparkles")
                    }
                }
            }
        }
        .navigationTitle("Adjust run").navigationBarTitleDisplayMode(.inline)
        .trainingError($issue)
    }

    @ViewBuilder private var review: some View {
        switch updated {
        case let .success(next):
            let original = Dictionary(schedule.sessions.map { ($0.id, $0) }, uniquingKeysWith: { left, _ in left })
            let revision = coach.training.revision
            let history = Set(coach.history.map(\.id))
            let previewDay = Date().trainingDay
            Section {
                ForEach(next.schedule.sessions.filter { original[$0.id] != $0 }) { changed in
                    SessionLine(session: changed, miles: miles)
                }
                if next.routine.reminders, !schedule.paused, !schedule.reached {
                    SessionReminder(run: run, training: next, history: coach.history)
                }
                Button(run.skipped ? "Restore session" : "Save changes") {
                    guard revision == coach.training.revision, history == Set(coach.history.map(\.id)),
                          previewDay == Date().trainingDay, next.undo == schedule else {
                        issue = "Your schedule changed. Go back and review the latest plan."
                        return
                    }
                    if coach.saveTraining(next) { dismiss() }
                }.accessibilityIdentifier("session.save")
            } header: { Text("After your change") }
            footer: {
                if let goal = schedule.goal {
                    Label("Goal unchanged · " + goal.title(miles), systemImage: "lock.fill")
                }
            }
        case let .failure(error):
            Text(error.localizedDescription).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func skip() {
        var state = coach.training
        var plan = state.schedule
        guard let index = plan.sessions.firstIndex(of: run), run.record(in: coach.history) == nil else {
            issue = "Your schedule changed. Go back and review the latest plan."
            return
        }
        plan.sessions[index].skipped = true
        plan.recoverAssessment(history: coach.history, now: .now)
        state.accept(plan, label: "Skipped " + run.day.formatted(.dateTime.weekday(.wide)) + "’s session")
        if coach.saveTraining(state) { dismiss() }
    }
}

private extension TrainingChange {
    var reviewLabel: String {
        if schedule.paused { return "Review pause" }
        return schedule.goal?.event == nil ? "Review next week" : "Review changes"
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
                RunAction(title: next.reviewLabel, icon: "arrow.right", identifier: "effort.review") { change = next }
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
                Text(change.schedule.goal?.event == nil ? "Week \(change.schedule.week) · Proposed" : "Proposed changes")
                    .font(.subheadline.bold())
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
                LazyVStack(spacing: 12) {
                    ForEach(Array(change.changed.enumerated()), id: \.element.id) { i, run in
                        VStack(alignment: .leading) {
                            SessionLine(session: run, miles: miles)
                            if let original, original.indices.contains(i) {
                                Text("Local suggestion \(original[i].minutes) → \(run.minutes) min").font(.footnote)
                            } else if change.schedule.goal?.event == nil, let prior = coach.training.schedule.current.first(where: {
                                !$0.pinned && $0.day.weekdayIndex == run.day.weekdayIndex
                            }) {
                                Text("This week \(prior.minutes) → \(run.minutes) min").font(.footnote)
                            }
                        }.trainingCard()
                    }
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
