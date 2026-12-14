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
    @ObservedObject var coach: Coach
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage("paceMiles") private var miles = false
    @AppStorage("goalIntroSeen") private var seen = false
    @State private var step = 0
    @State private var goal: RunGoal
    @State private var custom = ""
    @State private var preview: TrainingSchedule?
    @State private var issue: String?
    @State private var useDate = false
    @State private var useTime = false
    @State private var minutes = 60
    @State private var estimate = 15
    @State private var revision: UUID?
    @State private var reviewedHistory = Set<UUID>()
    @State private var unitOverride: Bool?
    @State private var baseline = 0

    private let distances = [7500.0, 10000, 21097.5, 42195]
    private var imperial: Bool { unitOverride ?? miles }
    private var recent: Record? {
        coach.training.recentBaseline(in: coach.history)
    }

    init(coach: Coach, target: Double? = nil) {
        self.coach = coach
        var value = coach.training.schedule.goal ?? RunGoal()
        if let target { value.metres = target; value.aim = .finish; value.targetSeconds = nil }
        _goal = State(initialValue: value)
        _baseline = State(initialValue: coach.training.schedule.goal?.needsRun == false ? 2 : 0)
        _useDate = State(initialValue: value.event != nil)
        _useTime = State(initialValue: value.targetSeconds != nil)
        _minutes = State(initialValue: max(1, (value.targetSeconds ?? 3600) / 60))
        _estimate = State(initialValue: value.baselineMinutes)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if step < 3 {
                        ProgressView(value: Double(step + 1), total: 3)
                            .tint(.primary).accessibilityLabel("Step \(step + 1) of 3")
                    }
                    switch step {
                    case 0: targetPage
                    case 1: schedulePage
                    case 2: baselinePage
                    default: reviewPage
                    }
                    NavigationLink("Restore or import a plan") { DataHub(coach: coach) }.frame(minHeight: 44)
                }.padding(20).id(step)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(["Your goal", "Your week", "Starting point", "First week"][step])
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if step > 0 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back", systemImage: "chevron.left") { step -= 1 }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(coach.training.schedule.goal == nil ? "Skip" : "Cancel") { seen = true; dismiss() }
                        .accessibilityIdentifier("goal.skip")
                }
            }
            .safeAreaInset(edge: .bottom) {
                RunAction(title: ["Continue", "Continue", "Preview my week", "Use this week"][step],
                          icon: step == 3 ? "checkmark" : "arrow.right", identifier: "goal.continue", action: advance)
                    .disabled(step == 1 && goal.days.isEmpty)
            }
            .trainingError($issue)
        }
        .interactiveDismissDisabled(step > 0)
        .onAppear { if !seen { seen = true } }

    }

    private var targetPage: some View {
        Group {
            Text("What are you running toward?").font(.largeTitle.bold())
            Text("Choose a distance. You can change it any time.").foregroundStyle(.secondary)
            let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            row {
                Text("Distance").font(.headline)
                if !type.isAccessibilitySize { Spacer() }
                Button(imperial ? "Use kilometres" : "Use miles") {
                    if let distance = customValue { goal.metres = distance }
                    custom = ""
                    unitOverride = !imperial
                }.frame(minHeight: 44)
            }
            LazyVGrid(columns: Array(repeating: .init(.flexible()), count: type.isAccessibilitySize ? 1 : 2), spacing: 10) {
                ForEach(distances.indices, id: \.self) { index in
                    let d = distances[index]
                    let selected = goal.metres == d && custom.isEmpty
                    Button {
                        goal.metres = d
                        custom = ""
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(imperial ? ["4.66 mi","6.21 mi","13.1 mi","26.2 mi"][index]
                                     : ["7.5 km","10 km","21.1 km","42.2 km"][index])
                                    .font(.title2.bold()).minimumScaleFactor(0.8)
                                Spacer(minLength: 1)
                                if selected { Image(systemName: "checkmark").font(.caption.bold()) }
                            }
                            Text(["7.5K","10K","Half marathon","Marathon"][index]).font(.footnote)
                        }
                        .foregroundStyle(selected ? Color.black : .primary)
                        .trainingCard(selected ? RunTheme.lime : Color(.secondarySystemGroupedBackground))
                    }
                    .buttonStyle(PressFeedbackButtonStyle())
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("goal.target.\(index)")
                }
            }
            TextField(distances.contains(goal.metres) ? "Custom distance (\(RunFormat.unit(imperial)))" : goal.title(imperial), text: $custom)
                .keyboardType(.decimalPad).trainingCard().accessibilityIdentifier("goal.custom")
            VStack {
                Picker("My aim", selection: $goal.aim) {
                    ForEach(RunGoal.Aim.allCases, id: \.self) { Text($0.rawValue) }
                }.frame(minHeight: 44)
                if goal.aim == .time {
                    Toggle("Set a target time", isOn: $useTime)
                    if useTime { Stepper("\(minutes) min", value: $minutes, in: 1...1440) }
                }
                Toggle("Event date", isOn: $useDate).frame(minHeight: 44)
                if useDate {
                    DatePicker("Date", selection: Binding(get: { goal.event ?? Date().addingDays(90) },
                                                        set: { goal.event = $0 }), in: Date.now..., displayedComponents: .date)
                }
            }.trainingCard()
        }
    }

    private var customValue: Double? {
        guard !custom.isEmpty, let value = try? Double(custom, format: .number) else { return nil }
        return value * (imperial ? RunFormat.metersPerMile : 1000)
    }

    private var schedulePage: some View {
        Group {
            Text("When can you run?").font(.largeTitle.bold())
            Text("Running experience").font(.headline)
            let levels = Picker("Experience", selection: $goal.level) {
                ForEach(RunGoal.Level.allCases, id: \.self) { Text($0.rawValue) }
            }
            if type.isAccessibilitySize { levels.pickerStyle(.menu).frame(minHeight: 44) }
            else { levels.pickerStyle(.segmented) }
            Stepper("Usual runs per week · \(goal.weeklyFrequency)", value: $goal.weeklyFrequency, in: 0...7)
                .frame(minHeight: 44)
            Text("Available days").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 80 : 44), spacing: 4)]) {
                ForEach(1...7, id: \.self) { day in
                    let picked = goal.days.contains(day)
                    Button {
                        if picked { goal.days.remove(day) } else { goal.days.insert(day) }
                    } label: {
                        Text(["Mo","Tu","We","Th","Fr","Sa","Su"][day-1])
                            .font(.subheadline.bold()).foregroundStyle(picked ? Color.black : .primary)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(picked ? RunTheme.lime : Color(.secondarySystemGroupedBackground), in: Capsule())
                    }.accessibilityLabel(Calendar.current.weekdaySymbols[day % 7])
                        .accessibilityAddTraits(picked ? .isSelected : [])
                        .accessibilityIdentifier("goal.day.\(day)")
                }
            }
            Text("Time per run").font(.headline)
            Picker("Time per run", selection: $goal.limit) {
                ForEach([15,25,40,60,90,120], id: \.self) { Text("\($0) min").tag($0) }
            }.frame(minHeight: 44).trainingCard()
            TrainingNote(title: "Your schedule stays flexible", detail: "We’ll start with up to three easy sessions, leaving recovery days between them. Missed runs won’t be stacked.")
        }
    }

    private var baselinePage: some View {
        Group {
            Text("Start where you are.").font(.largeTitle.bold())
            Text("Choose a comfortable effort. No race test needed.").foregroundStyle(.secondary)
            TrainingChoice(title: "Record a first run", detail: "Easy run / walk · Up to 12 min", selected: baseline == 0) { baseline = 0 }
            if let recent {
                TrainingChoice(title: "Use a recent comfortable run",
                               detail: RunFormat.clock(recent.engine.elapsed) + " · " + RunFormat.distance(recent.engine.meters, miles: imperial),
                               selected: baseline == 1) { baseline = 1 }
            }
            TrainingChoice(title: "Start with an estimate", detail: "Time you can comfortably run or walk", selected: baseline == 2) {
                baseline = 2
            }.accessibilityIdentifier("goal.estimate")
            if baseline == 2 { Stepper("\(estimate) minutes", value: $estimate, in: 1...240).trainingCard() }
            TrainingNote(title: "Just a starting point", detail: "You’ll review each change before it affects your schedule.")
        }
    }

    @ViewBuilder private var reviewPage: some View {
        if let preview {
            Text(goal.title(imperial) + " goal").font(.largeTitle.bold())
            Text(goal.aim.rawValue)
            TrainingNote(title: "Why this week?",
                         detail: goal.needsRun ? "Check in after your first session. That effort shapes the next week." :
                            "Based on your \(goal.baselineMinutes)-minute starting point, experience and \(goal.limit)-minute limit. Build consistency before adding distance.",
                         color: RunTheme.lime)
            if let event = goal.event, event.timeIntervalSinceNow < 28 * 86400 {
                Text("Your event is close. Consider a nearer milestone or later date. This week doesn’t predict race readiness.").font(.subheadline)
            }
            ForEach(preview.current) { session in
                SessionLine(session: session, miles: imperial).trainingCard()
            }
            if coach.training.schedule.goal != nil {
                Text("This replaces upcoming automatic sessions. Trainer sessions and past runs stay in place.").font(.footnote)
            }
        }
    }

    private func advance() {
        do {
            switch step {
            case 0:
                if !custom.isEmpty {
                    guard let d = customValue, (100...500000).contains(d) else { throw TrainingIssue("Enter a distance between 100 m and 500 km.") }
                    goal.metres = d
                }
                goal.targetSeconds = goal.aim == .time && useTime ? minutes * 60 : nil
                goal.event = useDate ? (goal.event ?? Date().addingDays(90)) : nil
            case 2:
                guard baseline != 1 || recent != nil else { throw TrainingIssue("Choose another starting point.") }
                goal.started = .now
                goal.needsRun = baseline == 0
                goal.baselineID = baseline == 1 ? recent?.id : nil
                goal.baselineMinutes = baseline == 1 ? min(240, max(1, Int((recent?.engine.elapsed ?? 0) / 60))) : estimate
                var plan = coach.training.schedule
                try plan.replaceGoal(goal, history: coach.history)
                revision = coach.training.revision
                reviewedHistory = Set(coach.history.map(\.id))
                preview = plan
            case 3:
                guard let preview, revision == coach.training.revision, goal.started.trainingDay == Date().trainingDay,
                      reviewedHistory == Set(coach.history.map(\.id)) else { throw TrainingIssue("Your plan or history changed. Preview your week again.") }
                var state = coach.training
                state.accept(preview, label: "Started " + goal.title(imperial))
                guard coach.saveTraining(state) else { throw TrainingIssue("Could not save your week.") }
                miles = imperial
                dismiss()
                return
            default: break
            }
            step += 1
        } catch { issue = error.localizedDescription }
    }
}
