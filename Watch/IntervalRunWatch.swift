import Foundation
import RunCore
import SwiftUI

@main
struct IntervalRunWatch: App {
    @StateObject private var coach: Coach

    init() {
        // Initialize Coach eagerly so WCSession activates immediately even on
        // background WatchConnectivity wakes before WindowGroup renders.
        let instance = Coach()
        _coach = StateObject(wrappedValue: instance)
    }

    var body: some Scene {
        WindowGroup {
            WatchRoot(coach: coach)
        }
        .backgroundTask(.watchConnectivity) {
            await DeviceSync.waitForDelivery()
        }
    }
}

private struct WatchRoot: View {
    @ObservedObject var coach: Coach
    @Environment(\.accessibilityReduceMotion) private var reduce

    private enum RootState: Equatable {
        case preparing
        case countdown
        case running
        case result
        case updating
        case library
    }

    private var rootState: RootState {
        if coach.busy && (coach.starting || coach.countdown != nil) {
            return .preparing
        } else if coach.countdown != nil {
            return .countdown
        } else if coach.starting {
            return .preparing
        } else if let engine = coach.engine, engine.current != nil, !engine.finished {
            return .running
        } else if coach.selected != nil {
            return .result
        } else if coach.busy || coach.engine != nil {
            return .updating
        } else {
            return .library
        }
    }

    var body: some View {
        Group {
            if coach.busy && (coach.starting || coach.countdown != nil) {
                preparingView
            } else if let count = coach.countdown {
                Countdown(coach: coach, count: count)
            } else if coach.starting {
                preparingView
            } else if let engine = coach.engine, let step = engine.current, !engine.finished {
                NavigationStack {
                    WatchRun(coach: coach, engine: engine, step: step)
                }
            } else if let result = coach.selected {
                WatchResult(record: result, done: coach.dismissSummary)
            } else if coach.busy || coach.engine != nil {
                ProgressView("Updating run…")
            } else {
                WatchLibrary(coach: coach)
            }
        }
        .animation(reduce ? nil : .easeInOut(duration: 0.25), value: rootState)
        .tint(RunTheme.lime)
        .alert("Interval Run", isPresented: Binding(
            get: { coach.error != nil },
            set: { if !$0 { coach.error = nil } }
        )) {
            Button("OK") { coach.error = nil }
        } message: {
            Text(coach.error ?? "")
        }
    }

    private var preparingView: some View {
        VStack(spacing: 10) {
            ProgressView("Preparing run…")
            Button("Cancel", action: coach.cancelPreparation)
                .buttonStyle(WatchPill(color: RunTheme.darkSurface, text: .white, minHeight: 38))
        }
        .padding(.horizontal, 8)
    }
}

struct WatchPill: ButtonStyle {
    var color: Color = RunTheme.lime
    var text: Color = .black
    var minHeight: CGFloat = 44
    var font: Font = .headline
    var dimmed: Bool = false
    var borderColor: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        let outlineTint = borderColor ?? color
        let fill: Color = dimmed ? .black : color
        let foreground: Color = dimmed ? outlineTint.opacity(0.85) : text

        configuration.label
            .font(font)
            .lineLimit(1)
            .minimumScaleFactor(0.68)
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(
                Capsule()
                    .fill(fill)
                    .overlay {
                        if dimmed {
                            Capsule().stroke(outlineTint.opacity(0.45), lineWidth: 1.5)
                        }
                    }
            )
            .opacity(configuration.isPressed ? 0.65 : 1)
            .contentShape(Capsule())
    }
}

private struct WatchLibrary: View {
    @ObservedObject var coach: Coach
    @AppStorage("paceMiles") private var paceMiles = false

