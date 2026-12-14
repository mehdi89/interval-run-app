import RunCore
import SwiftUI
import UniformTypeIdentifiers

private struct CSVTransfer: Transferable {
    let records: [Record]
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { ActivityFiles.csv($0.records) }
            .suggestedFileName("Interval Run splits.csv")
    }
}

struct DataHub: View {
    @ObservedObject var coach: Coach
    @AppStorage("paceMiles") private var miles = false
    @AppStorage("lastLocalBackup") private var lastBackup = 0.0
    private var runs: [Record] { coach.history.filter { !$0.isSimulated && $0.engine.finished } }

    var body: some View {
        List {
            Section {
                Label("Training library", systemImage: "lock.shield").font(.title2.bold())
                LabeledContent("Saved runs", value: "\(runs.count)")
                LabeledContent("Custom workouts", value: "\(coach.saved.count)")
                LabeledContent("Training plans", value: "\(coach.training.library.count)")
                if let goal = coach.training.schedule.goal { LabeledContent("Goal", value: goal.title(miles)) }
                LabeledContent("Last backup created", value: lastBackup == 0 ? "Never" :
                    Date(timeIntervalSince1970: lastBackup).formatted(date: .abbreviated, time: .shortened))
                NavigationLink { BackupView(coach: coach) } label: {
                    Label("Create backup", systemImage: "lock").font(.headline).frame(minHeight: 44)
                }.accessibilityIdentifier("data.backup")
            } footer: {
                Text("Save a private copy before changing phones. No account or automatic cloud backup.")
            }
            Section {
                ImportButton(coach: coach, title: "Restore or import from file")
            } footer: { Text("Review backups, trainer JSON, CSV or TCX before merging.") }
            Section {
                NavigationLink { TrainingLibraryView(coach: coach) } label: {
                    Label("Share a workout or plan", systemImage: "calendar")
                }
                if !runs.isEmpty {
                    ShareLink(item: CSVTransfer(records: runs), preview: SharePreview("Interval Run splits")) {
                        Label("Export all runs · CSV", systemImage: "tablecells")
                    }
                }
                if runs.contains(where: \.canExport) {
                    NavigationLink("Export activity · TCX") {
                        List(runs.filter(\.canExport)) { run in
                            ShareLink(item: RunExport(record: run), preview: SharePreview("Run activity")) {
                                VStack(alignment: .leading) {
                                    Text(run.engine.plan.name).font(.headline)
                                    Text(run.date.formatted() + " · " + RunFormat.distance(run.engine.meters, miles: miles)).font(.caption)
                                }
                            }
                        }.navigationTitle("Choose a run")
                    }
                }
            } header: { Text("For other apps") } footer: {
                Text("CSV contains run dates, lap stages, seconds and metres. TCX includes lap times, pauses, distance and recorded calories. These files are unencrypted. No routes or pulse samples.")
            }
        }.navigationTitle("Backup & restore").navigationBarTitleDisplayMode(.inline)
    }
}

private struct BackupView: View {
    @ObservedObject var coach: Coach
    @AppStorage("lastLocalBackup") private var lastBackup = 0.0
    @State private var pass = ""
    @State private var confirmation = ""
    @State private var busy = false
    @State private var issue: String?
    @State private var saved: String?

    var body: some View {
        Form {
            if let saved {
                Section("Backup saved") {
                    Label(saved, systemImage: "checkmark.circle.fill")
                    Text("Find it in Files → On My iPhone → Interval Run → Interval Run backups. Move a copy to external storage or AirDrop it to another device before removing this app. Keep it out of iCloud.")
                }
            } else {
                Section("Included") {
                    LabeledContent("Runs & splits", value: String(coach.history.filter { !$0.isSimulated }.count))
                    LabeledContent("Custom workouts", value: String(coach.saved.count))
                    Text("Plans, check-ins, progress, units, appearance and coaching preferences")
                }
                Section {
                    SecureField("New passphrase", text: $pass).textContentType(.newPassword)
                        .accessibilityIdentifier("backup.pass")
                    SecureField("Repeat passphrase", text: $confirmation).textContentType(.newPassword)
                        .accessibilityIdentifier("backup.confirm")
                } header: { Text("Protect your copy") } footer: {
                    Text("At least 12 characters. Store this passphrase separately. It can’t be recovered. The backup stays in Files on this iPhone.")
                }
                Section("Excluded") {
                    Text("Passwords, connected accounts, permissions, routes, raw heart and energy samples, and simulated runs.")
                }
            }
        }
        .navigationTitle("Create backup")
        .safeAreaInset(edge: .bottom) {
            if saved == nil {
                RunAction(title: busy ? "Encrypting…" : "Save encrypted backup", icon: "lock.fill", identifier: "backup.save") {
                    guard pass == confirmation else { issue = "The passphrases don’t match."; return }
                    let snapshot = RunnerLibrary(coach)
                    let phrase = pass
                    busy = true
                    Task {
                        defer { busy = false; pass = ""; confirmation = "" }
                        do {
                            saved = try await Task.detached(priority: .userInitiated) {
                                let data = try BackupCodec.seal(snapshot, password: phrase)
                                return try BackupCodec.saveLocal(data)
                            }.value
                            lastBackup = Date().timeIntervalSince1970
                        } catch { issue = error.localizedDescription }
                    }
                }.disabled(pass.count < 12 || confirmation.isEmpty || busy)
            }
        }.trainingError($issue)
    }
}

