import SwiftUI
import RunCore

@main
struct IntervalRunApp: App {
    @StateObject private var coach = Coach()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView(coach: coach)
                .onChange(of: phase, initial: true) { _, phase in
                    if phase == .active {
                        StravaSync.shared.resume(coach.history)
                        coach.refreshTraining()
                        if !coach.training.schedule.sessions.isEmpty { coach.syncLibrary() }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                    coach.refreshTraining()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                    coach.refreshTraining()
                }
                .onChange(of: coach.training.revision) { _, _ in TrainingReminders.sync(coach) }
                .onChange(of: coach.history.map(\.id)) { _, _ in TrainingReminders.sync(coach) }
                .onChange(of: coach.engine?.plan.id) { _, _ in TrainingReminders.sync(coach) }
        }
    }
}

extension View {
    func coachErrorAlert(_ coach: Coach, active: Bool = true) -> some View {
        alert("Interval Run", isPresented: Binding(
            get: { active && coach.error != nil },
            set: { if !$0, active { coach.error = nil } }
        )) {
            Button("OK") { coach.error = nil }
        } message: {
            Text(coach.error ?? "")
        }
    }
}

struct PressFeedbackButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    var pressedOpacity: Double = 0.88
    @Environment(\.accessibilityReduceMotion) private var reduce

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduce ? scale : 1)
            .opacity(configuration.isPressed ? pressedOpacity : 1)
            .animation(reduce ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct RunAction: View {
    let title: String
    let icon: String
    var identifier: String? = nil
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Group {
            if let identifier {
                actionButton
                    .accessibilityIdentifier(identifier)
            } else {
                actionButton
            }
        }
        .opacity(enabled ? 1 : 0.4)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var actionButton: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 56)
                .foregroundStyle(.black)
                .background(RunTheme.lime, in: Capsule())
        }
        .buttonStyle(PressFeedbackButtonStyle())
    }
}

private struct RootView: View {
    @ObservedObject var coach: Coach
    @AppStorage("appearance") private var appearance = "System"
    @Environment(\.accessibilityReduceMotion) private var reduce
    #if DEBUG
    @State private var debugAppearanceOverride: String?
    #endif

    init(coach: Coach) {
        self.coach = coach
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--appearance"), idx + 1 < args.count {
            let value = args[idx + 1].lowercased()
            if value == "dark" {
                _debugAppearanceOverride = State(initialValue: "Dark")
            } else if value == "light" {
                _debugAppearanceOverride = State(initialValue: "Light")
            } else {
                _debugAppearanceOverride = State(initialValue: nil)
            }
        } else {
            _debugAppearanceOverride = State(initialValue: nil)
        }
        #endif
    }

    private var isLive: Bool {
        coach.engine != nil || coach.countdown != nil
    }

    private var effectiveAppearance: String {
        #if DEBUG
        if let debugAppearanceOverride { return debugAppearanceOverride }
        #endif
        return appearance
    }

    private var userColorScheme: ColorScheme? {
        switch effectiveAppearance {
        case "Dark": return .dark
        case "Light": return .light
        default: return nil
        }
    }

    var body: some View {
        ZStack {
            WorkoutTabs(coach: coach)
                .accessibilityHidden(isLive)
            if isLive {
                LiveView(coach: coach)
                    .transition(reduce ? .identity : .opacity)
                    .zIndex(1)
            }
        }
        .animation(reduce ? nil : .easeInOut(duration: 0.28), value: isLive)
        .preferredColorScheme(isLive ? .dark : userColorScheme)
        .fullScreenCover(item: $coach.selected) { record in
            SummaryView(record: record, coach: coach)
                .preferredColorScheme(userColorScheme)
        }
        .coachErrorAlert(coach, active: coach.selected == nil)
        #if DEBUG
        .onChange(of: appearance) { _, _ in
            debugAppearanceOverride = nil
        }
        #endif
    }
}

