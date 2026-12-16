import SwiftUI
import RunCore

struct AdviceRow: View {
    let title: String
    let detail: String
    let symbol: String
    var selected = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.headline).foregroundStyle(.primary)
                .frame(width: 38, height: 38).background(RunTheme.recovery.opacity(0.25), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: selected ? "checkmark.circle.fill" : "chevron.right")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(.vertical, 5).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct AdviceFacts: View {
    let session: AdviceSession
    var expanded = false

    var body: some View {
        let items = session.facts
        let shown = expanded ? items.count : min(items.count, 5)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(0..<shown, id: \.self) { index in
                if index != 0 { Divider() }
                Text(verbatim: items[index]).font(.subheadline.weight(.medium).monospacedDigit())
            }
            if items.count > shown {
                Text("Plus \(items.count - shown) more details").font(.footnote).foregroundStyle(.secondary)
            }
            if !expanded, let first = session.sessions.first, let last = session.sessions.last {
                Divider()
                if first.id == last.id {
                    Text(AdviceSession.sessionDescription(first)).font(.subheadline)
                } else {
                    Text(first.day.formatted(date: .abbreviated, time: .omitted) + " – " +
                         last.day.formatted(date: .abbreviated, time: .omitted)).font(.subheadline)
                }
            }
        }.trainingCard()
        if expanded && !session.sessions.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Included runs").font(.headline)
                ForEach(session.sessions) { run in
                    Text(AdviceSession.sessionDescription(run)).font(.subheadline.monospacedDigit())
                }
            }.trainingCard()
        }
    }
}

struct AdviceReview: View {
    let session: AdviceSession
    let copy: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(session.draft.topic.title).font(.largeTitle.bold())
                    Text(verbatim: session.draft.question).trainingCard()
                    if let previous = session.draft.previous {
                        Text("Previous suggestion").font(.headline)
                        Text(verbatim: previous).font(.subheadline).trainingCard()
                    }
                    Text("What you’ll share").font(.headline)
                    AdviceFacts(session: session, expanded: true)
                    Label("Includes a short reply code and instructions for returning the answer. The copy expires on this device after ten minutes.", systemImage: "lock")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Review advice").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Edit") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                RunAction(title: "Copy & open ChatGPT", icon: "arrow.up.right", identifier: "advice.copyReview") {
                    dismiss()
                    copy()
                }
            }
        }
    }
}

struct AdviceDiff: View {
    let session: AdviceSession
    let original: TrainingSchedule
    let proposed: TrainingSchedule
    private var goal: Bool { session.draft.topic == .goal }

    private func pair(_ label: String, _ old: String, _ new: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Text(old == new ? old : "\(old) → \(new)").font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        if goal, let before = original.goal, let after = proposed.goal {
            VStack(alignment: .leading, spacing: 13) {
                pair("Distance", before.title(session.miles), after.title(session.miles))
                pair("Race day", before.event?.formatted(date: .abbreviated, time: .omitted) ?? "No date",
                     after.event?.formatted(date: .abbreviated, time: .omitted) ?? "No date")
                pair("Aim", aim(before), aim(after))
            }.trainingCard()
            if before.event?.trainingDay != after.event?.trainingDay {
                TrainingNote(title: "Schedule changes too", detail: "Upcoming training will be rebuilt for the new date. Completed runs and trainer sessions stay in your calendar.")
                calendar("Your current schedule", schedule: original)
                calendar("Proposed schedule", schedule: proposed)
            }
        } else {
            let minutes = Dictionary(uniqueKeysWithValues: proposed.sessions.map { ($0.id, $0.minutes) })
            let changed = session.sessions.filter { minutes[$0.id] != $0.minutes }
            let saved = changed.reduce(0) { $0 + $1.minutes - (minutes[$1.id] ?? $1.minutes) }
            VStack(alignment: .leading, spacing: 12) {
                Text("\(saved) min less").font(.title2.bold())
                ForEach(changed) { run in
                    Divider()
                    pair(run.day.formatted(.dateTime.weekday(.wide).day().month()),
                         "\(run.minutes) min", "\(minutes[run.id] ?? run.minutes) min")
                }
            }.trainingCard()
            Label("Your goal, running days, effort and walk breaks stay the same.", systemImage: "lock")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func aim(_ goal: RunGoal) -> String {
        goal.aim.rawValue + (goal.targetSeconds.map { " · " + RunFormat.duration($0) } ?? "")
    }

    private func calendar(_ title: String, schedule: TrainingSchedule) -> some View {
        DisclosureGroup(title) {
            ForEach(schedule.sessions.filter { $0.day >= Date().trainingDay && !$0.skipped && !$0.pinned }) { run in
                SessionLine(session: run, miles: session.miles).padding(.vertical, 4)
            }
        }.trainingCard()
    }
}
