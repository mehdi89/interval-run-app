import SwiftUI
import UserNotifications

struct GoalBanner: View {
    let goal: RunGoal
    let schedule: TrainingSchedule
    let miles: Bool
    @Environment(\.dynamicTypeSize) private var size

    private var caption: String {
        if schedule.reached { return "Goal reached" }
        if schedule.paused { return "Plan paused" }
        guard let event = goal.event else { return "Goal locked · Week \(schedule.week)" }
        let days = Date().days(to: event)
        let kind: String
        switch goal.metres {
        case 42195...42200: kind = "Marathon"
        case 21097.5...21100: kind = "Half marathon"
        default: kind = "Race"
        }
        if days == 0 { return "\(kind) today" }
        if days < 0 { return "\(kind) · Date passed" }
        return "\(kind) · \(days) \(days == 1 ? "day" : "days") left"
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Label(caption, systemImage: "lock.fill")
                    .font(.caption.bold()).textCase(.uppercase).foregroundStyle(RunTheme.lime)
                Text(goal.title(miles)).font(.largeTitle.bold())
                if let date = goal.event {
                    Text(date.formatted(date: .abbreviated, time: .omitted)).font(.subheadline.weight(.medium))
                }
                Text(goal.aim.rawValue + (goal.targetSeconds.map { " · " + RunFormat.duration($0) } ?? ""))
                    .foregroundStyle(.white.opacity(0.88)).font(.subheadline)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 18).padding(.vertical, 15)
            .padding(.trailing, size.isAccessibilitySize ? 18 : 0)
            if !size.isAccessibilitySize {
                Color.clear.frame(width: size >= .xxLarge ? 72 : 96)
                    .overlay { GoalCourseMark(ink: RunTheme.lime, ground: RunTheme.activeBackground) }
                    .clipped().accessibilityHidden(true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(RunTheme.activeBackground, in: RoundedRectangle(cornerRadius: 23))
        .clipShape(RoundedRectangle(cornerRadius: 23))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Your goal changes only when you choose to edit it.")
        .accessibilityIdentifier("plan.goal")
    }
}

struct OutlookLink: View {
    @ObservedObject var coach: Coach
    let goal: RunGoal
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let forecast = coach.training.outlook(history: coach.history)
        NavigationLink {
            OutlookDetail(coach: coach)
        } label: {
            HStack(spacing: 12) {
                if !size.isAccessibilitySize {
                    Image(systemName: "waveform.path.ecg").font(.title3.weight(.medium))
                        .frame(width: 38, height: 38)
                        .background((forecast.title == "At risk" ? Color.orange : RunTheme.recovery).opacity(0.22), in: Circle())
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(goal.event == nil ? "Goal outlook" : "Race outlook").font(.caption).foregroundStyle(.secondary)
                    Text(forecast.title).font(.headline)
                    Text(forecast.reason).font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.footnote.bold()).accessibilityHidden(true)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 21))
        }
        .buttonStyle(PressFeedbackButtonStyle())
        .accessibilityIdentifier("plan.outlook")
    }
}

private struct OutlookDetail: View {
    @ObservedObject var coach: Coach
    @AppStorage("paceMiles") private var miles = false

