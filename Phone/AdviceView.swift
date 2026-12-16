import SwiftUI
import UniformTypeIdentifiers
import RunCore

struct AdviceView: View {
    @ObservedObject var coach: Coach
    private let topic: AdviceTopic?
    private let recordID: UUID?
    private let runID: UUID?

    init(coach: Coach, topic: AdviceTopic? = nil, record: Record? = nil, run: PlannedRun? = nil) {
        self.coach = coach
        self.topic = record != nil ? .analysis : run != nil ? .workout : topic
        self.recordID = record?.id
        self.runID = run?.id
    }

    var body: some View {
        if let topic {
            AdviceComposer(coach: coach, topic: topic, recordID: recordID, runID: runID)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    Text("What would help?").font(.largeTitle.bold())
                    VStack(spacing: 8) {
                        ForEach(AdviceTopic.allCases) { item in
                            if item != .analysis { Divider() }
                            NavigationLink {
                                AdviceComposer(coach: coach, topic: item)
                            } label: {
                                AdviceRow(title: item.title, detail: item.detail, symbol: item.symbol)
                            }
                            .buttonStyle(PressFeedbackButtonStyle())
                            .accessibilityIdentifier("advice." + item.rawValue)
                        }
                    }.trainingCard()
                    Label("Your goal stays locked unless you review and confirm a new one.", systemImage: "lock")
                        .font(.subheadline).foregroundStyle(.secondary)
                    DisclosureGroup("How this works") {
                        Text("Choose what to share, then paste and send your question in ChatGPT. Copy its entire answer and return here. Interval Run checks the reply on your iPhone before you can accept changes. Your ChatGPT account and its limits are separate.")
                            .font(.subheadline).padding(.top, 8)
                    }.trainingCard()
                }.padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Ask ChatGPT").navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct AdviceComposer: View {
    @ObservedObject var coach: Coach
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage("paceMiles") private var miles = false
    @State private var draft: AdviceSession.Draft
    @State private var preview: AdviceSession?
    @State private var sent: AdviceSession?
    @State private var answer: AdviceSession.Reply?
    @State private var issue: String?
    @State private var confirmGoal = false
    @State private var saved = false
    @State private var selectingFile = false
    @State private var failedOpen = false
    @State private var showRuns = false
    @State private var showPrivacy = false
    @FocusState private var writing: Bool

    init(coach: Coach, topic: AdviceTopic, recordID: UUID? = nil, runID: UUID? = nil) {
        self.coach = coach
        let record = recordID ?? (topic == .analysis ? AdviceSession.completed(coach.history).first?.id : nil)
        let run = runID ?? (topic == .workout ? AdviceSession.upcoming(coach.training, history: coach.history).first?.id : nil)
        _draft = State(initialValue: AdviceSession.Draft(topic, recordID: record, runID: run))
    }

    var body: some View {
        Group {
            if saved {
                ContentUnavailableView {
                    Label("Saved to My plan", systemImage: "checkmark.circle")
                } description: {
                    Text("You can undo this change from My plan.")
                } actions: {
                    Button("Done") { dismiss() }.frame(minHeight: 44)
                }
            } else if let sent {
                if !sent.matches(coach.training, history: coach.history) {
                    ContentUnavailableView {
                        Label("Plan unchanged", systemImage: "arrow.clockwise")
                    } description: {
                        Text("Your schedule or history changed. Review your latest details before asking again.")
                    } actions: {
                        Button("Refresh question") { refresh() }.frame(minHeight: 44)
                    }
                } else if let answer {
                    result(sent, reply: answer)
                } else {
                    waiting(sent)
                }
            } else {
                editor
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(answer == nil ? "Ask ChatGPT" : "Your reply")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $preview) { session in
            AdviceReview(session: session) { send(session) }
        }
        .sheet(isPresented: $showRuns) { runPicker }
        .sheet(isPresented: $showPrivacy) { sharing }
        .fileImporter(isPresented: $selectingFile, allowedContentTypes: [.plainText]) { selection in
            guard let sent else { return }
            do {
                let url = try selection.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                guard let bytes = try file.read(upToCount: 65_537), bytes.count <= 65_536,
                      let text = String(data: bytes, encoding: .utf8) else {
                    throw TrainingIssue("Choose a plain text reply under 64 KB.")
                }
                receive(text, for: sent)
            } catch {
                if (error as NSError).code != NSUserCancelledError { issue = error.localizedDescription }
            }
        }
        .alert("Change your goal?", isPresented: $confirmGoal) {
            Button("Keep current goal", role: .cancel) {}
            Button("Change & lock goal") { save(goalConfirmed: true) }
        } message: {
            if let goal = answer?.schedule?.goal {
                Text([goal.title(miles), goal.aim.rawValue, goal.event?.formatted(date: .long, time: .omitted)].compactMap { $0 }.joined(separator: " · ") + ". Your schedule will reflect this goal.")
            }
        }
        .trainingError($issue)
    }

    private var editor: some View {
        let request = Result { try AdviceSession(draft, state: coach.training, history: coach.history, miles: miles) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(draft.previous == nil ? draft.topic.title : "Ask a follow-up")
                    .font(.largeTitle.bold())
                selection
                if let previous = draft.previous {
                    DisclosureGroup("Previous reply included") {
                        Text(verbatim: previous).font(.subheadline).padding(.top, 8)
                    }.trainingCard()
                }
                VStack(alignment: .leading, spacing: 9) {
                    Text("Your question").font(.headline)
                    TextField("What would you like to know?", text: $draft.question, axis: .vertical)
                        .lineLimit(3...8).focused($writing).trainingCard()
                        .accessibilityIdentifier("advice.question")
                    if draft.question.count > 1_000 {
                        Text("Keep your question under 1,000 characters.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("What you’ll share").font(.headline)
                    Spacer()
                    Button("Edit") { showPrivacy = true }.frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("advice.privacy")
                }
                switch request {
                case .success(let session):
                    AdviceFacts(session: session)
                case .failure(let error):
                    TrainingNote(title: "Before you ask", detail: error.localizedDescription)
                }
                Label("No names, routes or heart rate added. You choose when to paste and send.", systemImage: "lock")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { writing = false }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if case .success(let session) = request {
                VStack(spacing: 0) {
                    RunAction(title: "Copy & open ChatGPT", icon: "arrow.up.right", identifier: "advice.copy") {
                        send(session)
                    }
                    Button("See full question") { preview = session }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44).accessibilityIdentifier("advice.review")
                }.disabled(!session.shareable).background(.bar)
            }
        }
    }

    @ViewBuilder private var selection: some View {
        switch draft.topic {
        case .analysis:
            let record = coach.history.first(where: { $0.id == draft.recordID && $0.eligibleForTraining })
            Button { showRuns = true } label: {
                AdviceRow(title: record?.engine.plan.name ?? "Choose a completed run",
                          detail: record.map { runDescription($0) } ?? "From your history", symbol: "waveform.path.ecg")
            }.buttonStyle(PressFeedbackButtonStyle()).trainingCard().accessibilityIdentifier("advice.choose")
        case .workout:
            let run = coach.training.schedule.sessions.first(where: { $0.id == draft.runID })
            Button { showRuns = true } label: {
                AdviceRow(title: run?.plan.name ?? "Choose an upcoming run",
                          detail: run.map { sessionDescription($0) } ?? "From My plan", symbol: "figure.run")
            }.buttonStyle(PressFeedbackButtonStyle()).trainingCard().accessibilityIdentifier("advice.choose")
        case .plan, .goal:
            Button { showPrivacy = true } label: {
                AdviceRow(title: draft.window == .custom ? "Custom dates" : "Last " + draft.window.rawValue,
                          detail: "History and goal context", symbol: "clock")
            }.buttonStyle(PressFeedbackButtonStyle()).trainingCard().accessibilityIdentifier("advice.window")
        }
    }

    private func runDescription(_ record: Record) -> String {
        let day = record.date.formatted(date: .abbreviated, time: .shortened)
        return day + " · " + RunFormat.clock(record.engine.elapsed)
    }

    private func sessionDescription(_ run: PlannedRun) -> String {
        run.day.formatted(.dateTime.weekday(.wide).month().day().year()) + " · \(run.minutes) min"
    }

    private var runPicker: some View {
        NavigationStack {
            List {
                if draft.topic == .analysis {
                    let records = AdviceSession.completed(coach.history)
                    if records.isEmpty { Text("Finish a run to analyze it here.") }
                    ForEach(records) { record in
                        Button {
                            draft.recordID = record.id
                            draft.previous = nil
                            draft.question = draft.topic.prompt
                            showRuns = false
                        } label: {
                            AdviceRow(title: record.engine.plan.name, detail: runDescription(record),
                                      symbol: "figure.run", selected: record.id == draft.recordID)
                        }.buttonStyle(.plain)
                    }
                } else {
                    let available = AdviceSession.upcoming(coach.training, history: coach.history)
                    if available.isEmpty { Text("No upcoming easy runs are available to edit.") }
                    ForEach(available) { run in
                        Button {
                            draft.runID = run.id
                            draft.previous = nil
                            draft.question = draft.topic.prompt
                            showRuns = false
                        } label: {
                            AdviceRow(title: run.plan.name, detail: sessionDescription(run),
                                      symbol: "calendar", selected: run.id == draft.runID)
                        }.buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(draft.topic == .analysis ? "Completed runs" : "Upcoming runs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showRuns = false } } }
        }
    }

    private var sharing: some View {
        NavigationStack {
            Form {
                if draft.topic != .analysis {
                    Section("History window") {
                        Picker("Include runs from", selection: $draft.window) {
                            ForEach(AdviceRequest.Window.allCases, id: \.self) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }.pickerStyle(.inline)
                        if draft.window == .custom {
                            DatePicker("From", selection: $draft.from, in: ...draft.through, displayedComponents: .date)
                            DatePicker("Through", selection: $draft.through, in: draft.from...Date(), displayedComponents: .date)
                        }
                    }
                }
                Section {
                    Toggle("Include measured pace", isOn: $draft.includePace)
                        .accessibilityIdentifier("advice.pace")
                } footer: {
                    Text(draft.topic == .analysis
                         ? "Only this run’s interval types, durations and distances are included. Pace can be inferred from time and distance."
                         : "Pace uses total time and distance for runs with measured distance. Your routes and heart readings stay private.")
                }
                if draft.previous != nil {
                    Section {
                        Button("Remove previous reply") { draft.previous = nil }
                    } footer: {
                        Text("An earlier answer may mention previous measurements. Remove it to start fresh.")
                    }
                }
            }
            .navigationTitle("What you’ll share").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showPrivacy = false } } }
            .onChange(of: draft.includePace) { draft.previous = nil }
            .onChange(of: draft.window) { draft.previous = nil }
            .onChange(of: draft.from) { draft.previous = nil }
            .onChange(of: draft.through) { draft.previous = nil }
        }
    }

    private func waiting(_ session: AdviceSession) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Bring back the reply").font(.largeTitle.bold())
                if failedOpen {
                    TrainingNote(title: "Question copied", detail: "ChatGPT couldn’t open here. Paste the question into your preferred chat app.")
                }
                VStack(alignment: .leading, spacing: 14) {
                    Label("Paste and send your question in ChatGPT.", systemImage: "1.circle")
                    Label("Copy the whole answer, including the Interval Run line.", systemImage: "2.circle")
                    Label("Return here and tap Paste.", systemImage: "3.circle")
                }.trainingCard()
                DisclosureGroup("Copied question") {
                    Text(verbatim: session.draft.question).padding(.top, 8)
                }.trainingCard()
                Label("Nothing changes until you approve it. The copy expires after ten minutes.", systemImage: "lock")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Copy & open again", systemImage: "arrow.up.right") { send(session) }
                    .frame(minHeight: 44)
                Button("Read a text file", systemImage: "doc") { selectingFile = true }.frame(minHeight: 44)
            }.padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 5) {
                PasteButton(payloadType: String.self) { values in
                    guard values.count == 1, let value = values.first else {
                        issue = "Copy one complete reply and try again."
                        return
                    }
                    receive(value, for: session)
                }
                .controlSize(.large).tint(RunTheme.lime).foregroundStyle(.black)
                .accessibilityLabel("Paste reply").accessibilityIdentifier("advice.paste")
                Button("Edit my question") { sent = nil }.frame(minHeight: 44)
            }.padding(.top, 12).frame(maxWidth: .infinity).background(.bar)
        }
    }

