import SwiftUI
import UniformTypeIdentifiers
import RunCore

struct InboxFile: Identifiable, Sendable {
    enum Content: Sendable {
        case training(TrainingFile)
        case backup(Data)
        case activities([Record], String)
    }
    let id = UUID()
    let content: Content

    static func read(_ url: URL) async throws -> InboxFile {
        try await Task.detached(priority: .userInitiated) {
            guard url.isFileURL else { throw TrainingIssue("Select a file in Files.") }
            let security = url.startAccessingSecurityScopedResource()
            defer { if security { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.lowercased()
            let limit = ext == "intervalbackup" ? BackupCodec.maxSize : ext == "json" ? 1_000_000 : 16_000_000
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw TrainingIssue("Choose a regular file.") }
            guard (values.fileSize ?? 0) <= limit else { throw TrainingFile.Failure.tooLarge }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let bytes = try file.read(upToCount: limit + 1), !bytes.isEmpty else { throw TrainingIssue("This file is empty.") }
            guard bytes.count <= limit else { throw TrainingFile.Failure.tooLarge }
            switch ext {
            case "intervalbackup": return InboxFile(content: .backup(bytes))
            case "csv": return InboxFile(content: .activities(try ActivityFiles.readCSV(bytes), "CSV"))
            case "tcx": return InboxFile(content: .activities(try ActivityFiles.readTCX(bytes), "TCX"))
            case "json":
                let training = try TrainingFile.parse(bytes)
                guard training.base == nil && (training.kind == .workout || training.kind == .plan) else {
                    throw TrainingIssue("Import replies through Ask ChatGPT with the original request.")
                }
                return InboxFile(content: .training(training))
            default: throw TrainingIssue("Choose a training JSON, intervalbackup, CSV or TCX file.")
            }
        }.value
    }
}

struct ImportButton: View {
    @ObservedObject var coach: Coach
    let title: String
    @State private var choosing = false
    @State private var file: InboxFile?
    @State private var issue: String?
    @State private var loading = false
    var body: some View {
        Button(loading ? "Reading file…" : title, systemImage: "square.and.arrow.down") { choosing = true }
            .frame(minHeight: 44).disabled(loading)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
                loading = true
                Task {
                    defer { loading = false }
                    do { file = try await InboxFile.read(result.get()) }
                    catch { issue = error.localizedDescription }
                }
            }
            .sheet(item: $file) { incoming in
                NavigationStack {
                    FileReview(coach: coach, file: incoming)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { file = nil } } }
                }
            }.trainingError($issue)
    }
}

struct FileReview: View {
    @ObservedObject var coach: Coach
    let file: InboxFile
    var body: some View {
        switch file.content {
        case .training(let template): TemplateReview(coach: coach, file: template)
        case .backup(let bytes): RestoreView(coach: coach, encrypted: bytes)
        case .activities(let activities, let format): RestoreView(coach: coach, activities: activities, format: format)
        }
    }
}

struct TrainingLibraryView: View {
    @ObservedObject var coach: Coach
    var body: some View {
        List {
            Section {
                ImportButton(coach: coach, title: "Import from Files")
                NavigationLink { PlanBuilder(coach: coach) } label: { Label("Build a plan", systemImage: "calendar.badge.plus") }
                    .accessibilityIdentifier("files.build")
            } footer: {
                Text("Create a schedule from your workouts or open a trainer’s JSON. Your runs and preferences stay private.")
            }
            if !coach.training.library.isEmpty {
                Section("My plans") {
                    ForEach(Array(coach.training.library.enumerated()), id: \.offset) { _, file in
                        NavigationLink { TemplateReview(coach: coach, file: file) } label: {
                            Label(file.title, systemImage: "calendar")
                        }
                    }.onDelete { offsets in
                        var state = coach.training
                        state.library.remove(atOffsets: offsets)
                        coach.saveTraining(state)
                    }
                }
            }
            Section("Share a workout") {
                ForEach(coach.saved + Plan.presets) { plan in
                    NavigationLink {
                        TemplateReview(coach: coach, file: .init(kind: .workout, title: plan.name,
                                                              workouts: [.init(plan, id: "w1")]))
                    } label: { Label(plan.name, systemImage: "figure.run") }
                }
            }
        }.navigationTitle("Training files")
    }
}