    var body: some View {
        let forecast = coach.training.outlook(history: coach.history)
        let schedule = coach.training.schedule
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(forecast.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if let goal = schedule.goal {
                    Text(goal.title(miles) + (goal.event.map { " · " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""))
                        .font(.headline).foregroundStyle(.secondary)
                }
                Text(forecast.reason).font(.callout).trainingCard(RunTheme.recovery.opacity(0.15))
                if !forecast.checks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Distance checks").font(.headline)
                        Text("Recorded distance / target").font(.footnote).foregroundStyle(.secondary)
                        ForEach(forecast.checks) { check in
                            Divider()
                            LabeledContent(check.date.formatted(date: .abbreviated, time: .omitted)) {
                                Label(RunFormat.distanceNumber(check.actual, miles: miles) + " / " +
                                      RunFormat.distance(check.target, miles: miles),
                                      systemImage: check.actual >= check.target ? "checkmark.circle.fill" : "arrow.down.circle")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                    }.trainingCard()
                }
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("Completed in 4 weeks", value: "\(forecast.completed) of \(forecast.due) due")
                    LabeledContent("Missed dates", value: "\(schedule.missedDays.count)")
                    if let goal = schedule.goal { LabeledContent("Goal", value: goal.aim.rawValue) }
                    if !schedule.reached, let next = coach.training.milestone(in: coach.history) {
                        LabeledContent("Next milestone", value: RunFormat.distance(next, miles: miles))
                    }
                }
                .font(.subheadline.weight(.medium)).trainingCard()
                Text("Rescheduling a run earns no credit. Your outlook reflects completed runs and comfortable distances. It can’t predict your odds of finishing.")
                    .font(.footnote).foregroundStyle(.secondary)
                GoalProgress(coach: coach).trainingCard()
                NavigationLink {
                    AdviceView(coach: coach, topic: .goal)
                } label: {
                    Label("Review my goal", systemImage: "sparkles")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                        .foregroundStyle(.black).background(RunTheme.lime, in: Capsule())
                }
                .buttonStyle(PressFeedbackButtonStyle())
                if schedule.goal?.event != nil {
                    NavigationLink { RaceCalendar(coach: coach) } label: {
                        Text("View full plan").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            }.padding(18)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(schedule.goal?.event == nil ? "Goal outlook" : "Race outlook")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct NextSession: View {
    @ObservedObject var coach: Coach
    let run: PlannedRun
    @AppStorage("paceMiles") private var miles = false
    @State private var issue: String?
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var scheme

    private var today: Bool { Calendar.current.isDateInToday(run.day) }
    private var timing: String {
        let routine = coach.training.routine
        let weekday = today ? "Today" : run.day.formatted(.dateTime.weekday(.wide))
        let when = routine.reminders ? " · " + routine.start(on: run.day).formatted(date: .omitted, time: .shortened) : ""
        return weekday + " · " + run.day.formatted(.dateTime.month(.abbreviated).day()) + when
    }

    var body: some View {
        let routine = coach.training.routine
        let row = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        VStack(alignment: .leading, spacing: 10) {
            Text(timing).textCase(.uppercase).font(.caption.bold())
                .foregroundStyle(scheme == .dark ? RunTheme.recovery : Color(.systemIndigo))
            row {
                VStack(alignment: .leading, spacing: 1) {
                    if run.pinned {
                        Text(run.plan.name).font(.headline)
                        Text(RunFormat.summary(run.plan, miles: miles)).font(.subheadline)
                    } else {
                        Text("\(run.minutes) min").font(.title2.bold())
                        Text(run.plan.name).font(.subheadline.weight(.medium))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    guard coach.training.schedule.next(in: coach.history) == run else { return }
                    coach.start(run.plan)
                } label: {
                    Label("Start", systemImage: "play.fill")
                        .font(.headline).padding(.horizontal, 17).frame(minHeight: 44)
                        .foregroundStyle(.black).background(RunTheme.lime, in: Capsule())
                }
                .buttonStyle(PressFeedbackButtonStyle())
                .accessibilityIdentifier("plan.start")
            }
            if routine.reminders {
                SessionReminder(run: run, training: coach.training, history: coach.history)
            }
            row {
                NavigationLink {
                    SessionDetail(coach: coach, run: run)
                } label: {
                    Label("Adjust", systemImage: "pencil").sessionAction()
                }
                .accessibilityIdentifier("plan.session")
                if today && !run.pinned {
                    Button {
                        do {
                            var state = coach.training
                            try state.markMissed(run, history: coach.history)
                            if !coach.saveTraining(state) { issue = "Could not update the schedule." }
                        } catch { issue = error.localizedDescription }
                    } label: {
                        Text("I missed it").sessionAction()
                    }
                    .accessibilityIdentifier("plan.missed")
                } else {
                    NavigationLink {
                        RoutineView(coach: coach)
                    } label: {
                        Label("Routine", systemImage: "bell").sessionAction()
                    }
                }
            }
            .buttonStyle(PressFeedbackButtonStyle())
        }
        .trainingCard()
        .trainingError($issue)
    }
}

struct SessionReminder: View {
    let run: PlannedRun
    let training: TrainingState
    let history: [Record]
    @Environment(\.scenePhase) private var phase
    @State private var canNotify: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if canNotify == false {
                Label("Allow reminders in iPhone Settings", systemImage: "bell.slash")
            } else if canNotify == true, let reminder = training.reminders(history: history)
                .first(where: { $0.id == RunReminder.prefix + run.id.uuidString }) {
                Label("Reminder · " + reminder.fire.formatted(date: .abbreviated, time: .shortened), systemImage: "bell")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .task(id: phase) {
            if phase == .active {
                let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                canNotify = status == .authorized || status == .provisional || status == .ephemeral
            }
        }
    }
}

private extension View {
    func sessionAction() -> some View {
        font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
            .background(Color(.systemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct PlanWeek: View {
    @ObservedObject var coach: Coach
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let schedule = coach.training.schedule
        let start = schedule.weekStart
        let sessions = schedule.current
        let done = sessions.filter { $0.record(in: coach.history)?.engine.completedAsPlanned == true }.count
        let next = schedule.next(in: coach.history)
        let remaining = sessions.filter { !$0.skipped && $0.day >= Date().trainingDay && $0.record(in: coach.history) == nil }
        let row = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        VStack(alignment: .leading, spacing: 6) {
            row {
                Text(start <= Date().trainingDay && Date().trainingDay < start.addingDays(7) ? "This week" : "Week \(schedule.week)")
                    .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                if schedule.goal?.event != nil {
                    NavigationLink {
                        RaceCalendar(coach: coach)
                    } label: {
                        HStack(spacing: 6) {
                            Text("Full plan")
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }
                        .font(.subheadline.bold()).frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("plan.calendar")
                }
            }
            if !size.isAccessibilitySize {
                HStack(spacing: 4) {
                    ForEach(0..<7, id: \.self) { i in
                        let date = start.addingDays(i)
                        let sameDay = sessions.filter { $0.day.trainingDay == date }
                        let run = sameDay.first(where: { !$0.skipped }) ?? sameDay.first
                        let record = run?.record(in: coach.history)
                        let missed = schedule.missedDays.contains(where: { $0.trainingDay == date })
                        let race = date == schedule.goal?.event?.trainingDay
                        PlanDay(date: date, race: race, active: run != nil && run == next,
                                scheduled: run != nil, completed: record?.engine.completedAsPlanned == true,
                                interrupted: record?.engine.completedAsPlanned == false, missed: missed, skipped: run?.skipped == true)
                    }
                }
            }
            let total = sessions.filter { !$0.skipped }.reduce(0) { $0 + $1.minutes }
            let minutes = sessions.allSatisfy { !$0.pinned } && total > 0 ? " · \(total) min planned" : ""
            Text("\(done) of \(sessions.count) done · \(remaining.count) left" + minutes)
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
        }
    }
}

private struct PlanDay: View {
    let date: Date
    let race: Bool
    let active: Bool
    let scheduled: Bool
    let completed: Bool
    let interrupted: Bool
    let missed: Bool
    let skipped: Bool
    private var fill: Color {
        if completed { return RunTheme.completed.opacity(0.2) }
        if active { return RunTheme.lime }
        if missed || interrupted { return .orange.opacity(0.2) }
        if scheduled && !skipped { return RunTheme.recovery.opacity(0.2) }
        return Color(.secondarySystemGroupedBackground)
    }

    private var title: String {
        if completed { return "Completed" }
        if interrupted { return "Ended early" }
        if race { return "Race day" }
        if active { return "Next run" }
        if missed { return "Missed" }
        if skipped { return "Skipped" }
        return scheduled ? "Planned" : "Rest"
    }

    private var symbol: String {
        if completed { return "checkmark" }
        if interrupted { return "stop.fill" }
        if race { return "flag.checkered" }
        if active { return "play.fill" }
        if missed || skipped { return "minus" }
        return scheduled ? "circle.fill" : "circle"
    }

    var body: some View {
        VStack(spacing: 4) {
            Text(date.formatted(.dateTime.weekday(.abbreviated)))
                .font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.72)
            Text(date.formatted(.dateTime.day())).font(.body.bold()).monospacedDigit()
            Image(systemName: symbol).font(.system(size: scheduled || race || missed ? 9 : 6, weight: .bold))
                .frame(height: 10)
        }
        .foregroundStyle(active ? Color.black : Color.primary)
        .frame(maxWidth: .infinity).padding(.vertical, 7)
        .background(fill, in: RoundedRectangle(cornerRadius: 13))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityValue(title)
    }
}