private struct WorkoutTabs: View {
    @ObservedObject var coach: Coach
    @State private var tab = 0
    @State private var draft: Plan?
    @State private var settings = false
    @State private var onboarding = false
    @State private var incoming: InboxFile?
    @State private var issue: String?
    @AppStorage("goalIntroSeen") private var seen = false
    @State private var removing: Plan?
    @State private var selectedWorkout: Plan?
    #if DEBUG
    @State private var appliedUILaunchArgs = false
    #endif
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TabView(selection: $tab) {
            Tab(value: 0) {
                CatalogView(
                    coach: coach,
                    selectedPlan: $selectedWorkout,
                    onCreate: openBuilder,
                    onOpenSettings: { settings = true },
                    onEditCustom: { draft = $0 },
                    onDeleteCustom: { removing = $0 },
                    onSavedCustom: { tab = 0 }
                )
            } label: {
                Label("Workouts", systemImage: "figure.run")
                    .accessibilityIdentifier("tab.workouts")
            }

            Tab(value: 2) {
                HistoryView(coach: coach)
            } label: {
                Label("History", systemImage: "clock")
                    .accessibilityIdentifier("tab.history")
            }
        }
        .tint(scheme == .dark ? RunTheme.lime : .black)
        .onAppear {
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--show-goals") { onboarding = true; return }
            if args.contains("--silent-cues") || args.contains("--reset-store") { return }
            #endif
            if !seen && coach.training.schedule.goal == nil && coach.engine == nil &&
                coach.history.isEmpty && coach.saved.isEmpty && incoming == nil { onboarding = true }
        }
        .sheet(isPresented: $onboarding) { GoalSetup(coach: coach) }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            guard coach.engine == nil, coach.selected == nil, !coach.starting, !coach.busy else {
                coach.error = "Finish the current run before importing a file."
                return
            }
            guard draft == nil && incoming == nil else { issue = "Finish your current edit, then open this file again."; return }
            Task {
                do {
                    let file = try await InboxFile.read(url)
                    settings = false
                    onboarding = false
                    incoming = file
                } catch { issue = error.localizedDescription }
            }
        }
        .sheet(item: $incoming) { file in
            NavigationStack {
                FileReview(coach: coach, file: file)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { incoming = nil } } }
            }
        }
        .trainingError($issue)
        .sheet(item: $draft) { plan in
            WorkoutEditor(plan: plan, editing: true, coach: coach) {
                tab = 0
            }
        }
        .sheet(isPresented: $settings) { CoachingSheet(coach: coach) }
        .confirmationDialog("Delete this workout?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { plan in
            Button("Delete \(plan.name)", role: .destructive) { coach.remove(plan) }
        } message: { _ in Text("Past runs will stay in History.") }
        #if DEBUG
        .onAppear {
            applyUILaunchArgumentsIfNeeded()
        }
        #endif
    }

    private func openBuilder() {
        draft = Plan(name: "", steps: [
            Step(stage: .hard, trigger: .time(60)),
            Step(stage: .easy, trigger: .time(30))
        ], rounds: 4)
    }

    #if DEBUG
    private func applyUILaunchArgumentsIfNeeded() {
        guard !appliedUILaunchArgs else { return }
        appliedUILaunchArgs = true
        let args = ProcessInfo.processInfo.arguments

        func value(after flag: String) -> String? {
            guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
            return args[idx + 1]
        }

        if let tabRaw = value(after: "--open-tab"), let targetTab = Int(tabRaw), (0...2).contains(targetTab) {
            tab = targetTab == 2 ? 2 : 0
        }
        if let presetRaw = value(after: "--open-preset"),
           let presetIndex = Int(presetRaw),
           Plan.presets.indices.contains(presetIndex) {
            tab = 0
            selectedWorkout = Plan.presets[presetIndex]
        }
        if args.contains("--open-builder") {
            openBuilder()
        }
        if args.contains("--open-settings") {
            settings = true
        }
    }
    #endif
}

private struct CatalogView: View {
    @ObservedObject var coach: Coach
    @Binding var selectedPlan: Plan?
    let onCreate: () -> Void
    let onOpenSettings: () -> Void
    let onEditCustom: (Plan) -> Void
    let onDeleteCustom: (Plan) -> Void
    let onSavedCustom: () -> Void