private struct PlanBuilder: View {
    @ObservedObject var coach: Coach
    @State private var name = ""
    @State private var author = ""
    @State private var audience = ""
    @State private var equipment = ""
    @State private var notes = ""
    @State private var week = 1
    @State private var day = 1
    @State private var selected = Plan.presets[0].id
    @State private var lines: [Int: Plan] = [:]
    @State private var result: InboxFile?
    @State private var issue: String?
    private var options: [Plan] { coach.saved + Plan.presets }
    private var slot: Int { (week - 1) * 7 + day - 1 }

    var body: some View {
        Form {
            Section("About your plan") {
                TextField("Plan name", text: $name).accessibilityIdentifier("builder.title")
                TextField("Author (optional, shared)", text: $author)
                TextField("Who it’s for (optional, shared)", text: $audience)
                TextField("Equipment (optional, shared)", text: $equipment)
                TextField("Coaching notes (optional, shared)", text: $notes, axis: .vertical)
            }
            Section {
                Stepper("Week \(week)", value: $week, in: 1...52)
                Picker("Day", selection: $day) {
                    ForEach(1...7, id: \.self) { d in Text(Calendar.current.weekdaySymbols[d % 7]).tag(d) }
                }
                Picker("Workout", selection: $selected) {
                    ForEach(options) { plan in Text(plan.name).tag(plan.id) }
                }
                Button(lines[slot] == nil ? "Add workout" : "Replace this day") {
                    lines[slot] = options.first { $0.id == selected }
                }.accessibilityIdentifier("builder.add")
                if week < 52 && lines.keys.contains(where: { $0 / 7 == week - 1 }) {
                    Button("Duplicate into week \(week + 1)") {
                        for key in lines.keys.sorted() where key / 7 == week - 1 { lines[key + 7] = lines[key] }
                        week += 1
                    }.disabled(lines.keys.contains(where: { $0 / 7 == week }))
                }
            } header: { Text("Schedule") } footer: { Text("Use relative weeks. Each runner chooses their own start date.") }
            Section("Your sessions") {
                ForEach(lines.keys.sorted(), id: \.self) { key in
                    VStack(alignment: .leading) {
                        Text("Week \(key / 7 + 1) · " + Calendar.current.weekdaySymbols[(key + 1) % 7]).font(.caption)
                        Text(lines[key]?.name ?? "")
                    }
                }.onDelete { indices in
                    let keys = lines.keys.sorted()
                    for i in indices { lines.removeValue(forKey: keys[i]) }
                }
            }
        }
        .navigationTitle("Build a plan")
        .safeAreaInset(edge: .bottom) {
            RunAction(title: "Preview plan", icon: "doc.text", identifier: "builder.preview") {
                do {
                    var workouts = [TrainingFile.Workout]()
                    var slots = [TrainingFile.Slot]()
                    var refs = [UUID: String]()
                    for key in lines.keys.sorted() {
                        guard let plan = lines[key] else { continue }
                        let ref = refs[plan.id] ?? "w\(refs.count + 1)"
                        if refs[plan.id] == nil { workouts.append(.init(plan, id: ref)) }
                        refs[plan.id] = ref
                        slots.append(.init(week: key / 7 + 1, day: key % 7 + 1, workout: ref))
                    }
                    var file = TrainingFile(kind: .plan, title: name, workouts: workouts, schedule: slots)
                    func optional(_ input: String) -> String? {
                        input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : input
                    }
                    file.author = optional(author)
                    file.audience = optional(audience)
                    file.equipment = optional(equipment)
                    file.notes = optional(notes)
                    try file.validate()
                    result = InboxFile(content: .training(file))
                } catch { issue = error.localizedDescription }
            }.disabled(lines.isEmpty || name.isEmpty)
        }
        .sheet(item: $result) { value in
            NavigationStack {
                FileReview(coach: coach, file: value).toolbar { Button("Done") { result = nil } }
            }
        }.trainingError($issue)
    }
}

private struct TemplateTransfer: Transferable {
    let file: TrainingFile
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { try $0.file.data() }
            .suggestedFileName("Interval Run training.json")
    }
}

private struct TemplateReview: View {
    @ObservedObject var coach: Coach
    let file: TrainingFile
    @AppStorage("paceMiles") private var miles = false
    @State private var start = Date().trainingDay.addingDays(8 - Date().weekdayIndex)
    @State private var schedule = false
    @State private var result: String?
    @State private var issue: String?

