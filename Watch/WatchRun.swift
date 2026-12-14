import Foundation
import RunCore
import SwiftUI

struct WatchRun: View {
    @ObservedObject var coach: Coach
    let engine: Engine
    let step: Step
    @AppStorage("paceMiles") private var paceMiles = false
    @State private var page = 0
    @State private var confirming = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.isLuminanceReduced) private var dimmed

    private var unit: String { RunFormat.unit(paceMiles) }
    private var allowMotion: Bool { !reduce && !dimmed }
    private var animateTick: Bool { !reduce && !dimmed && !coach.paused }

    var body: some View {
        TabView(selection: $page) {
            primaryPage
                .tag(0)
            detailsPage
                .tag(1)
        }
        .tabViewStyle(.verticalPage)
        .navigationTitle(navTitle(engine: engine))
        .onAppear {
            coach.setDisplayDimmed(dimmed)
        }
        .onChange(of: dimmed) { _, isDimmed in
            coach.setDisplayDimmed(isDimmed)
        }
        .onDisappear {
            coach.setDisplayDimmed(false)
        }
        .confirmationDialog("Finish run?", isPresented: $confirming, titleVisibility: .visible) {
            if engine.plan.cooldown > 0 && engine.phase != .cooldown {
                Button("Start cooldown", action: coach.cooldown)
            }
            Button("Finish run", role: .destructive, action: coach.finish)
            Button("Stay paused", role: .cancel) {}
        }
    }

    // MARK: - Page 1: Primary Workout HUD

    private var primaryPage: some View {
        let liveEngine = coach.engine ?? engine
        let liveStep = liveEngine.current ?? step
        let isManual = liveStep.trigger == .manual
        let baseTint = RunTheme.color(for: liveStep.stage)
        let stageTint = dimmed ? baseTint.opacity(0.75) : baseTint
        let controlTint = coach.paused ? Color.white : baseTint
        let barTint = dimmed ? controlTint.opacity(0.75) : controlTint
        let reading = readingText(engine: liveEngine, step: liveStep)
        let fraction = progressFraction(engine: liveEngine, step: liveStep)

        return GeometryReader { proxy in
            let compact = proxy.size.height < 170
            let buttonHeight: CGFloat = compact ? 40 : 44

            VStack(spacing: compact ? 3 : 5) {
                stageHeader(step: liveStep, stageTint: stageTint)
                    .id(liveEngine.index)
                    .transition(allowMotion ? .opacity : .identity)
                    .animation(allowMotion ? .easeOut(duration: 0.25) : nil, value: liveEngine.index)

                Spacer(minLength: 0)

                valueDisplay(
                    reading: reading,
                    distance: liveEngine.distance,
                    step: liveStep,
                    isManual: isManual,
                    width: proxy.size.width
                )

                progressBar(fraction: fraction, isManual: isManual, tint: barTint)
                    .padding(.horizontal, 2)

                Spacer(minLength: 0)

                metricsRow(tint: stageTint)

                if coach.livePace.easing(stage: liveStep.stage, elapsed: liveEngine.elapsed, paused: coach.paused) {
                    Text("Easing · Find your rhythm")
                        .font(.caption2.bold())
                        .foregroundStyle(stageTint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                } else {
                    upcomingPreview(engine: liveEngine)
                }

                Spacer(minLength: 0)

                controlsRow(
                    engine: liveEngine,
                    step: liveStep,
                    isManual: isManual,
                    primaryTint: controlTint,
                    minHeight: buttonHeight
                )
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .multilineTextAlignment(.center)
            .disabled(coach.busy)
            .animation(allowMotion ? .easeInOut(duration: 0.22) : nil, value: coach.paused)
            .animation(allowMotion ? .easeOut(duration: 0.25) : nil, value: liveStep.stage)
        }
    }

    private func stageHeader(step: Step, stageTint: Color) -> some View {
        let title = RunFormat.stageTitle(for: step)
        return HStack(spacing: 4) {
            Text(title)
                .font(.subheadline.bold())
                .foregroundStyle(stageTint)
                .lineLimit(1)
                .minimumScaleFactor(0.72)

            if coach.paused {
                Text("PAUSED")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(dimmed ? .white.opacity(0.85) : .black)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(dimmed ? Color.black : Color.white)
                            .overlay {
                                if dimmed {
                                    Capsule().stroke(Color.white.opacity(0.45), lineWidth: 1)
                                }
                            }
                    )
                    .fixedSize()
            }

            #if DEBUG
            if coach.isSimulating {
                Text("SIM")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(dimmed ? RunTheme.warmup.opacity(0.85) : .black)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(dimmed ? Color.black : RunTheme.warmup)
                            .overlay {
                                if dimmed {
                                    Capsule().stroke(RunTheme.warmup.opacity(0.45), lineWidth: 1)
                                }
                            }
                    )
                    .fixedSize()
            }
            #endif
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(coach.paused ? "\(title), Paused" : title)
        .accessibilityIdentifier("watch.live.stage")
    }

    private func valueDisplay(reading: String, distance: Double, step: Step, isManual: Bool, width: CGFloat) -> some View {
        VStack(spacing: -2) {
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text(reading)
                    .font(.system(size: min(54, width * 0.29), weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(dimmed ? .white.opacity(0.88) : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                    .contentTransition(animateTick ? .numericText(countsDown: !isManual) : .identity)
                    .animation(animateTick ? .easeOut(duration: 0.2) : nil, value: reading)
                if case .distance(let length) = step.trigger {
                    Text(RunFormat.intervalUnit(max(0, length - distance), miles: paceMiles))
                        .font(.headline)
                        .foregroundStyle(dimmed ? .white.opacity(0.75) : .white)
                }
            }
            if isManual {
                Text("ELAPSED")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isManual ? "Stage elapsed" : "Remaining")
        .accessibilityValue(accessibleReading(reading, distance: distance, step: step))
        .accessibilityIdentifier("watch.live.value")
    }

    @ViewBuilder
    private func progressBar(fraction: Double, isManual: Bool, tint: Color) -> some View {
        if isManual {
            Capsule()
                .stroke(tint.opacity(dimmed ? 0.6 : 0.85), style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
                .frame(height: 3)
                .accessibilityHidden(true)
        } else {
            GeometryReader { bar in
                let clamped = min(1, max(0, fraction))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(dimmed ? 0.14 : 0.22))
                    Capsule()
                        .fill(tint)
                        .frame(width: bar.size.width * clamped)
                        .animation(animateTick ? .linear(duration: 0.2) : nil, value: clamped)
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
        }
    }

    private func metricsRow(tint: Color) -> some View {
        let paceText = RunFormat.pace(coach.pace, miles: paceMiles)
        let pulseText = RunFormat.whole(coach.bpm)

        return HStack(spacing: 5) {
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text(paceText)
                    .contentTransition(animateTick ? .numericText() : .identity)
                    .animation(animateTick ? .easeOut(duration: 0.2) : nil, value: paceText)
                Text("/\(unit)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(coach.paused ? "Last" : "Current") pace per \(paceMiles ? "mile" : "kilometer")")
            .accessibilityValue(paceText == "—" ? "Unavailable" : paceText)

            LivePaceChart(pace: coach.livePace, tint: tint, miles: paceMiles, miniature: true)
                .frame(minWidth: 28, maxWidth: 54, minHeight: 18, maxHeight: 20)

            HStack(spacing: 3) {
                Image(systemName: "heart.fill")
                    .font(.caption2)
                    .foregroundStyle(dimmed ? Color.red.opacity(0.75) : Color.red)
                    .accessibilityHidden(true)
                Text(pulseText)
                    .contentTransition(animateTick ? .numericText() : .identity)
                    .animation(animateTick ? .easeOut(duration: 0.2) : nil, value: pulseText)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Heart rate")
            .accessibilityValue(pulseText == "—" ? "Unavailable" : "\(pulseText) beats per minute")
        }
        .font(.subheadline.bold())
        .foregroundStyle(dimmed ? .white.opacity(0.85) : .white)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private func upcomingPreview(engine: Engine) -> some View {
        let nextText = upcomingText(engine: engine)
        return Text("Next: \(nextText)")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .accessibilityLabel("Next stage, \(nextText)")
    }

    private func controlsRow(
        engine: Engine,
        step: Step,
        isManual: Bool,
        primaryTint: Color,
        minHeight: CGFloat
    ) -> some View {
        let isLastStep = engine.upcoming == nil
        let showEndSecondary = coach.paused || (!isManual && isLastStep)

        return HStack(spacing: 5) {
            if showEndSecondary {
                Button("End", action: askToFinish)
                    .buttonStyle(WatchPill(
                        color: RunTheme.darkSurface,
                        text: .red,
                        minHeight: minHeight,
                        dimmed: dimmed,
                        borderColor: .red
                    ))
                    .frame(width: 52)
                    .accessibilityLabel("End run")
                    .accessibilityIdentifier("watch.live.secondaryButton")
            } else {
                Button {
                    if isManual { coach.pause() } else { coach.next() }
                } label: {
                    Image(systemName: isManual ? "pause.fill" : "forward.end.fill")
                }
                .buttonStyle(WatchPill(
                    color: RunTheme.darkSurface,
                    text: .white,
                    minHeight: minHeight,
                    dimmed: dimmed,
                    borderColor: .white
                ))
                .frame(width: 48)
                .accessibilityLabel(isManual ? "Pause" : "Skip interval")
                .accessibilityIdentifier("watch.live.secondaryButton")
            }

            Button {
                if coach.paused || !isManual {
                    coach.pause()
                } else {
                    coach.next()
                }
            } label: {
                if coach.paused {
                    Label("Resume", systemImage: "play.fill")
                } else if isManual {
                    let action = manualActionLabel(engine: engine, step: step, isLastStep: isLastStep)
                    Label(action.title, systemImage: action.symbol)
                } else {
                    Label("Pause", systemImage: "pause.fill")
                }
            }
            .buttonStyle(WatchPill(
                color: primaryTint,
                text: .black,
                minHeight: minHeight,
                dimmed: dimmed,
                borderColor: primaryTint
            ))
            .accessibilityIdentifier("watch.live.primaryButton")
        }
    }

    // MARK: - Page 2: Details, Targets & Controls

    private var detailsPage: some View {
        let liveEngine = coach.engine ?? engine
        let liveStep = liveEngine.current ?? step
        let baseTint = RunTheme.color(for: liveStep.stage)
        let distanceText = RunFormat.distance(liveEngine.meters, miles: paceMiles)
        let elapsedText = RunFormat.clock(liveEngine.elapsed)

        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(liveEngine.plan.name)
                        .font(.headline)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                    Text(contextBadge(engine: liveEngine))
                        .font(.caption2.bold())
                        .foregroundStyle(dimmed ? baseTint.opacity(0.75) : baseTint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                HStack(spacing: 6) {
                    detailTile(title: "Distance", value: distanceText)
                    detailTile(title: "Elapsed", value: elapsedText)
                }

                if liveStep.pace != nil || liveStep.heart != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("TARGETS")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                        if let pace = liveStep.pace {
                            let targetPace = RunFormat.pace(Double(pace), miles: paceMiles)
                            HStack {
                                Text("Pace")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(targetPace) /\(unit)")
                                    .monospacedDigit()
                                    .bold()
                            }
                            .font(.footnote)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Target pace, \(targetPace) per \(paceMiles ? "mile" : "kilometer")")
                        }
                        if let heart = liveStep.heart {
                            HStack {
                                Text("Heart rate")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(heart) bpm")
                                    .monospacedDigit()
                                    .bold()
                            }
                            .font(.footnote)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Target heart rate, \(heart) beats per minute")
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RunTheme.darkSurface, in: RoundedRectangle(cornerRadius: 10))
                }

                if let banner = coach.banner {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(RunTheme.warmup)
                            .accessibilityHidden(true)
                        Text(banner)
                            .font(.caption2)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RunTheme.darkSurface, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityElement(children: .combine)
                }

                Toggle(isOn: $coach.voice) {
                    Label(
                        "Voice",
                        systemImage: coach.voice ? "speaker.wave.2.fill" : "speaker.slash.fill"
                    )
                    .font(.footnote)
                }
                .tint(dimmed ? .gray : RunTheme.lime)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RunTheme.darkSurface, in: RoundedRectangle(cornerRadius: 10))

                #if DEBUG
                debugControls
                #endif

                Button("Finish run", role: .destructive, action: askToFinish)
                    .buttonStyle(WatchPill(
                        color: RunTheme.darkSurface,
                        text: .red,
                        minHeight: 40,
                        dimmed: dimmed,
                        borderColor: .red
                    ))
                    .disabled(coach.busy)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
    }

    private func detailTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.footnote.bold())
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RunTheme.darkSurface, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(value == "—" ? "Unavailable" : value)")
    }

    #if DEBUG
    private var debugControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SIMULATOR")
                .font(.caption2.bold())
                .foregroundStyle(RunTheme.warmup)
            HStack(spacing: 4) {
                ForEach([1.0, 10.0, 60.0], id: \.self) { speed in
                    let selected = abs(coach.sim.speed - speed) < 0.01
                    Button("\(Int(speed))×") {
                        coach.sim.speed = speed
                    }
                    .buttonStyle(WatchPill(
                        color: selected ? RunTheme.warmup : RunTheme.darkSurface,
                        text: selected ? .black : .white,
                        minHeight: 32,
                        font: .caption2.bold(),
                        dimmed: dimmed,
                        borderColor: selected ? RunTheme.warmup : .white
                    ))
                }
            }
            HStack(spacing: 4) {
                Button("Jump -4s") {
                    coach.debugJumpNearStageEnd()
                }
                .buttonStyle(WatchPill(
                    color: RunTheme.darkSurface,
                    text: .white,
                    minHeight: 34,
                    font: .caption2.bold(),
                    dimmed: dimmed,
                    borderColor: .white
                ))
                Button("Next Stage") {
                    coach.debugJumpToNextStage()
                }
                .buttonStyle(WatchPill(
                    color: RunTheme.darkSurface,
                    text: .white,
                    minHeight: 34,
                    font: .caption2.bold(),
                    dimmed: dimmed,
                    borderColor: .white
                ))
            }
        }
        .padding(8)
        .background(RunTheme.darkSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
    }
    #endif

    // MARK: - Formatting & Navigation Helpers

    private func navTitle(engine: Engine) -> String {
        switch engine.phase {
        case .warmup:
            return "Warm-up"
        case .cooldown:
            return "Cooldown"
        case .body, .finished:
            if engine.plan.open {
                return "Free run"
            }
            if engine.totalRounds > 1 {
                return "\(engine.round)/\(engine.totalRounds)"
            }
            return "\(engine.bodyIndex ?? 1)/\(engine.totalBodySteps ?? 1)"
        }
    }

    private func contextBadge(engine: Engine) -> String {
        switch engine.phase {
        case .warmup:
            return "WARM-UP"
        case .cooldown:
            return "COOLDOWN"
        case .body, .finished:
            if engine.plan.open {
                return "FREE RUN"
            }
            if engine.repeatStack.count >= 2,
               let outer = engine.repeatStack.first,
               let inner = engine.repeatStack.last {
                return "SET \(outer.round)/\(outer.totalRounds) · ROUND \(inner.round)/\(inner.totalRounds)"
            }
            if engine.totalRounds > 1 {
                return "ROUND \(engine.round)/\(engine.totalRounds)"
            }
            if let bodyIndex = engine.bodyIndex, let totalBody = engine.totalBodySteps {
                return "STAGE \(bodyIndex)/\(totalBody)"
            }
            return "RUN"
        }
    }

    private func readingText(engine: Engine, step: Step) -> String {
        switch step.trigger {
        case .time(let length):
            return RunFormat.clock(ceil(max(0, Double(length) - engine.seconds)))
        case .manual:
            return RunFormat.clock(engine.seconds)
        case .distance(let length):
            return RunFormat.remainingDistanceNumber(max(0, length - engine.distance), miles: paceMiles)
        }
    }

    private func accessibleReading(_ reading: String, distance: Double, step: Step) -> String {
        if case .distance(let length) = step.trigger {
            return reading + " " + RunFormat.intervalUnit(max(0, length - distance), miles: paceMiles, spoken: true)
        }
        return reading
    }

    private func progressFraction(engine: Engine, step: Step) -> Double {
        switch step.trigger {
        case .time(let length):
            return min(1, max(0, 1 - engine.seconds / max(1, Double(length))))
        case .distance(let length):
            return min(1, max(0, 1 - engine.distance / max(1, length)))
        case .manual:
            return 1
        }
    }

    private func upcomingText(engine: Engine) -> String {
        guard let next = engine.upcoming else { return "Finish run" }
        let title = RunFormat.stageTitle(for: next)
        if next.trigger == .manual {
            return title
        }
        return "\(title) · \(RunFormat.goal(next.trigger, miles: paceMiles))"
    }

    private func manualActionLabel(engine: Engine, step: Step, isLastStep: Bool) -> (title: String, symbol: String) {
        if isLastStep {
            return ("Finish", "checkmark")
        }
        if engine.plan.open {
            return ("Switch", "forward.end.fill")
        }
        if step.stage == .walk {
            return ("Ready", "forward.end.fill")
        }
        return ("Next", "forward.end.fill")
    }

    private func askToFinish() {
        if !coach.paused { coach.pause() }
        confirming = true
    }
}