    private func result(_ session: AdviceSession, reply: AdviceSession.Reply) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(draft.topic == .analysis ? "Run analysis" : reply.schedule == nil ? "No changes needed" : "Review changes")
                    .font(.largeTitle.bold())
                VStack(alignment: .leading, spacing: 10) {
                    Label("ChatGPT suggestion", systemImage: "sparkles").font(.subheadline.bold())
                    Text(verbatim: reply.answer).textSelection(.enabled)
                }.trainingCard()
                if let proposed = reply.schedule {
                    AdviceDiff(session: session, original: coach.training.schedule, proposed: proposed)
                } else {
                    Label("Your plan is unchanged.", systemImage: "lock").font(.subheadline).foregroundStyle(.secondary)
                }
                if draft.topic == .analysis && !AdviceSession.upcoming(coach.training, history: coach.history).isEmpty {
                    Button("Use this to adjust my plan", systemImage: "calendar") {
                        draft = AdviceSession.Draft(.plan)
                        draft.previous = reply.summary
                        sent = nil
                        answer = nil
                    }.frame(minHeight: 44)
                }
                Button("Paste a different reply", systemImage: "doc.on.clipboard") { answer = nil }
                    .frame(minHeight: 44).font(.subheadline)
            }.padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if reply.schedule != nil {
                    let goal = draft.topic == .goal
                    RunAction(title: goal ? "Review goal change" : "Apply changes",
                              icon: goal ? "lock" : "checkmark", identifier: "advice.apply") {
                        if goal { confirmGoal = true } else { save(goalConfirmed: false) }
                    }
                }
                Button(reply.schedule == nil ? "Ask a follow-up" : "Ask for another option", systemImage: "bubble.left") {
                    draft.previous = reply.summary
                    draft.question = draft.topic.followUp
                    sent = nil
                    answer = nil
                }.font(.headline).frame(minHeight: 44).accessibilityIdentifier("advice.followup")
                Button(reply.schedule == nil ? "Done" : "Keep current plan") { dismiss() }
                    .frame(minHeight: 44).accessibilityIdentifier("advice.keep")
            }.padding(.top, 6).frame(maxWidth: .infinity).background(.bar)
        }
    }

    private func send(_ session: AdviceSession) {
        guard session.shareable, session.matches(coach.training, history: coach.history) else {
            issue = "Review the current question and try again."
            return
        }
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: session.prompt]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
        sent = session
        failedOpen = false
        #if DEBUG && targetEnvironment(simulator)
        // Exercise iOS PasteButton without sharing simulator activity outside the device.
        if ProcessInfo.processInfo.arguments.contains("--offline-goal-reply"),
           ProcessInfo.processInfo.arguments.contains("--race-example"), session.draft.topic == .goal {
            let response = """
            You could keep your race date and aim to finish comfortably.
            \(session.reference)
            Aim · Finish comfortably
            """
            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: response]],
                                          options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
            return
        }
        #endif
        if let url = URL(string: "https://chatgpt.com/") {
            openURL(url) { success in failedOpen = !success }
        }
    }

    private func receive(_ text: String, for session: AdviceSession) {
        guard sent?.id == session.id else { return }
        do {
            answer = try session.review(text, state: coach.training, history: coach.history)
        } catch {
            issue = error.localizedDescription
        }
    }

    private func refresh() {
        draft.previous = nil
        draft.question = draft.topic.prompt
        sent = nil
        answer = nil
    }

    private func save(goalConfirmed: Bool) {
        guard let sent, let schedule = answer?.schedule, draft.topic != .analysis,
              (draft.topic == .goal) == goalConfirmed,
              sent.matches(coach.training, history: coach.history),
              goalConfirmed || coach.training.schedule.goal == schedule.goal else {
            issue = "Your plan changed. Ask again with the latest schedule."
            return
        }
        var state = coach.training
        state.accept(schedule, label: goalConfirmed ? "Changed and locked goal" : "Accepted a ChatGPT suggestion")
        if coach.saveTraining(state) { saved = true }
    }
}