struct RestoreView: View {
    @ObservedObject var coach: Coach
    var encrypted: Data? = nil
    var activities: [Record] = []
    var format = "Backup"
    @State private var password = ""
    @State private var preview: LibraryMerge?
    @State private var busy = false
    @State private var issue: String?
    @State private var preferences = false
    @State private var usePlan = false
    @State private var both = false
    @State private var committed: RunnerLibrary?
    @State private var undone = false

    var body: some View {
        Form {
            if undone {
                Label("Original library restored", systemImage: "checkmark.circle")
            } else if let preview {
                Section(committed == nil ? "Review the merge" : "Merged on this iPhone") {
                    LabeledContent("New runs", value: String(preview.additions.count))
                    LabeledContent("Runs skipped", value: String(preview.incoming.runs.count - preview.additions.count))
                    if encrypted != nil {
                        if preview.reassigned > 0 {
                            Text("\(preview.reassigned) run IDs overlap. Different runs and their check-ins stay separate.")
                        }
                        LabeledContent("New custom workouts", value: String(preview.workouts.count))
                        LabeledContent("Saved plans in backup", value: String(preview.incoming.training.library.count))
                    } else {
                        Text(format == "TCX" ?
                             "Lap totals and track breaks only. TCX active laps appear as hard, resting laps as easy. Original stage types, routes, pulse, calories and targets aren’t imported." :
                             "Includes dates, lap stages, times and distances. No routes, targets, pause events or heart data.")
                        ForEach(preview.additions.prefix(12)) { run in
                            LabeledContent(run.date.formatted(), value: RunFormat.clock(run.engine.elapsed))
                        }
                    }
                }
                if committed == nil && encrypted != nil {
                    if !preview.conflicts.isEmpty {
                        Section("Different versions") {
                            ForEach(preview.conflicts) { plan in Text(plan.name) }
                            Picker("Conflicts", selection: $both) {
                                Text("Keep mine").tag(false)
                                Text("Keep both").tag(true)
                            }.pickerStyle(.segmented)
                        }
                    }
                    Section {
                        if preview.incoming.training.schedule.goal != nil || !preview.incoming.training.schedule.sessions.isEmpty {
                            Toggle("Use backup schedule", isOn: $usePlan)
                            Text("Replaces your current goal and calendar. Past runs stay intact.").font(.footnote)
                        }
                        Toggle("Restore preferences", isOn: $preferences)
                        let p = preview.incoming.settings
                        Text("\(p.miles ? "Miles" : "Kilometres") · \(p.appearance) · Voice \(p.voice ? "on" : "off") · Tones \(p.tones ? "on" : "off") · Haptics \(p.haptics ? "on" : "off")").font(.footnote)
                    }
                }
                Section {
                    Text("Imported runs stay local. No Apple Health writes or automatic Strava uploads.")
                    if let committed {
                        Button("Undo merge", role: .destructive) {
                            do {
                                try coach.commit(preview.original, replacing: committed, undo: true)
                                undone = true
                            } catch { issue = error.localizedDescription }
                        }
                        Text("Undo is available until you close this screen or change your library.").font(.footnote)
                    }
                }
            } else if encrypted != nil {
                Section("Unlock this backup") {
                    SecureField("Passphrase", text: $password)
                    Button(busy ? "Unlocking…" : "Preview restore", action: unlock).disabled(password.isEmpty || busy)
                }
            }
        }
        .navigationTitle(format + " import")
        .safeAreaInset(edge: .bottom) {
            if let preview, committed == nil, !undone {
                RunAction(title: "Merge into library", icon: "square.and.arrow.down") {
                    do {
                        let result = preview.result(keepBoth: both, preferences: preferences, schedule: usePlan)
                        try coach.commit(result, replacing: preview.original)
                        committed = RunnerLibrary(coach)
                    } catch { issue = error.localizedDescription }
                }
            }
        }
        .onAppear {
            if encrypted == nil && preview == nil {
                let current = RunnerLibrary(coach)
                var incoming = current
                incoming.runs = activities
                incoming.plans = []
                incoming.training = TrainingState()
                preview = LibraryMerge(current, incoming, activitiesOnly: true)
            }
        }
        .trainingError($issue)
    }

    private func unlock() {
        guard let encrypted else { return }
        let phrase = password
        busy = true
        Task {
            defer { busy = false; password = "" }
            do {
                let incoming = try await Task.detached(priority: .userInitiated) {
                    try BackupCodec.open(encrypted, password: phrase)
                }.value
                let current = RunnerLibrary(coach)
                usePlan = current.training.schedule.goal == nil && current.training.schedule.sessions.isEmpty
                preview = LibraryMerge(current, incoming)
            } catch { issue = error.localizedDescription }
        }
    }
}
