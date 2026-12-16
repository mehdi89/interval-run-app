import SwiftUI
import RunCore

extension View {
    func trainingCard(_ color: Color = Color(.secondarySystemGroupedBackground)) -> some View {
        padding(17).frame(maxWidth: .infinity, alignment: .leading)
            .background(color, in: RoundedRectangle(cornerRadius: 22))
    }
    func trainingError(_ issue: Binding<String?>) -> some View {
        alert("Interval Run", isPresented: Binding(get: { issue.wrappedValue != nil }, set: { if !$0 { issue.wrappedValue = nil } })) {
            Button("OK") { issue.wrappedValue = nil }
        } message: { Text(issue.wrappedValue ?? "") }
    }
}

struct TrainingNote: View {
    var title: String
    var detail: String
    var color: Color = RunTheme.recovery
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .trainingCard(color.opacity(0.13))
    }
}

struct TrainingChoice: View {
    let title: String
    var detail: String? = nil
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
            }
            .trainingCard(selected ? RunTheme.lime.opacity(0.17) : Color(.secondarySystemGroupedBackground))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(selected ? Color.primary : .clear))
        }
        .buttonStyle(PressFeedbackButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct GoalSetup: View {
    private enum Page: Int { case target, availability, preview }
    private enum Source { case assessment, recent, estimate }

    @ObservedObject var coach: Coach
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage("paceMiles") private var miles = false
    @AppStorage("goalIntroSeen") private var seen = false

    @State private var page = Page.target
    @State private var goal: RunGoal
    @State private var custom = ""
    @State private var showCustom = false
    @State private var unitOverride: Bool?
    @State private var minutes: Int
    @State private var source: Source
    @State private var estimate: Int
    @State private var choosingSource = false
    @State private var preview = TrainingSchedule()
    @State private var originalMinutes: [UUID: Int] = [:]
    @State private var revision: UUID?
    @State private var reviewedHistory = Set<UUID>()
    @State private var editingRun: PlannedRun?
    @State private var issue: String?

    init(coach: Coach, target: Double? = nil) {
        self.coach = coach
        let previous = coach.training.schedule.goal
        let recent = coach.training.recentBaseline(in: coach.history)
        var value = previous ?? RunGoal()
        if let target {
            value.metres = target
            value.aim = .finish
            value.targetSeconds = nil
        }
        let basis: Source
        if let previous {
            basis = previous.needsRun ? .assessment :
                (recent != nil && recent?.id == previous.baselineID ? .recent : .estimate)
        } else {
            basis = recent == nil ? .assessment : .recent
        }
        _goal = State(initialValue: value)
        _source = State(initialValue: basis)
        _minutes = State(initialValue: max(1, (value.targetSeconds ?? 3600) / 60))
        _estimate = State(initialValue: value.baselineMinutes)
    }

    private var imperial: Bool { unitOverride ?? miles }
    private var recent: Record? { coach.training.recentBaseline(in: coach.history) }
    private var race: Bool { goal.event != nil }
    private var editing: Bool { coach.training.schedule.goal != nil }
    private var tomorrow: Date { Date().trainingDay.addingDays(1) }
    private var maximumDate: Date { Date().trainingDay.addingDays(1826) }
    private var adaptiveRow: AnyLayout {
        type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout())
    }

    private var title: String {
        switch page {
        case .target: editing ? "Edit goal" : "Your goal"
        case .availability: "Availability"
        case .preview: race ? "Plan preview" : "Your first week"
        }
    }

    private var actionTitle: String {
        switch page {
        case .target: race ? "Set my schedule" : "Plan my week"
        case .availability: race ? "Preview full plan" : "Preview my week"
        case .preview: editing ? "Update my plan" : race ? "Save full plan" : "Save my week"
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if page == .preview, race {
                    RaceCalendar(coach: coach, draft: $preview, miles: imperial,
                                 originalMinutes: originalMinutes) { page = .availability }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            switch page {
                            case .target: targetPage
                            case .availability: availability
                            case .preview: weeklyPreview
                            }
                        }.padding(18)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .background(Color(.systemGroupedBackground))
                    .id(page)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if page != .target {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back", systemImage: "chevron.left") {
                            page = page == .preview ? .availability : .target
                        }.accessibilityIdentifier("goal.back")
                    }
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 4) {
                        Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                        HStack(spacing: 4) {
                            ForEach(0..<3, id: \.self) { i in
                                Capsule().fill(i <= page.rawValue ? Color.primary : Color.secondary.opacity(0.20))
                                    .frame(width: 23, height: 4)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(title), step \(page.rawValue + 1) of 3")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(editing ? "Cancel" : "Skip") { seen = true; dismiss() }
                        .accessibilityIdentifier("goal.skip")
                }
            }
            .safeAreaInset(edge: .bottom) {
                RunAction(title: actionTitle, icon: page == .preview ? "checkmark" : "arrow.right",
                          identifier: "goal.continue", action: advance)
                    .disabled(page == .availability && goal.days.isEmpty)
            }
            .trainingError($issue)
        }
        .interactiveDismissDisabled(page != .target)
        .onAppear { seen = true }
        .sheet(isPresented: $choosingSource) { sourceSheet }
        .sheet(item: $editingRun) { run in
            PreviewDuration(run: run, originalMinutes: originalMinutes[run.id] ?? run.minutes, schedule: $preview)
        }
    }

    private var targetPage: some View {
        Group {
            Text("What’s your goal?").font(.largeTitle.bold())
            distanceCard
            LazyVGrid(columns: [GridItem(.adaptive(minimum: type >= .xxLarge ? 90 : 59), spacing: 6)], spacing: 6) {
                ForEach([5000.0, 7500, 10000, 21097.5, 42195], id: \.self) { distance in
                    let name = distance == 42195 ? "Full" : distance == 21097.5 ? "Half" :
                        (distance / 1000).formatted() + "K"
                    let selected = custom.isEmpty && distance == goal.metres
                    Button {
                        goal.metres = distance
                        custom = ""
                        showCustom = false
                    } label: {
                        GoalChoiceLabel(title: name, selected: selected)
                    }
                    .buttonStyle(PressFeedbackButtonStyle())
                    .accessibilityLabel(distance == 42195 ? "Marathon" : distance == 21097.5 ? "Half marathon" : name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("goal.target.\([7500, 10000, 21097.5, 42195, 5000].firstIndex(of: distance) ?? 0)")
                }
            }
            if showCustom {
                TextField("Distance in \(RunFormat.unit(imperial))", text: $custom)
                    .keyboardType(.decimalPad).trainingCard().accessibilityIdentifier("goal.custom")
            }
            VStack(alignment: .leading, spacing: 7) {
                adaptiveRow {
                    Label("Aim", systemImage: "target").font(.headline)
                    if type < .xxLarge { Spacer() }
                    Picker("Aim", selection: $goal.aim) {
                        ForEach(RunGoal.Aim.allCases, id: \.self) { Text($0.rawValue) }
                    }.labelsHidden().frame(minHeight: 44).accessibilityIdentifier("goal.aim")
                }
                if goal.aim == .time {
                    Stepper("Finish in \(RunFormat.duration(minutes * 60))", value: $minutes, in: 1...1440)
                        .frame(minHeight: 44)
                }
                Divider()
                if race {
                    adaptiveRow {
                        Label("Race date", systemImage: "calendar").font(.headline)
                        if type < .xxLarge { Spacer() }
                        DatePicker("Race date", selection: dateBinding, in: tomorrow...maximumDate, displayedComponents: .date)
                            .labelsHidden().frame(minHeight: 44).accessibilityIdentifier("goal.datePicker")
                    }
                } else {
                    Button { goal.event = Date().trainingDay.addingDays(90) } label: {
                        HStack {
                            Label("Add a race date", systemImage: "calendar.badge.plus")
                            Spacer()
                            Image(systemName: "plus").accessibilityHidden(true)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("goal.date")
                }
            }.trainingCard()
            if let event = goal.event {
                adaptiveRow {
                    let remaining = Date().days(to: event)
                    Text(remaining < 1 || event.trainingDay > maximumDate ? "Choose a future date within five years." :
                         remaining == 1 ? "Tomorrow" : "\(remaining) days to go")
                        .foregroundStyle(.secondary)
                    if type < .xxLarge { Spacer() }
                    Button("No date yet") { goal.event = nil }
                        .frame(minHeight: 44).accessibilityIdentifier("goal.noDate")
                }.font(.subheadline)
            }
            NavigationLink {
                DataHub(coach: coach)
            } label: {
                Label("Restore or import a plan", systemImage: "square.and.arrow.down")
                    .frame(minHeight: 44)
            }.font(.subheadline.weight(.medium))
        }
    }

    private var dateBinding: Binding<Date> {
        Binding(get: {
            min(maximumDate, max(tomorrow, goal.event?.trainingDay ?? tomorrow))
        }, set: { goal.event = $0.trainingDay })
    }

    private var customValue: Double? {
        guard !custom.isEmpty, let value = try? Double(custom, format: .number), value.isFinite else { return nil }
        return value * (imperial ? RunFormat.metersPerMile : 1000)
    }

    private var distanceCard: some View {
        var sample = goal
        if let value = customValue, (100...500000).contains(value) { sample.metres = value }
        return VStack(alignment: .leading, spacing: 5) {
            Text(sample.raceTitle.uppercased()).font(.caption.bold()).tracking(0.8)
            Text(custom.isEmpty || customValue.map { (100...500000).contains($0) } == true ? sample.title(imperial) : "—")
                .font(.system(.largeTitle, design: .rounded, weight: .black))
                .minimumScaleFactor(0.72)
                .monospacedDigit()
            adaptiveRow {
                Button {
                    showCustom.toggle()
                    if !showCustom { custom = "" }
                } label: {
                    Label(showCustom ? "Cancel" : "Custom distance", systemImage: "pencil")
                        .frame(minHeight: 44)
                }.accessibilityIdentifier("goal.customToggle")
                Button {
                    if !custom.isEmpty {
                        guard let d = customValue, (100...500000).contains(d) else {
                            issue = "Enter a valid distance before changing units."
                            return
                        }
                        goal.metres = d
                        custom = ""
                        showCustom = false
                    }
                    unitOverride = !imperial
                } label: {
                    Text(imperial ? "km" : "mi").underline().frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel(imperial ? "Use kilometres" : "Use miles")
            }.font(.footnote.weight(.semibold)).buttonStyle(PressFeedbackButtonStyle())
        }
        .foregroundStyle(Color.black)
        .padding(.trailing, type >= .xxLarge ? 0 : 87)
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .trailing) {
            if type < .xxLarge { GoalCourseMark(ink: .black, ground: RunTheme.lime).frame(width: 99) }
        }
        .background(RunTheme.lime)
        .clipShape(RoundedRectangle(cornerRadius: 24))
    }

    private var visibleDays: [Date] {
        (0..<7).map { Date().trainingDay.addingDays($0) }.filter { day in
            goal.event.map { day < $0.trainingDay } ?? true
        }
    }

    private var availability: some View {
        Group {
            VStack(alignment: .leading, spacing: 5) {
                Text("When can you run?").font(.largeTitle.bold())
                Text(goal.title(imperial) + (goal.event.map { " · " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                adaptiveRow {
                    Text("Running days").font(.headline)
                    if type < .xxLarge { Spacer() }
                    Text("Choose up to 3").font(.subheadline).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: type >= .xxLarge ? 85 : 44), spacing: 4)]) {
                    ForEach(visibleDays, id: \.self) { day in
                        dayButton(day)
                    }
                }
                Text("Leave a rest day between runs.").font(.footnote).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                adaptiveRow {
                    Text("Time per run").font(.headline)
                    if type < .xxLarge { Spacer() }
                    Text("Up to \(goal.limit) min").foregroundStyle(.secondary).font(.subheadline)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: type >= .xxLarge ? 85 : 48), spacing: 5)]) {
                    ForEach([15, 20, 30, 40, 45, 60], id: \.self) { limit in
                        Button { goal.limit = limit } label: {
                            GoalChoiceLabel(title: "\(limit)m", selected: limit == goal.limit)
                        }
                        .buttonStyle(PressFeedbackButtonStyle())
                        .accessibilityIdentifier("goal.limit.\(limit)")
                        .accessibilityLabel("\(limit) minutes")
                        .accessibilityAddTraits(limit == goal.limit ? .isSelected : [])
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Starting point").font(.headline)
                VStack(alignment: .leading, spacing: 6) {
                    startingPoint
                    if source != .assessment {
                        Divider()
                        Toggle("Include walk breaks", isOn: Binding(
                            get: { goal.walkBreaks ?? (goal.level == .new) },
                            set: { goal.walkBreaks = $0 }
                        )).frame(minHeight: 44)
                    }
                }.trainingCard()
                DisclosureGroup("Training preferences") {
                    Picker("Experience", selection: $goal.level) {
                        ForEach(RunGoal.Level.allCases, id: \.self) { Text($0.rawValue) }
                    }.frame(minHeight: 44)
                    Stepper("Limit · \(goal.limit) min", value: $goal.limit, in: 10...240, step: 5)
                        .frame(minHeight: 44)
                }.frame(minHeight: 44).font(.subheadline)
            }
            if let event = goal.event {
                Label("These days repeat until \(event.formatted(date: .abbreviated, time: .omitted)). You can change the schedule later.",
                      systemImage: "calendar").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func dayButton(_ day: Date) -> some View {
        let index = day.weekdayIndex
        let selected = goal.days.contains(index)
        return Button {
            if selected {
                goal.days.remove(index)
            } else if goal.days.count >= 3 {
                issue = "Deselect a day before adding another."
            } else if goal.days.contains(where: { abs(index - $0) == 1 || abs(index - $0) == 6 }) {
                issue = "Choose another day to leave one rest day between runs."
            } else {
                goal.days.insert(index)
            }
        } label: {
            VStack(spacing: 3) {
                Text(day.formatted(.dateTime.weekday(.abbreviated))).font(.footnote.bold())
                if selected { Circle().frame(width: 5, height: 5).accessibilityHidden(true) }
            }
            .foregroundStyle(selected ? Color.black : .primary)
            .frame(maxWidth: .infinity, minHeight: 49)
            .background(selected ? RunTheme.lime : Color(.secondarySystemGroupedBackground), in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedbackButtonStyle())
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide)))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("goal.day.\(index)")
    }

    private var startingPoint: some View {
        let title: String
        let detail: String
        switch source {
        case .assessment:
            title = "Find out on my first run"
            detail = "Up to \(min(12, goal.limit)) min · Run or walk"
        case .recent:
            title = "Last comfortable run"
            if let recent {
                detail = recent.date.formatted(.dateTime.month().day()) + " · " +
                    RunFormat.distance(recent.engine.meters, miles: imperial) + " · " + RunFormat.clock(recent.engine.elapsed)
            } else { detail = "Choose another starting point." }
        case .estimate:
            title = "My estimate"
            detail = "\(estimate) comfortable minutes"
        }
        return Button { choosingSource = true } label: {
            adaptiveRow {
                if type < .xxLarge {
                    Image(systemName: "waveform.path.ecg").font(.headline)
                        .frame(width: 38, height: 38).background(RunTheme.recovery.opacity(0.22), in: Circle())
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                if type < .xxLarge { Spacer(minLength: 0) }
                Text("Change").font(.subheadline.weight(.medium)).foregroundStyle(.blue)
            }
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(PressFeedbackButtonStyle()).accessibilityIdentifier("goal.source")
    }

    private var sourceSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("What feels easy?").font(.largeTitle.bold())
                    Text("Pick an effort you could comfortably repeat.").foregroundStyle(.secondary)
                    if let recent {
                        TrainingChoice(title: "Use my last comfortable run",
                                       detail: RunFormat.clock(recent.engine.elapsed) + " · " +
                                            RunFormat.distance(recent.engine.meters, miles: imperial),
                                       selected: source == .recent) { source = .recent }
                            .accessibilityIdentifier("goal.recent")
                    }
                    TrainingChoice(title: "Use my own estimate", detail: "Choose a comfortable time",
                                   selected: source == .estimate) { source = .estimate }
                        .accessibilityIdentifier("goal.estimate")
                    if source == .estimate {
                        Stepper("\(estimate) minutes", value: $estimate, in: 1...240).trainingCard()
                    }
                    TrainingChoice(title: "Find out on my first run", detail: "Up to \(min(12, goal.limit)) min · Walk breaks included",
                                   selected: source == .assessment) { source = .assessment }
                        .accessibilityIdentifier("goal.first")
                }.padding(18)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Starting point").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                RunAction(title: "Use this starting point", icon: "checkmark", identifier: "goal.useSource") {
                    choosingSource = false
                }
            }
        }
    }

    private var weeklyPreview: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(goal.title(imperial) + " goal").font(.largeTitle.bold())
            Text(goal.aim.rawValue + (goal.targetSeconds.map { " · " + RunFormat.duration($0) } ?? ""))
            let active = preview.current.filter { !$0.skipped }
            let count = active.count == 1 ? "1 run" : "\(active.count) runs"
            let total = active.reduce(0) { $0 + $1.minutes }
            Text(count + (active.contains(where: { $0.pinned }) ? "" : " · \(total) min"))
                .font(.title2.bold()).padding(.top, 4)
            ForEach(preview.current) { run in
                if run.pinned || run.skipped || run.record(in: coach.history) != nil {
                    SessionLine(session: run, miles: imperial,
                                done: run.record(in: coach.history)?.engine.completedAsPlanned == true).trainingCard()
                } else {
                    Button { editingRun = run } label: {
                        HStack {
                            SessionLine(session: run, miles: imperial)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }.trainingCard().multilineTextAlignment(.leading)
                    }.buttonStyle(PressFeedbackButtonStyle())
                    .accessibilityIdentifier("goal.adjust")
                }
            }
            Label(goal.needsRun ? "Check in after your first run to shape your next week." :
                    "Tap a run to adjust its length. The other days stay free for rest.", systemImage: "info.circle")
                .font(.subheadline).foregroundStyle(.secondary)
            if editing {
                Text("This replaces upcoming automatic sessions. Trainer sessions and past runs stay in place.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("Edit days or time") { page = .availability }.frame(minHeight: 44)
        }
    }

    private func advance() {
        do {
            switch page {
            case .target:
                if !custom.isEmpty {
                    guard let value = customValue, (100...500000).contains(value) else {
                        throw TrainingIssue("Enter a distance between 100 m and 500 km.")
                    }
                    goal.metres = value
                }
                if let event = goal.event, !(tomorrow...maximumDate).contains(event.trainingDay) {
                    throw TrainingIssue("Choose a future race within five years.")
                }
                goal.targetSeconds = goal.aim == .time ? minutes * 60 : nil
                goal.days.formIntersection(visibleDays.map(\.weekdayIndex))
                page = .availability
            case .availability:
                guard source != .recent || recent != nil else { throw TrainingIssue("Choose another starting point.") }
                guard !goal.days.isEmpty, goal.days.count <= 3,
                      !goal.days.contains(where: { goal.days.contains($0 % 7 + 1) }) else {
                    throw TrainingIssue("Choose up to three days with a rest day between them.")
                }
                goal.started = .now
                goal.needsRun = source == .assessment
                goal.baselineID = source == .recent ? recent?.id : nil
                goal.baselineMinutes = source == .recent ? min(240, max(1, Int((recent?.engine.elapsed ?? 0) / 60))) : estimate
                goal.weeklyFrequency = goal.days.count
                goal.walkBreaks = goal.needsRun || (goal.walkBreaks ?? (goal.level == .new))
                var plan = coach.training.schedule
                try plan.replaceGoal(goal, history: coach.history)
                revision = coach.training.revision
                reviewedHistory = Set(coach.history.map(\.id))
                originalMinutes = Dictionary(uniqueKeysWithValues: plan.sessions.map { ($0.id, $0.minutes) })
                preview = plan
                page = .preview
            case .preview:
                guard revision == coach.training.revision, goal.started.trainingDay == Date().trainingDay,
                      reviewedHistory == Set(coach.history.map(\.id)) else {
                    throw TrainingIssue("Your plan or history changed. Go back and preview again.")
                }
                var state = coach.training
                state.accept(preview, label: (editing ? "Updated " : "Started ") + goal.title(imperial))
                guard coach.saveTraining(state) else { throw TrainingIssue("Could not save your plan.") }
                miles = imperial
                dismiss()
            }
        } catch { issue = error.localizedDescription }
    }
}

struct GoalChoiceLabel: View {
    let title: String
    let selected: Bool
    var body: some View {
        Text(title).font(.subheadline.bold())
            .frame(maxWidth: .infinity, minHeight: 45)
            .foregroundStyle(selected ? Color(.systemBackground) : Color.primary)
            .background(selected ? Color.primary : Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 15))
            .contentShape(Rectangle())
    }
}