    @State private var setupGoal = false
    private var hasSchedule: Bool { coach.training.schedule.goal != nil || !coach.training.schedule.sessions.isEmpty }
    private var featured: Plan { coach.history.first?.engine.plan ?? Plan.presets[0] }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    let next = coach.training.schedule.next(in: coach.history)
                    Button {
                        if let next { coach.start(next.plan) }
                        else { selectedPlan = featured }
                    } label: {
                        FeaturedRun(plan: next?.plan ?? featured, repeatRun: !coach.history.isEmpty,
                                    progress: next == nil ? WorkoutProgress(plan: featured, history: coach.history) : nil,
                                    scheduled: next?.day)
                    }
                    .buttonStyle(PressFeedbackButtonStyle(scale: 0.98, pressedOpacity: 0.92))
                    .accessibilityIdentifier("home.featuredCard")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                Section {
                    if hasSchedule {
                        NavigationLink {
                            MyPlan(coach: coach)
                        } label: { GoalStrip(coach: coach) }
                            .accessibilityIdentifier("home.plan")
                    } else {
                        Button { setupGoal = true } label: {
                            Label("Set a running goal", systemImage: "flag").font(.headline).frame(minHeight: 44)
                        }.accessibilityIdentifier("home.goal")
                    }
                }
                Section {
                    if coach.saved.isEmpty {
                        Text("Create intervals or save a copy of a preset.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        rows(coach.saved, custom: true)
                    }
                } header: {
                    HStack {
                        Text("My Workouts")
                            .font(.title2.bold())
                            .foregroundStyle(Color(.label))
                        Spacer()
                        Button(action: onCreate) {
                            Label("Create", systemImage: "plus")
                                .font(.subheadline.bold())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("home.createButton")
                    }
                    .textCase(nil)
                }
                Section {
                    rows(Plan.presets, custom: false)
                } header: {
                    Text("Presets")
                        .font(.title2.bold())
                        .foregroundStyle(Color(.label))
                        .textCase(nil)
                }
            }
            .listSectionSpacing(14)
            .sheet(isPresented: $setupGoal) { GoalSetup(coach: coach) }
            .navigationTitle("Workouts")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(item: $selectedPlan) { plan in
                WorkoutEditor(plan: plan, editing: false, coach: coach, onSave: onSavedCustom)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { TrainingLibraryView(coach: coach) } label: {
                        Label("Training files", systemImage: "folder.badge.plus")
                    }.accessibilityIdentifier("home.files")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape", action: onOpenSettings)
                        .accessibilityIdentifier("home.settingsButton")
                }
            }
        }
    }

    private func rows(_ plans: [Plan], custom: Bool) -> some View {
        ForEach(Array(plans.enumerated()), id: \.element.id) { index, plan in
            NavigationLink {
                WorkoutEditor(plan: plan, editing: false, coach: coach, onSave: onSavedCustom)
            } label: {
                WorkoutRow(plan: plan, custom: custom, progress: WorkoutProgress(plan: plan, history: coach.history))
            }
            .accessibilityIdentifier(custom ? "custom.row.\(index)" : "preset.row.\(index)")
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if custom {
                    Button("Delete", role: .destructive) { onDeleteCustom(plan) }
                    Button("Edit") { onEditCustom(plan) }.tint(.blue)
                }
            }
        }
    }
}

private struct WorkoutRow: View {
    let plan: Plan
    let custom: Bool
    let progress: WorkoutProgress?
    @AppStorage("paceMiles") private var paceMiles = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: RunTheme.symbol(for: plan, custom: custom))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.black)
                .frame(width: 42, height: 42)
                .background(RunTheme.hue(for: plan, custom: custom).opacity(0.55), in: RoundedRectangle(cornerRadius: 13))
                .background(.white, in: RoundedRectangle(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(plan.name).font(.headline)
                Text(RunFormat.summary(plan, miles: paceMiles)).font(.footnote).foregroundStyle(.secondary)
                if let progress {
                    Text(progress.summary(miles: paceMiles))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                }
            }
        }
        .frame(minHeight: 44)
    }
}

private struct FeaturedRun: View {
    var plan: Plan
    var repeatRun: Bool
    let progress: WorkoutProgress?
    var scheduled: Date? = nil
    @AppStorage("paceMiles") private var paceMiles = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let scheduled {
                Label((Calendar.current.isDateInToday(scheduled) ? "TODAY · " : "NEXT · ") +
                      scheduled.formatted(.dateTime.weekday(.abbreviated).day().month()).uppercased(), systemImage: "figure.run")
                    .font(.caption2.bold()).tracking(1)
            } else {
                Label(repeatRun ? "RUN AGAIN" : "QUICK START", systemImage: repeatRun ? "repeat" : "bolt.fill")
                    .font(.caption2.bold()).tracking(1)
            }
            Text(plan.name).font(.title.bold()).lineLimit(2).minimumScaleFactor(0.8)
            Text(RunFormat.summary(plan, miles: paceMiles)).font(.subheadline)
            if let progress, progress.runs.count > 1 {
                Text(progress.summary(miles: paceMiles)).font(.footnote.bold())
            }
            Label(scheduled == nil ? "Set up run" : "Start run", systemImage: "play.fill")
                .font(.subheadline.bold()).foregroundStyle(.white)
                .padding(.horizontal, 18).frame(minHeight: 44)
                .background(.black, in: Capsule()).padding(.top, 10)
        }
        .padding(20)
        .padding(.trailing, dynamicTypeSize.isAccessibilitySize ? 0 : 76)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.black)
        .background(alignment: .trailing) {
            if !dynamicTypeSize.isAccessibilitySize {
                Canvas { context, size in
                    context.translateBy(x: size.width * 1.25, y: size.height * 0.48)
                    context.rotate(by: .degrees(31))
                    for lane in 0..<9 {
                        let inset = CGFloat(lane) * 7
                        let rect = CGRect(x: -95, y: -240, width: 190, height: 350).insetBy(dx: inset, dy: inset)
                        context.stroke(Capsule().path(in: rect), with: .color(.black), lineWidth: lane == 3 ? 5 : 2)
                    }
                    let marker = Path(ellipseIn: CGRect(x: -82, y: -8, width: 16, height: 16))
                    context.fill(marker, with: .color(.white))
                    context.stroke(marker, with: .color(.black), lineWidth: 3)
                }
                .frame(width: 102).clipped()
                .accessibilityHidden(true)
            }
        }
        .background(RunTheme.lime)
        .clipShape(RoundedRectangle(cornerRadius: 26))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