    var body: some View {
        NavigationStack {
            List {
                if let next = coach.saved.first, let day = next.scheduledDay, day >= Calendar.current.startOfDay(for: .now),
                   !coach.history.contains(where: { $0.engine.plan.id == next.id }) {
                    Section("Next run · " + day.formatted(.dateTime.weekday(.abbreviated).day().month())) {
                        link(next, custom: true)
                    }
                }
                ForEach(Array(Plan.presets.enumerated()), id: \.element.id) { index, plan in
                    link(plan, custom: false)
                        .accessibilityIdentifier("watch.preset.\(index)")
                }

                if coach.saved.contains(where: { $0.scheduledDay == nil }) {
                    Section("My Workouts") {
                        ForEach(coach.saved.filter { $0.scheduledDay == nil }) { plan in
                            link(plan, custom: true)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        WatchSettings(coach: coach)
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("watch.coachingLink")
                }
            }
            .accessibilityIdentifier("watch.library.list")
            .navigationTitle("Workouts")
        }
    }

    private func link(_ plan: Plan, custom: Bool) -> some View {
        let symbol = RunTheme.symbol(for: plan, custom: custom, watch: true)
        let tint = RunTheme.hue(for: plan, custom: custom)
        return NavigationLink {
            WatchSetup(plan: plan, coach: coach)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 26, height: 26)
                    .background(tint, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(plan.name)
                        .font(.subheadline.bold())
                        .lineLimit(2)
                        .minimumScaleFactor(0.82)
                    Text(RunFormat.summary(plan, miles: paceMiles))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if let progress = WorkoutProgress(plan: plan, history: coach.history) {
                        Text(progress.summary(miles: paceMiles))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(RunTheme.lime)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

private struct WatchSettings: View {
    @ObservedObject var coach: Coach
    @AppStorage("paceMiles") private var paceMiles = false

    var body: some View {
        List {
            Section {
                Toggle("Voice", isOn: $coach.voice)
                Toggle("Tones", isOn: $coach.tones)
                Toggle("Haptics", isOn: $coach.haptics)
            }
            Section("Distance & pace") {
                Picker("Units", selection: $paceMiles) {
                    Text("Kilometres (km)").tag(false)
                    Text("Miles (mi)").tag(true)
                }
            }

            #if DEBUG
            Section("Simulator") {
                Toggle("Simulated sensors", isOn: Binding(
                    get: { coach.isSimulating },
                    set: { coach.debugToggleSimulatedMode($0) }
                ))
                Picker("Speed", selection: Binding(
                    get: { coach.sim.speed },
                    set: { coach.sim.speed = $0 }
                )) {
                    Text("1×").tag(1.0)
                    Text("10×").tag(10.0)
                    Text("60×").tag(60.0)
                }
                Toggle("Skip countdown", isOn: Binding(
                    get: { coach.sim.skipCountdown },
                    set: { coach.sim.skipCountdown = $0 }
                ))
                Button("Jump -4s") {
                    coach.debugJumpNearStageEnd()
                }
                .disabled(coach.engine == nil)
                Button("Seed") {
                    coach.debugSeedHistory()
                }
            }
            #endif
        }
        .navigationTitle("Settings")
    }
}

private struct WatchSetup: View {
    @AppStorage("paceMiles") private var paceMiles = false
    @State private var plan: Plan
    @State private var lastWarmup: Int
    @State private var lastCooldown: Int
    @ObservedObject var coach: Coach
    @Environment(\.accessibilityReduceMotion) private var reduce

    private enum SetupRow: Identifiable {
        case group(id: String, rounds: Int, depth: Int, isOuterSet: Bool)
        case step(id: String, step: Step, depth: Int)

        var id: String {
            switch self {
            case .group(let id, _, _, _): return id
            case .step(let id, _, _): return id
            }
        }
    }

    init(plan: Plan, coach: Coach) {
        _plan = State(initialValue: plan)
        _lastWarmup = State(initialValue: plan.warmup > 0 ? plan.warmup : 600)
        _lastCooldown = State(initialValue: plan.cooldown > 0 ? plan.cooldown : 300)
        self.coach = coach
    }

    private func estimatedSeconds(for step: Step) -> Double {
        switch step.trigger {
        case .time(let seconds):
            return max(1, Double(seconds))
        case .distance(let meters):
            return max(1, meters / 3.5)
        case .manual:
            return 60
        }
    }

    private var rows: [SetupRow] {
        if plan.isSingleFlatBlock {
            return plan.steps.enumerated().map { index, step in
                .step(id: "flat-\(index)-\(step.id.uuidString)", step: step, depth: 0)
            }
        }
        var result: [SetupRow] = []
        collectRows(from: plan.blocks, depth: 0, path: "root", into: &result)
        return result
    }

    private func collectRows(from blocks: [Block], depth: Int, path: String, into result: inout [SetupRow]) {
        for (index, block) in blocks.enumerated() {
            let itemPath = "\(path).\(index)"
            switch block {
            case .step(let step):
                result.append(.step(id: itemPath, step: step, depth: depth))
            case .repeatBlock(let repeatBlock):
                let containsNestedRepeat = repeatBlock.items.contains {
                    if case .repeatBlock = $0 { return true }
                    return false
                }
                if repeatBlock.rounds > 1 || containsNestedRepeat {
                    result.append(.group(
                        id: itemPath,
                        rounds: repeatBlock.rounds,
                        depth: depth,
                        isOuterSet: containsNestedRepeat
                    ))
                }
                collectRows(
                    from: repeatBlock.items,
                    depth: repeatBlock.rounds > 1 || containsNestedRepeat ? depth + 1 : depth,
                    path: itemPath,
                    into: &result
                )
            }
        }
    }

    var body: some View {
        let preview = plan.previewSteps(limit: 24)
        let maxWeight = max(1, preview.map(estimatedSeconds).max() ?? 1)
        let allRows = rows
        let visibleRows = Array(allRows.prefix(32))

        ScrollView {
            VStack(spacing: 8) {
                Text(plan.name)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(RunFormat.summary(plan, miles: paceMiles))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if !preview.isEmpty {
                    HStack(alignment: .bottom, spacing: preview.count > 12 ? 1.5 : 3) {
                        ForEach(preview.indices, id: \.self) { index in
                            let step = preview[index]
                            let ratio = estimatedSeconds(for: step) / maxWeight
                            let height = max(10, min(40, CGFloat(ratio) * 40))
                            RoundedRectangle(cornerRadius: 3)
                                .fill(RunTheme.color(for: step.stage))
                                .frame(height: height)
                        }
                    }
                    .frame(height: 40, alignment: .bottom)
                    .animation(reduce ? nil : .easeOut(duration: 0.25), value: plan)
                    .accessibilityHidden(true)
                }

                Button {
                    coach.start(plan)
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
                .buttonStyle(WatchPill())
                .disabled(coach.busy || coach.starting || !plan.isValid)

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(visibleRows) { row in
                        switch row {
                        case .group(_, let rounds, let depth, let isOuterSet):
                            let label = isOuterSet ? "\(rounds)× Set" : "\(rounds)× Repeat"
                            Label(label, systemImage: "repeat")
                                .font(.caption2.bold())
                                .foregroundStyle(.secondary)
                                .padding(.leading, CGFloat(min(depth, 3) * 8))
                                .padding(.top, depth == 0 ? 4 : 2)
                        case .step(_, let step, let depth):
                            let title = RunFormat.stageTitle(for: step)
                            let goal = RunFormat.goal(step.trigger, miles: paceMiles)
                            HStack(spacing: 4) {
                                if depth > 0 {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(RunTheme.color(for: step.stage).opacity(0.6))
                                        .frame(width: 2, height: 12)
                                        .accessibilityHidden(true)
                                }
                                Text(title)
                                    .foregroundStyle(RunTheme.color(for: step.stage))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Spacer(minLength: 4)
                                Text(goal)
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .font(.footnote)
                            .padding(.leading, CGFloat(min(depth, 3) * 8))
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(title), \(goal)")
                        }
                    }

                    if allRows.count > visibleRows.count {
                        Text("+\(allRows.count - visibleRows.count) more steps")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 2)

                Toggle("Warm-up \(RunFormat.duration(plan.warmup == 0 ? lastWarmup : plan.warmup))", isOn: Binding(
                    get: { plan.warmup > 0 },
                    set: { enabled in
                        withAnimation(reduce ? nil : .easeOut(duration: 0.25)) {
                            if enabled {
                                plan.warmup = lastWarmup
                            } else {
                                if plan.warmup > 0 { lastWarmup = plan.warmup }
                                plan.warmup = 0
                            }
                        }
                    }
                ))
                .font(.footnote)

                Toggle("Cooldown \(RunFormat.duration(plan.cooldown == 0 ? lastCooldown : plan.cooldown))", isOn: Binding(
                    get: { plan.cooldown > 0 },
                    set: { enabled in
                        withAnimation(reduce ? nil : .easeOut(duration: 0.25)) {
                            if enabled {
                                plan.cooldown = lastCooldown
                            } else {
                                if plan.cooldown > 0 { lastCooldown = plan.cooldown }
                                plan.cooldown = 0
                            }
                        }
                    }
                ))
                .font(.footnote)
            }
            .padding(.horizontal, 4)
        }
    }
}

private struct Countdown: View {
    @ObservedObject var coach: Coach
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.isLuminanceReduced) private var dimmed

    private var animate: Bool { !reduce && !dimmed }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 4) {
                Text(coach.engine?.plan.name ?? "Ready")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 0)

                Text("\(count)")
                    .font(.system(size: min(88, proxy.size.height * 0.48), weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(dimmed ? RunTheme.lime.opacity(0.65) : RunTheme.lime)
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                    .id(count)
                    .transition(animate ? .scale(scale: 0.76).combined(with: .opacity) : .identity)
                    .accessibilityLabel("Starting in \(count)")

                Spacer(minLength: 0)

                Button("Cancel", action: coach.cancelPreparation)
                    .buttonStyle(WatchPill(
                        color: RunTheme.darkSurface,
                        text: .white,
                        minHeight: 40,
                        dimmed: dimmed,
                        borderColor: .white
                    ))
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(animate ? .easeOut(duration: 0.22) : nil, value: count)
    }
}

private struct WatchResult: View {
    let record: Record
    let done: () -> Void
    @AppStorage("paceMiles") private var paceMiles = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var visible = false

    var body: some View {
        let metrics = WorkoutMetrics(engine: record.engine, splitHeartRates: record.heart)
        let complete = metrics.isCompletedAsPlanned
        let unit = RunFormat.unit(paceMiles)
        let distanceText = RunFormat.distance(record.engine.meters, miles: paceMiles)
        let durationText = RunFormat.clock(record.engine.elapsed)
        let hardSummary: String = {
            if let expected = metrics.expectedHardCount, expected > 0 {
                return "\(metrics.completedHardCount)/\(expected) hard"
            }
            return "\(metrics.completedHardCount) hard"
        }()

        ScrollView {
            VStack(spacing: 6) {
                Image(systemName: complete ? "checkmark.circle.fill" : "flag.circle.fill")
                    .font(.title2)
                    .foregroundStyle(complete ? RunTheme.completed : Color.secondary)
                    .scaleEffect(visible || reduce ? 1 : 0.5)
                    .accessibilityHidden(true)
                    .onAppear {
                        if reduce {
                            visible = true
                        } else {
                            withAnimation(.spring(duration: 0.4)) { visible = true }
                        }
                    }

                HStack(spacing: 5) {
                    Text(complete ? "Run complete" : "Run ended")
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if record.isSimulated {
                        Text("SIM")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(RunTheme.warmup, in: Capsule())
                            .accessibilityLabel("Simulated workout")
                    }
                }

                Text(distanceText)
                    .font(.title2.bold())
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .accessibilityLabel("Distance, \(distanceText)")

                Text("\(durationText) · \(hardSummary)")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityLabel("Duration \(durationText), \(hardSummary) intervals")

                if let hardPace = metrics.averageHardPace {
                    let paceText = RunFormat.pace(hardPace, miles: paceMiles)
                    Text("Hard \(paceText) /\(unit)")
                        .font(.footnote.bold())
                        .monospacedDigit()
                        .foregroundStyle(RunTheme.lime)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .accessibilityLabel("Average hard pace, \(paceText) per \(paceMiles ? "mile" : "kilometer")")
                }

                if let easy = metrics.averageEasyPace {
                    Text("Easy \(RunFormat.pace(easy, miles: paceMiles)) /\(unit)")
                        .font(.footnote.bold().monospacedDigit())
                        .foregroundStyle(RunTheme.recovery)
                        .accessibilityLabel("Average easy pace, \(RunFormat.pace(easy, miles: paceMiles)) per \(paceMiles ? "mile" : "kilometer")")
                }

                if let walk = metrics.averageWalkPace {
                    Text("Walk \(RunFormat.pace(walk, miles: paceMiles)) /\(unit)")
                        .font(.footnote.bold().monospacedDigit())
                        .foregroundStyle(RunTheme.walk)
                        .accessibilityLabel("Average walking pace, \(RunFormat.pace(walk, miles: paceMiles)) per \(paceMiles ? "mile" : "kilometer")")
                }

                if let change = metrics.finishChange {
                    let delta = (change.secondsFaster * RunFormat.multiplier(paceMiles)).rounded()
                    Text(delta == 0 ? "Same first and last hard pace" :
                        "Last hard effort \(RunFormat.whole(abs(delta)))s/\(unit) \(delta > 0 ? "faster" : "slower") than first")
                        .font(.caption)
                        .multilineTextAlignment(.center)
                }

                Button("Done", action: done)
                    .buttonStyle(WatchPill())
                    .padding(.top, 2)

                if let average = record.averageHeart {
                    let avgText = RunFormat.whole(average)
                    HStack(spacing: 4) {
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .accessibilityHidden(true)
                        Text("Avg \(avgText) bpm")
                            .monospacedDigit()
                    }
                    .font(.footnote)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Average heart rate, \(avgText) beats per minute")
                }

                if let energy = record.energy {
                    let energyText = RunFormat.whole(energy)
                    Text("\(energyText) kcal")
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Active energy, \(energyText) kilocalories")
                }
            }
            .padding(.horizontal, 4)
        }
    }
}
