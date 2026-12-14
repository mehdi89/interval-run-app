import SwiftUI
import UniformTypeIdentifiers
import RunCore

struct AdviceView: View {
    @ObservedObject var coach: Coach
    @AppStorage("paceMiles") private var miles = false
    @State private var question = AdviceRequest.Question.adjust
    @State private var window = AdviceRequest.Window.fifteen
    @State private var from = Date().addingDays(-14)
    @State private var through = Date()
    @State private var pace = false
    @State private var showAccess = false
    @Environment(\.dynamicTypeSize) private var type

    private var request: Result<AdviceRequest, Error> {
        Result {
            try AdviceRequest(state: coach.training, history: coach.history, question: question,
                              dates: window.dates(from: from, through: through, now: .now), includePace: pace, miles: miles)
        }
    }

    var body: some View {
        let result = request
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label("Optional · ChatGPT", systemImage: "sparkles").font(.subheadline.bold())
                Text("Ask about my runs").font(.largeTitle.bold())
                picker("Ask for", values: AdviceRequest.Question.allCases, selection: $question)
                Text("History window").font(.headline)
                picker("History window", values: AdviceRequest.Window.allCases, selection: $window)
                if window == .custom {
                    DatePicker("From", selection: $from, in: ...through, displayedComponents: .date)
                    DatePicker("Through", selection: $through, in: from...Date(), displayedComponents: .date)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Included in the prompt").font(.subheadline.bold()).foregroundStyle(.secondary)
                    switch result {
                    case .success(let request):
                        ForEach(request.facts, id: \.self) { fact in Text(fact).font(.body.monospacedDigit()) }
                    case .failure(let error): Text(error.localizedDescription)
                    }
                    Toggle("Include measured pace", isOn: $pace)
                }.trainingCard()
                Label("No names, routes or heart readings. Nothing is sent automatically.", systemImage: "lock")
                    .foregroundStyle(.secondary).font(.footnote)
                DisclosureGroup("Using ChatGPT", isExpanded: $showAccess) {
                    Text("Sign in to ChatGPT in its app or website. Copy your prompt there, then paste the JSON reply here. Your provider’s limits and privacy policy apply. No connection to your account is required by Interval Run.")
                        .font(.subheadline).padding(.top, 8)
                }.trainingCard()
            }.padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Training advice").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if case let .success(request) = result {
                NavigationLink {
                    PromptReview(coach: coach, request: request, revision: coach.training.revision)
                } label: {
                    Label("Review prompt", systemImage: "doc.text").font(.headline)
                        .foregroundStyle(.black).frame(maxWidth: .infinity, minHeight: 54)
                        .background(RunTheme.lime, in: Capsule())
                }.accessibilityIdentifier("advice.review").padding(.horizontal, 20).padding(.vertical, 8).background(.bar)
            }
        }
    }

    @ViewBuilder private func picker<T: RawRepresentable & Hashable>(_ label: String, values: [T],
                                                                   selection: Binding<T>) -> some View where T.RawValue == String {
        let control = Picker(label, selection: selection) {
            ForEach(values, id: \.self) { value in Text(value.rawValue).tag(value) }
        }
        if type.isAccessibilitySize { control.pickerStyle(.menu).frame(minHeight: 44) }
        else { control.pickerStyle(.segmented) }
    }
}

private struct PromptReview: View {
    @ObservedObject var coach: Coach
    @State private var request: AdviceRequest
    @State private var revision: UUID
    @State private var records: [UUID]
    @State private var reply = ""
    @State private var issue: String?
    @State private var copied = false
    @State private var change: TrainingChange?
    @State private var goal: Double?
    @State private var setup = false
    @State private var applied = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("paceMiles") private var miles = false

    init(coach: Coach, request: AdviceRequest, revision: UUID) {
        self.coach = coach
        _request = State(initialValue: request)
        _revision = State(initialValue: revision)
        _records = State(initialValue: coach.history.map(\.id))
    }

    private var stale: Bool { revision != coach.training.revision || records != coach.history.map(\.id) }

    var body: some View {
        Form {
            if applied {
                Label("Applied to My plan", systemImage: "checkmark.circle")
            } else if stale {
                Text("Your training changed. Return to Training advice for a fresh prompt.")
            } else if let prompt = try? request.prompt {
                Section {
                    Text(verbatim: prompt).font(.subheadline).textSelection(.enabled)
                    Button(copied ? "Copied · Copy again" : "Copy prompt", systemImage: "doc.on.doc") {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": prompt]],
                                                       options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
                        copied = true
                    }.frame(minHeight: 44)
                } header: { Text("Check what you’re sharing") } footer: {
                    Text("Copying puts this summary on your local clipboard for 10 minutes. Paste it in your chosen AI app. No account is linked.")
                }
                Section {
                    TextEditor(text: $reply).frame(minHeight: 115)
                        .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityLabel("Training JSON")
                    Button("Choose a JSON reply") { selecting = true }.frame(minHeight: 44)
                } header: { Text("Paste the JSON reply") } footer: { Text("Only changes within the selected request are accepted.") }
                if let goal {
                    Section("Proposed milestone") {
                        Text(RunFormat.distance(goal, miles: miles)).font(.title.bold())
                        Button("Review in goal setup") { setup = true }
                        Text("Your current goal stays in place until you approve a week.").font(.footnote)
                    }
                }
            }
        }
        .navigationTitle("Review advice").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            if !applied && !stale {
                RunAction(title: "Review changes", icon: "checkmark.shield", identifier: "advice.check") {
                    review(Data(reply.utf8))
                }.disabled(reply.isEmpty)
            }
        }
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let reader = try FileHandle(forReadingFrom: url)
                defer { try? reader.close() }
                guard let data = try reader.read(upToCount: 1_000_001), data.count <= 1_000_000 else { throw TrainingFile.Failure.tooLarge }
                reply = String(decoding: data, as: UTF8.self)
            } catch { issue = error.localizedDescription }
        }
        .onChange(of: reply) { _, _ in goal = nil }
        .sheet(item: $change) { change in
            NavigationStack {
                ChangeReview(coach: coach, change: change, original: request.proposal?.changed) { applied = true }
            }
        }
        .sheet(isPresented: $setup) { GoalSetup(coach: coach, target: goal) }
        .trainingError($issue)
    }

    @State private var selecting = false

    private func review(_ data: Data) {
        guard !stale else { issue = "Review a fresh prompt."; return }
        do {
            switch try request.review(data) {
            case .week(let proposed): change = proposed
            case .milestone(let metres): goal = metres
            }
        } catch { issue = error.localizedDescription }
    }
}