struct CoachingSheet: View {
    @ObservedObject var coach: Coach
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = "System"
    @AppStorage("paceMiles") private var paceMiles = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Distance & pace") {
                    Picker("Units", selection: $paceMiles) {
                        Text("Kilometres (km)").tag(false)
                        Text("Miles (mi)").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings.units")
                }
                Section("Coaching") {
                    Toggle("Voice cues", isOn: $coach.voice)
                        .accessibilityIdentifier("settings.voiceToggle")
                    Toggle("Interval tones", isOn: $coach.tones)
                        .accessibilityIdentifier("settings.tonesToggle")
                    Toggle("Haptics", isOn: $coach.haptics)
                        .accessibilityIdentifier("settings.hapticsToggle")
                }
                Section {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
                    }
                } footer: {
                    Text("The running screen stays dark for contrast. Motion follows iPhone accessibility settings.")
                }
                Section("Training") {
                    NavigationLink { MyPlan(coach: coach) } label: { Label("My plan & goals", systemImage: "flag") }
                        .accessibilityIdentifier("settings.plan")
                    NavigationLink { TrainingLibraryView(coach: coach) } label: { Label("Training files", systemImage: "doc") }
                    NavigationLink { DataHub(coach: coach) } label: { Label("Backup & restore", systemImage: "lock") }
                        .accessibilityIdentifier("settings.data")
                    NavigationLink { AdviceView(coach: coach) } label: { Label("Ask ChatGPT", systemImage: "sparkles") }
                }
                StravaSettingsSection()
                Section("Privacy") {
                    Link("Privacy policy", destination: URL(string: "https://github.com/mehdi89/interval-run-app/blob/main/PRIVACY.md")!)
                        .accessibilityIdentifier("settings.privacy")
                }
                #if DEBUG
                SimulatorSettingsSection(coach: coach, sim: coach.sim)
                #endif
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { dismiss() }
                    .accessibilityIdentifier("settings.doneButton")
            }
        }
        .onChange(of: coach.countdown != nil || coach.engine != nil || coach.selected != nil) { _, presenting in
            if presenting { dismiss() }
        }
    }
}

#if DEBUG
private struct SimulatorSettingsSection: View {
    @ObservedObject var coach: Coach
    @ObservedObject var sim: SimulatorEnvironment

    private var canSwitchSensors: Bool {
        coach.engine == nil && coach.countdown == nil && !coach.starting && !coach.busy
    }

    var body: some View {
        Section {
            Toggle("Simulated sensors", isOn: Binding(
                get: { coach.isSimulating },
                set: { coach.debugToggleSimulatedMode($0) }
            ))
            .disabled(!canSwitchSensors)

            VStack(alignment: .leading, spacing: 8) {
                Text("Workout speed")
                Picker("Workout speed", selection: $sim.speed) {
                    Text("1×").tag(1.0)
                    Text("10×").tag(10.0)
                    Text("60×").tag(60.0)
                }
                .pickerStyle(.segmented)
            }

            Toggle("Simulate movement", isOn: $sim.isMoving)
            Toggle("Skip 3-2-1 countdown", isOn: $sim.skipCountdown)

            Picker("Sensor condition", selection: $sim.fault) {
                ForEach(SimulatorFault.allCases) { fault in
                    Text(fault.title).tag(fault)
                }
            }

            Toggle("Simulate Watch disconnected", isOn: $sim.isDisconnected)

            Button("Seed sample history") {
                coach.debugSeedHistory()
            }
            Button("Import sample Watch run") {
                coach.debugInjectWatchRecord()
            }
            Button("Clear history", role: .destructive) {
                coach.debugClearHistory()
            }
        } header: {
            Text("Simulator & Testing")
        } footer: {
            Text("Debug only. Simulated metrics are never written to Apple Health.")
        }
    }
}
#endif
