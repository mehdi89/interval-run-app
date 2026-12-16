import Foundation
import UserNotifications

struct RunReminder: Equatable, Sendable, Identifiable {
    let id: String
    let fire: Date
    let start: Date
    let minutes: Int
    static let prefix = "intervalrun.training."

    func request() -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Time for your run"
        let time = start.formatted(date: .omitted, time: .shortened)
        content.body = minutes > 0 ? "Your \(minutes)-minute run is planned for \(time)." : "Your run is planned for \(time)."
        content.sound = .default
        let date = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: false)
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }
}

extension TrainingState {
    func reminders(history: [Record], now: Date = .now, excluding live: UUID? = nil) -> [RunReminder] {
        let settings = routine
        guard settings.valid, settings.reminders else { return [] }
        let latest = history.first { $0.eligibleForTraining && $0.date <= now }
        guard latest.flatMap({ checkins[$0.id] }) != .pain else { return [] }
        let entries = schedule.pending(in: history, now: now).lazy.compactMap { run -> RunReminder? in
            let fire = settings.reminder(for: run.day)
            guard run.id != live, fire > now else { return nil }
            return RunReminder(id: RunReminder.prefix + run.id.uuidString, fire: fire,
                               start: settings.start(on: run.day), minutes: run.minutes)
        }
        return Array(entries.prefix(48))
    }
}

@MainActor
enum TrainingReminders {
    private static var refresh: Task<Void, Never>?

    static func scheduledCount() async -> Int {
        await refresh?.value
        return await UNUserNotificationCenter.current().pendingNotificationRequests()
            .filter { $0.identifier.hasPrefix(RunReminder.prefix) }.count
    }

    static func requestPermission() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    // Serialize writes. A completion arriving during an update must win over older work.
    static func sync(_ coach: Coach) {
        let previous = refresh
        previous?.cancel()
        refresh = Task { [weak coach] in
            await previous?.value
            guard let coach, !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            let entries = coach.training.reminders(history: coach.history, excluding: coach.engine?.plan.id)
            let old = await center.pendingNotificationRequests().map(\.identifier)
                .filter { $0.hasPrefix(RunReminder.prefix) }
            guard !Task.isCancelled else { return }
            let wanted = Set(entries.map(\.id))
            let obsolete = old.filter { !wanted.contains($0) }
            if !obsolete.isEmpty { center.removePendingNotificationRequests(withIdentifiers: obsolete) }
            guard !entries.isEmpty else { return }
            let auth = await center.notificationSettings().authorizationStatus
            guard auth == .authorized || auth == .provisional || auth == .ephemeral else { return }
            for entry in entries {
                guard !Task.isCancelled else { return }
                do {
                    try await center.add(entry.request())
                } catch {
                    if !Task.isCancelled { coach.error = "Some run reminders couldn’t be saved. Check your notification settings." }
                    return
                }
            }
        }
    }
}

extension Coach {
    func refreshTraining(now: Date = .now) {
        if engine == nil && !starting && countdown == nil && !busy {
            var updated = training
            if updated.reconcile(history: history, now: now) { _ = saveTraining(updated) }
        }
        TrainingReminders.sync(self)
    }
}
