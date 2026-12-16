import SwiftUI
import RunCore

/// The track and flag shared by setup, the calendar, and the saved goal.
struct GoalCourseMark: View {
    let ink: Color
    let ground: Color

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            for lane in 0..<8 {
                let offset = CGFloat(lane) * w * 0.068
                var path = Path()
                path.move(to: CGPoint(x: 4 + offset, y: h))
                path.addLine(to: CGPoint(x: 4 + offset, y: h * 0.82))
                path.addCurve(to: CGPoint(x: w * 0.74 + offset, y: h * 0.1),
                              control1: CGPoint(x: 4 + offset, y: h * (0.25 + CGFloat(lane) * 0.055)),
                              control2: CGPoint(x: w * 0.74 + offset, y: h * (0.7 + CGFloat(lane) * 0.055)))
                path.addLine(to: CGPoint(x: w * 0.74 + offset, y: 0))
                context.stroke(path, with: .color(ink.opacity(lane == 3 ? 1 : 0.58)),
                               lineWidth: lane == 3 ? 3 : 1.25)
            }
            let pin = CGRect(x: w * 0.42 - 8, y: h * 0.60 - 8, width: 16, height: 16)
            context.fill(Path(ellipseIn: pin), with: .color(ground))
            context.stroke(Path(ellipseIn: pin), with: .color(ink), lineWidth: 2)
            context.fill(Path(ellipseIn: pin.insetBy(dx: 4.5, dy: 4.5)), with: .color(ink))
            context.translateBy(x: w * 0.33, y: h * 0.18)
            context.rotate(by: .degrees(-10))
            context.fill(Path(CGRect(x: 0, y: 0, width: 2, height: 32)), with: .color(ink))
            for i in 0..<4 {
                for j in 0..<3 {
                    let rect = CGRect(x: 2 + i * 6, y: j * 6, width: 6, height: 6)
                    context.fill(Path(rect), with: .color((i + j).isMultiple(of: 2) ? ink : ground))
                }
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension RunGoal {
    var raceTitle: String {
        switch metres {
        case 42195: "Marathon"
        case 21097.5: "Half marathon"
        case 10000: "10K"
        case 7500: "7.5K"
        case 5000: "5K"
        default: "Distance goal"
        }
    }
}

private extension RaceWeek {
    var rangeText: String {
        if start.trainingDay == end.trainingDay { return start.formatted(.dateTime.month(.abbreviated).day()) }
        return (start..<end).formatted(.interval.month(.abbreviated).day())
    }

    var runCount: String {
        let count = sessions.filter { !$0.skipped }.count
        return count == 0 ? "Rest" : count == 1 ? "1 run" : "\(count) runs"
    }

    var duration: String? {
        let runs = sessions.filter { !$0.skipped }
        // Pinned workouts may use distance, manual transitions or open segments.
        guard !runs.isEmpty, !runs.contains(where: { $0.pinned }) else { return nil }
        return "\(runs.reduce(0) { $0 + $1.minutes }) min"
    }
}

/// Both the unsaved preview and the live calendar read the same schedule structure.
/// The preview writes only to its draft. Saved runs use the existing session editor.
struct RaceCalendar: View {
    @ObservedObject var coach: Coach
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage("paceMiles") private var preferredMiles = false
    @Binding private var draft: TrainingSchedule
    private let setupMiles: Bool?
    private let originalMinutes: [UUID: Int]
    private let editDays: (() -> Void)?

    init(coach: Coach) {
        self.coach = coach
        _draft = .constant(TrainingSchedule())
        setupMiles = nil
        originalMinutes = [:]
        editDays = nil
    }

    init(coach: Coach, draft: Binding<TrainingSchedule>, miles: Bool,
         originalMinutes: [UUID: Int], editDays: @escaping () -> Void) {
        self.coach = coach
        _draft = draft
        setupMiles = miles
        self.originalMinutes = originalMinutes
        self.editDays = editDays
    }

    private var miles: Bool { setupMiles ?? preferredMiles }
    private var schedule: TrainingSchedule { editDays == nil ? coach.training.schedule : draft }

    var body: some View {
        ScrollView {
            if let goal = schedule.goal, let event = goal.event {
                let weeks = schedule.raceWeeks
                LazyVStack(alignment: .leading, spacing: 12) {
                    summary(goal, event: event)
                    let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                    layout {
                        Text("Training schedule").font(.headline)
                        if let editDays {
                            if !type.isAccessibilitySize { Spacer() }
                            Button(action: editDays) {
                                Label(goal.days.sorted().map { Calendar.current.shortWeekdaySymbols[$0 % 7] }
                                    .joined(separator: " · "), systemImage: "pencil")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(minHeight: 44)
                            }.accessibilityLabel("Change running days or time")
                        }
                    }
                    if goal.needsRun {
                        Text("Start with one run. Later sessions are estimates until you check in.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(weeks) { week in
                            NavigationLink {
                                weekDetail(week.index)
                            } label: {
                                weekLabel(week)
                            }
                            .buttonStyle(PressFeedbackButtonStyle())
                            .accessibilityIdentifier("race.week.\(week.index + 1)")
                            Divider()
                        }
                        if let final = weeks.last {
                            NavigationLink {
                                weekDetail(final.index)
                            } label: {
                                RaceDayRow(goal: goal, event: event, miles: miles)
                            }
                            .accessibilityIdentifier("race.event")
                            .buttonStyle(PressFeedbackButtonStyle())
                        } else {
                            RaceDayRow(goal: goal, event: event, miles: miles)
                        }
                    }
                    .padding(.horizontal, 14)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
                    Label("Future weeks can change after each check-in. Race day stays fixed until you edit the goal.",
                          systemImage: "waveform.path.ecg")
                        .font(.footnote).foregroundStyle(.secondary)
                    if editDays != nil, coach.training.schedule.goal != nil {
                        Text("Saving replaces upcoming automatic runs. Completed and trainer sessions stay in place.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
            } else {
                ContentUnavailableView("No race date", systemImage: "calendar",
                                       description: Text("Your weekly schedule is in My plan."))
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(editDays == nil ? "Full plan" : "Plan preview")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func weekDetail(_ index: Int) -> some View {
        RaceWeekDetail(coach: coach, draft: $draft, preview: editDays != nil, miles: miles,
                       originalMinutes: originalMinutes, index: index)
    }

    private func summary(_ goal: RunGoal, event: Date) -> some View {
        let days = Calendar.current.dateComponents([.day], from: Date().trainingDay, to: event.trainingDay).day ?? 0
        let countdown = days < 0 ? "Race date passed" : days == 0 ? "Race day" :
            days == 1 ? "Tomorrow" : days.isMultiple(of: 7) && days > 7 ? "\(days / 7) weeks to go" : "\(days) days to go"
        return VStack(alignment: .leading, spacing: 5) {
            Text(countdown.uppercased()).font(.caption.bold()).tracking(0.7).foregroundStyle(RunTheme.lime)
            Text(goal.raceTitle).font(.title.bold())
            Text(goal.title(miles) + " · " + event.formatted(date: .abbreviated, time: .omitted))
                .font(.subheadline.weight(.medium))
            if editDays != nil {
                Text(goal.aim.rawValue + (goal.targetSeconds.map { " · " + RunFormat.duration($0) } ?? ""))
                    .font(.footnote)
            }
        }
        .foregroundStyle(Color.white)
        .padding(.trailing, type >= .xxLarge ? 0 : 91)
        .padding(17).frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .trailing) {
            if type < .xxLarge {
                GoalCourseMark(ink: RunTheme.lime, ground: RunTheme.activeBackground).frame(width: 100)
            }
        }
        .background(RunTheme.activeBackground)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }

    private func weekLabel(_ week: RaceWeek) -> some View {
        let today = Date().trainingDay
        let active = week.start.trainingDay <= today && week.end.trainingDay >= today
        let stack = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return HStack(spacing: 11) {
            Text("\(week.index + 1)").font(.footnote.bold())
                .foregroundStyle(active ? Color.black : .primary)
                .padding(5).frame(minWidth: 33, minHeight: 33)
                .background(active ? RunTheme.lime : RunTheme.recovery.opacity(0.22), in: Circle())
                .accessibilityLabel("Week \(week.index + 1)")
            stack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(week.rangeText).font(.subheadline.bold())
                    Text(week.phase + " · " + week.runCount).font(.footnote).foregroundStyle(.secondary)
                }
                if !type.isAccessibilitySize { Spacer(minLength: 0) }
                if let duration = week.duration { Text(duration).font(.subheadline.weight(.semibold)).monospacedDigit() }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct RaceDayRow: View {
    let goal: RunGoal
    let event: Date
    let miles: Bool
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let stack = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        HStack(spacing: 11) {
            Image(systemName: "flag.checkered").font(.subheadline.bold())
                .frame(width: 33, height: 33).foregroundStyle(RunTheme.lime)
                .background(RunTheme.activeBackground, in: Circle()).accessibilityHidden(true)
            stack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Race day").font(.headline)
                    Text(event.formatted(.dateTime.weekday().month(.abbreviated).day().year()))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !type.isAccessibilitySize { Spacer() }
                Text(goal.title(miles)).font(.subheadline.bold())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading)
        .multilineTextAlignment(.leading).padding(.vertical, 4)
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

private struct RaceWeekDetail: View {
    @ObservedObject var coach: Coach
    @Binding var draft: TrainingSchedule
    let preview: Bool
    let miles: Bool
    let originalMinutes: [UUID: Int]
    @State var index: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @State private var selection: PlannedRun?

    private var schedule: TrainingSchedule { preview ? draft : coach.training.schedule }

    var body: some View {
        let weeks = schedule.raceWeeks
        ScrollView {
            if weeks.indices.contains(index) {
                let week = weeks[index]
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Button("Previous week", systemImage: "chevron.left") { index -= 1 }
                            .accessibilityIdentifier("race.previous").disabled(index == 0)
                        VStack(spacing: 5) {
                            Text(week.rangeText).font(.title2.bold())
                            Text(week.phase).font(.subheadline).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity)
                        Button("Next week", systemImage: "chevron.right") { index += 1 }
                            .accessibilityIdentifier("race.next").disabled(index + 1 >= weeks.count)
                    }
                    .buttonStyle(WeekArrowStyle()).labelStyle(.iconOnly)
                    let days = (0..<7).map { week.start.trainingDay.addingDays($0) }.filter { $0 <= week.end.trainingDay }
                    let missed = Set(schedule.missedDays.map(\.trainingDay))
                    let rests = days.filter { day in
                        !missed.contains(day) && !week.sessions.contains { $0.day.trainingDay == day }
                    }.count
                    let stack = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                    stack {
                        Text(week.runCount + (week.duration.map { " · " + $0 } ?? "")).font(.subheadline.bold())
                        if !type.isAccessibilitySize { Spacer() }
                        Text(rests == 1 ? "1 rest day" : "\(rests) rest days").font(.subheadline).foregroundStyle(.secondary)
                    }
                    VStack(spacing: 0) {
                        ForEach(days, id: \.self) { day in
                            if day != days.first { Divider() }
                            let runs = week.sessions.filter { $0.day.trainingDay == day }
                            if runs.isEmpty {
                                HStack {
                                    Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                                    Image(systemName: "circle.fill").font(.system(size: 6)).accessibilityHidden(true)
                                    Text(missed.contains(day) ? "Missed" : "Rest")
                                }.font(.subheadline).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .accessibilityElement(children: .combine)
                            }
                            ForEach(runs) { run in
                                session(run)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
                    if index + 1 == weeks.count, let goal = schedule.goal, let event = goal.event {
                        RaceDayRow(goal: goal, event: event, miles: miles).padding(.horizontal, 14)
                            .background(RunTheme.lime.opacity(0.18), in: RoundedRectangle(cornerRadius: 18))
                            .accessibilityIdentifier("race.finish")
                    }
                    if preview {
                        Text("Tap a planned run to shorten it. Other weeks stay the same.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(18)
            } else {
                ContentUnavailableView("Schedule updated", systemImage: "calendar")
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Week \(index + 1) of \(weeks.count)").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            RunAction(title: "See all weeks", icon: "calendar", identifier: "race.all") { dismiss() }
        }
        .sheet(item: $selection) { run in
            PreviewDuration(run: run, originalMinutes: originalMinutes[run.id] ?? run.minutes, schedule: $draft)
        }
    }

    @ViewBuilder private func session(_ run: PlannedRun) -> some View {
        if let record = run.record(in: coach.history) {
            Button { coach.selected = record } label: {
                VStack(alignment: .leading, spacing: 3) {
                    SessionLine(session: run, miles: miles, done: record.engine.completedAsPlanned)
                    if !record.engine.completedAsPlanned { Text("Ended early").font(.footnote) }
                }.padding(.vertical, 6)
            }
            .disabled(preview)
            .buttonStyle(PressFeedbackButtonStyle())
        } else if !preview {
            NavigationLink {
                SessionDetail(coach: coach, run: run)
            } label: {
                sessionLabel(run)
            }
            .buttonStyle(PressFeedbackButtonStyle())
            .accessibilityIdentifier("race.session")
        } else if run.pinned || run.skipped || run.day.trainingDay < Date().trainingDay {
            sessionLabel(run)
        } else {
            Button { selection = run } label: { sessionLabel(run) }
                .buttonStyle(PressFeedbackButtonStyle())
                .accessibilityIdentifier("race.adjust")
        }
    }

    private func sessionLabel(_ run: PlannedRun) -> some View {
        HStack(spacing: 8) {
            if run.skipped && schedule.missedDays.contains(where: { $0.trainingDay == run.day.trainingDay }) {
                Text(run.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())).font(.subheadline)
                Text("Missed").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            } else {
                SessionLine(session: run, miles: miles)
            }
            Spacer(minLength: 0)
            if !preview || (!run.pinned && !run.skipped) {
                Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption.bold())
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
    }
}

private struct WeekArrowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(width: 44, height: 44)
            .background(Color(.secondarySystemGroupedBackground), in: Circle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct PreviewDuration: View {
    let run: PlannedRun
    let originalMinutes: Int
    @Binding var schedule: TrainingSchedule
    @Environment(\.dismiss) private var dismiss
    @State private var minutes: Int

    init(run: PlannedRun, originalMinutes: Int, schedule: Binding<TrainingSchedule>) {
        self.run = run
        self.originalMinutes = originalMinutes
        _schedule = schedule
        _minutes = State(initialValue: run.minutes)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(run.plan.name).font(.title.bold())
                    Text(run.day.formatted(date: .long, time: .omitted)).foregroundStyle(.secondary)
                    Stepper("\(minutes) min", value: $minutes, in: 1...max(1, originalMinutes))
                        .font(.title3.bold()).trainingCard().accessibilityIdentifier("race.duration")
                    if originalMinutes > 1 {
                        let choices = Set([max(1, originalMinutes - 10), max(1, originalMinutes - 5), originalMinutes])
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 75))]) {
                            ForEach(choices.sorted(), id: \.self) { choice in
                                Button { minutes = choice } label: {
                                    GoalChoiceLabel(title: "\(choice)m", selected: minutes == choice)
                                }
                                .buttonStyle(PressFeedbackButtonStyle())
                                .accessibilityLabel("\(choice) minutes")
                                .accessibilityIdentifier("race.length.\(choice)")
                                .accessibilityAddTraits(minutes == choice ? .isSelected : [])
                            }
                        }
                    }
                    Text("Only this run changes. You can restore the original \(originalMinutes) minutes here before saving the plan.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Adjust run").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                RunAction(title: "Save \(minutes) min", icon: "checkmark", identifier: "race.saveDuration") {
                    guard let index = schedule.sessions.firstIndex(where: { $0.id == run.id }) else { return }
                    schedule.sessions[index] = run.resized(minutes: minutes)
                    dismiss()
                }.disabled(minutes == run.minutes)
            }
        }
        .presentationDetents([.medium, .large])
    }
}