    private var day: Date { file.kind == .workout ? start.trainingDay : start.trainingDay.addingDays(1 - start.weekdayIndex) }
    private var validationError: String? {
        do { _ = try file.data(); return nil }
        catch { return error.localizedDescription }
    }
    private var conflict: String? {
        guard schedule else { return nil }
        let days = file.schedule?.map { day.addingDays(7 * ($0.week - 1) + $0.day - 1) } ?? [day]
        for date in days {
            let plan = coach.training.schedule
            if date < Date().trainingDay || !plan.canPlace(date) || plan.goal?.days.contains(date.weekdayIndex) == false {
                return date.formatted(date: .abbreviated, time: .omitted) + " is past, occupied or a rest day. Pick a different start or save a copy only."
            }
        }
        return nil
    }

    var body: some View {
        if let validationError {
            ContentUnavailableView("Review workout details", systemImage: "doc.badge.ellipsis",
                                   description: Text(validationError))
        } else {
            preview
        }
    }

    private var preview: some View {
        List {
            Section {
                Text(file.title).font(.title.bold())
                if let author = file.author { Text("By \(author) · Unverified author").font(.footnote) }
                if let audience = file.audience { LabeledContent("For", value: audience) }
                if let equipment = file.equipment { LabeledContent("Equipment", value: equipment) }
                if let notes = file.notes { Text(verbatim: notes) }
            } header: { Text("Training JSON · v1") }
            ForEach(file.workouts ?? [], id: \.id) { workout in
                if let plan = try? workout.makePlan() {
                    Section {
                        Text(plan.name).font(.headline)
                        Text(RunFormat.summary(plan, miles: miles)).font(.subheadline)
                        let steps = plan.previewSteps(limit: 48)
                        HStack(alignment: .bottom, spacing: 3) {
                            ForEach(steps.indices, id: \.self) { i in
                                RoundedRectangle(cornerRadius: 4).fill(RunTheme.color(for: steps[i].stage))
                                    .frame(height: steps[i].stage == .hard ? 56 : 29)
                            }
                        }.accessibilityHidden(true)
                        DisclosureGroup("View intervals") {
                            ForEach(steps.indices, id: \.self) { i in
                                LabeledContent(steps[i].stage.title, value: RunFormat.goal(steps[i].trigger, miles: miles))
                            }
                            if steps.count >= 48 { Text("First 48 steps. See JSON for the entire workout.") }
                        }
                    }
                }
            }
            if let slots = file.schedule {
                Section("Schedule") {
                    ForEach(Array(slots.enumerated()), id: \.offset) { _, slot in
                        LabeledContent("Week \(slot.week) · " + Calendar.current.shortWeekdaySymbols[slot.day % 7],
                                       value: file.workouts?.first { $0.id == slot.workout }?.name ?? "")
                    }
                }
            }
            Section {
                if let result { Label(result, systemImage: "checkmark.circle") }
                else {
                    Toggle("Add to my schedule", isOn: $schedule)
                    if schedule {
                        DatePicker(file.kind == .workout ? "Run day" : "First week", selection: $start,
                                   in: Date().trainingDay..., displayedComponents: .date)
                        if let conflict { Text(conflict).font(.subheadline).foregroundStyle(.orange) }
                    }
                }
            } footer: { Text("Saving alone leaves your calendar unchanged. Existing workouts are kept.") }
            Section {
                ShareLink(item: TemplateTransfer(file: file), preview: SharePreview(file.title)) {
                    Label("Share training file", systemImage: "square.and.arrow.up")
                }
                DisclosureGroup("Inspect JSON") {
                    if let bytes = try? file.data() {
                        Text(verbatim: String(decoding: bytes, as: UTF8.self)).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            } footer: { Text("Shares the workout instructions and all details entered above. No run history, personal goal, dates or settings.") }
        }
        .navigationTitle("Training file").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if result == nil {
                RunAction(title: schedule ? "Save & schedule" : "Save a copy", icon: "square.and.arrow.down", identifier: "files.save") {
                    do {
                        let original = RunnerLibrary(coach)
                        var updated = original
                        try updated.training.importTemplate(file, into: &updated.plans, start: schedule ? day : nil)
                        try coach.commit(updated, replacing: original)
                        result = schedule ? "Saved and scheduled" : "Saved to My Workouts"
                    } catch { issue = error.localizedDescription }
                }.disabled(conflict != nil)
            } else {
                Label(result ?? "", systemImage: "checkmark.circle.fill").font(.headline).padding()
                    .frame(maxWidth: .infinity).background(.bar).accessibilityIdentifier("files.saved")
            }
        }.trainingError($issue)
    }
}
