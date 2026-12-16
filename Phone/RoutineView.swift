import SwiftUI
import UserNotifications

struct RoutineView: View {
    @ObservedObject var coach: Coach
    @State private var draft: TrainingRoutine
    @State private var saving = false
    @State private var denied = false
    @State private var queued: Int?
    @State private var issue: String?
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var size

    init(coach: Coach) {
        self.coach = coach
        _draft = State(initialValue: coach.training.routine)
    }

    private var schedule: TrainingSchedule { coach.training.schedule }
    private var usual: Set<Int> { schedule.goal?.days ?? [] }
    private var alternatives: [Int] { (1...7).filter { !usual.contains($0) } }
    private var preview: RunReminder? {
        var state = coach.training
        state.routine = draft
        return state.reminders(history: coach.history).first
    }
    private var time: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: draft.hour, minute: draft.minute, second: 0, of: .now) ?? .now
        } set: { selected in
            draft.hour = Calendar.current.component(.hour, from: selected)
            draft.minute = Calendar.current.component(.minute, from: selected)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Stay on schedule").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                VStack(spacing: 10) {
                    Toggle("Run reminders", isOn: $draft.reminders)
                        .accessibilityIdentifier("routine.reminders")
                    if draft.reminders {
                        Divider()
                        DatePicker("Run time", selection: time, displayedComponents: .hourAndMinute)
                            .accessibilityIdentifier("routine.time")
                    }
                    if let queued, draft == coach.training.routine, !denied {
                        Text(queued == 0 ? "No reminders scheduled" :
                                (queued == 1 ? "1 reminder scheduled" : "\(queued) reminders scheduled"))
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("routine.queue")
                    }
                }
                .font(.headline).trainingCard()
                if draft.reminders {
                    reminderOptions
                }
                if schedule.goal != nil {
                    Toggle("Auto-adjust missed runs", isOn: $draft.automatic)
                        .font(.headline).trainingCard()
                        .accessibilityIdentifier("routine.automatic")
                    backupDays
                } else {
                    Text("Set a running goal to turn on automatic adjustments. Trainer sessions stay on the days you choose.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .disabled(saving)
            .padding(18)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Routine").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            RunAction(title: saving ? "Saving…" : "Save routine", icon: "checkmark", identifier: "routine.save") {
                saving = true
                Task { await save() }
            }
            .disabled(saving)
        }
        .tint(.green)
        .task(id: phase) {
            if phase == .active {
                let status = await UNUserNotificationCenter.current().notificationSettings()
                denied = status.authorizationStatus == .denied
                queued = await TrainingReminders.scheduledCount()
            }
        }
        .trainingError($issue)
    }

    @ViewBuilder private var reminderOptions: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Remind me").font(.headline)
            let row = size.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
            row {
                ForEach([0, 15, 30], id: \.self) { lead in
                    choice(lead == 0 ? "At start" : "\(lead) min before", selected: draft.lead == lead) {
                        draft.lead = lead
                    }.accessibilityIdentifier("routine.lead.\(lead)")
                }
            }
        }
        if denied {
            VStack(alignment: .leading, spacing: 8) {
                Text("Notifications are off in iPhone Settings. Allow them to get run reminders.")
                    .font(.callout)
                Button("Open Settings", systemImage: "gearshape") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }.frame(minHeight: 44)
            }
            .trainingCard(RunTheme.warmup.opacity(0.14))
        } else if let preview {
            TrainingNote(title: "Next reminder · " + preview.fire.formatted(date: .abbreviated, time: .shortened),
                         detail: preview.request().content.body)
        } else {
            Text(schedule.paused ? "Reminders pause with your plan." : "No future reminders are due right now.")
                .font(.callout).foregroundStyle(.secondary)
        }
        if !denied {
            Text("If needed, iPhone will ask for permission when you save.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var backupDays: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Backup days").font(.headline)
            Text("Usual days · " + usual.sorted().map { weekday($0) }.joined(separator: ", "))
                .font(.subheadline).foregroundStyle(.secondary)
            if alternatives.isEmpty {
                Text("All seven days are already available.").font(.subheadline)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 126 : 62))], spacing: 8) {
                    ForEach(alternatives, id: \.self) { index in
                        choice(weekday(index), selected: draft.backups.contains(index)) {
                            if draft.backups.contains(index) { draft.backups.remove(index) }
                            else { draft.backups.insert(index) }
                        }
                        .accessibilityLabel(weekday(index, full: true))
                        .accessibilityIdentifier("routine.backup.\(index)")
                    }
                }
            }
            Label(draft.automatic
                  ? "When you mark a run missed or reopen the app after a missed day, we can move runs within that week. Only your usual and backup days are used. Runs that won’t fit around rest days are skipped."
                  : "You choose when to move a run. Your selected backup days stay saved.",
                  systemImage: "calendar")
                .font(.footnote).foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            Label("Your goal and trainer sessions stay fixed.", systemImage: "lock.fill")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func weekday(_ index: Int, full: Bool = false) -> String {
        let symbols = full ? Calendar.current.weekdaySymbols : Calendar.current.shortWeekdaySymbols
        return symbols[index % 7]
    }

    private func choice(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).font(.subheadline.weight(selected ? .bold : .medium))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? Color(.systemBackground) : .primary)
                .background(selected ? Color.primary : Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(PressFeedbackButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func save() async {
        defer { saving = false }
        do {
            if draft.reminders {
                guard try await TrainingReminders.requestPermission() else {
                    denied = true
                    issue = "To save reminders, allow notifications in Settings. You can also turn off reminders and save the rest of your routine."
                    return
                }
            }
            var state = coach.training
            draft.backups.subtract(usual)
            state.routine = draft
            guard coach.saveTraining(state) else {
                issue = "Could not save this routine."
                return
            }
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
