import SwiftUI
import RunCore

// A clockwise stadium with the start point fixed at twelve o'clock.
private struct Track: Shape {
    func path(in rect: CGRect) -> Path {
        let r = min(rect.height, rect.width) / 2
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.midY), radius: r,
                 startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.midY), radius: r,
                 startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

private struct Dial: View {
    let engine: Engine
    let step: Step
    let accent: Color
    let frozen: Bool
    let compact: Bool
    let miles: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var remaining: Double {
        switch step.trigger {
        case .time(let seconds): return max(0, Double(seconds) - engine.seconds)
        case .distance(let meters): return max(0, meters - engine.distance)
        case .manual: return engine.seconds
        }
    }

    private var fraction: CGFloat {
        switch step.trigger {
        case .time(let seconds): return CGFloat(min(1, remaining / max(1, Double(seconds))))
        case .distance(let meters): return CGFloat(min(1, remaining / max(1, meters)))
        case .manual: return 1
        }
    }

    private var distanceMode: Bool {
        if case .distance = step.trigger { return true }
        return false
    }

    private var reading: String {
        if distanceMode {
            return RunFormat.remainingDistanceNumber(remaining, miles: miles) + " " + RunFormat.intervalUnit(remaining, miles: miles)
        }
        return RunFormat.clock(step.trigger == .manual ? remaining : ceil(remaining))
    }

    private var accessibleReading: String {
        if distanceMode {
            return RunFormat.remainingDistanceNumber(remaining, miles: miles) + " " + RunFormat.intervalUnit(remaining, miles: miles, spoken: true)
        }
        return reading
    }

    var body: some View {
        ZStack {
            Track()
                .stroke(.white.opacity(0.15), lineWidth: 9)
                .accessibilityHidden(true)
            Track()
                .stroke(.white.opacity(0.38), style: StrokeStyle(lineWidth: 5, dash: [1, 7]))
                .padding(12)
                .accessibilityHidden(true)
            Track()
                .trim(from: 0, to: fraction)
                .stroke(
                    accent,
                    style: StrokeStyle(
                        lineWidth: 9,
                        lineCap: .round,
                        dash: step.trigger == .manual ? [8, 14] : []
                    )
                )
                .animation(reduce || frozen ? nil : .linear(duration: 0.2), value: fraction)
                .animation(reduce ? nil : .easeInOut(duration: 0.35), value: accent)
                .accessibilityHidden(true)

            VStack(spacing: compact ? 0 : 2) {
                Text(reading)
                    .font(.system(size: compact ? 80 : 100, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.32)
                    .contentTransition(reduce ? .identity : .numericText(countsDown: step.trigger != .manual))
                    .animation(reduce ? nil : .easeOut(duration: 0.23), value: reading)
                    .accessibilityLabel(step.trigger == .manual ? "Interval elapsed" : "Remaining")
                    .accessibilityValue(accessibleReading)
                    .accessibilityIdentifier("live.dialValue")

                if step.trigger == .manual {
                    Text("ELAPSED")
                        .font(.caption2.bold())
                        .tracking(1.4)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 28)
        }
        .padding(5)
        .aspectRatio(1.78, contentMode: .fit)
    }
}

struct LiveView: View {
    @ObservedObject var coach: Coach
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("paceMiles") private var paceMiles = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var confirming = false
    @State private var viewingCharts = false
    @State private var resumeAfterCancel = false
    @State private var popped = false
    #if DEBUG
    @State private var showDebugControls = false
    #endif

    private var unit: String { RunFormat.unit(paceMiles) }
    private var motion: Animation? { reduce ? nil : .easeInOut(duration: 0.28) }

    var body: some View {
        GeometryReader { bounds in
            let compact = bounds.size.height < 700
            Group {
                if coach.busy && coach.countdown != nil {
                    preparingView
                } else if let count = coach.countdown {
                    preparation(count, bounds: bounds)
                } else if let engine = coach.engine, let step = engine.current {
                    let color = coach.paused ? Color.white : RunTheme.color(for: step.stage)
                    let dialWidth = compact
                        ? min(340, max(210, bounds.size.height * 0.36))
                        : min(390, max(230, bounds.size.height * 0.45))

                    VStack(spacing: compact ? 6 : 10) {
                        header(engine)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)

                        #if DEBUG
                        if coach.isSimulating {
                            SimulatorHUD(
                                coach: coach,
                                sim: coach.sim,
                                expanded: $showDebugControls
                            )
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        }
                        #endif

                        if let banner = coach.banner {
                            bannerPill(banner)
                        }

                        ScrollViewReader { proxy in
                            GeometryReader { viewport in
                                ScrollView {
                                    VStack(spacing: 0) {
                                        VStack(spacing: compact ? 6 : 10) {
                                            Spacer(minLength: 0)
                                            stageTitle(engine, step, color, compact: compact)
                                                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                                            Spacer(minLength: 0)
                                            Dial(
                                                engine: engine,
                                                step: step,
                                                accent: color,
                                                frozen: coach.paused,
                                                compact: compact,
                                                miles: paceMiles
                                            )
                                            .frame(maxWidth: min(dialWidth, max(195, viewport.size.height * 0.60)))
                                            if typeSize.isAccessibilitySize {
                                                pacePanel(engine, compact: compact)
                                                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                                            }
                                            upcoming(engine, step)
                                            Spacer(minLength: 0)
                                            metrics(engine, compact: compact)
                                            Spacer(minLength: 0)
                                        }
                                        .frame(maxWidth: .infinity, minHeight: viewport.size.height)
                                        .id("dial")
                                        LiveCharts(engine: engine, step: step, currentPace: coach.pace,
                                                   pulses: coach.intervalPulses, paused: coach.paused, miles: paceMiles)
                                            .frame(minHeight: viewport.size.height, alignment: .top)
                                            .onGeometryChange(for: Bool.self) { [height = viewport.size.height] chart in
                                                // Dynamic Type can push the charts several screens below the dial.
                                                chart.frame(in: .scrollView).minY < height * 0.35
                                            } action: { showsCharts in
                                                viewingCharts = showsCharts
                                            }
                                            .id("charts")
                                    }
                                }
                                .scrollIndicators(.hidden)
                            }

                            Button {
                                withAnimation(motion) {
                                    proxy.scrollTo(viewingCharts ? "dial" : "charts", anchor: .top)
                                }
                            } label: {
                                let title = viewingCharts ? chartContext(engine, step) : "Live charts"
                                Label(title, systemImage: viewingCharts ? "chevron.up" : "chevron.down")
                                    .font(.subheadline.bold().monospacedDigit())
                                    .foregroundStyle(color)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(viewingCharts ? "Back to dial, " + chartContext(engine, step) : "Live charts")
                            .accessibilityIdentifier(viewingCharts ? "live.backToDial" : "live.showCharts")
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        }

                        actions(engine, step, color, compact: compact)
                            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
                    .animation(motion, value: coach.paused)
                    .animation(motion, value: coach.banner)
                } else {
                    ProgressView("Saving run…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(.white)
        .background(RunTheme.activeBackground.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled()
        .alert("Finish this run?", isPresented: $confirming) {
            if let engine = coach.engine, engine.plan.cooldown > 0, engine.phase != .cooldown {
                Button("Start cooldown") { coach.cooldown() }
            }
            Button("Finish run", role: .destructive) { coach.finish() }
            Button("Cancel", role: .cancel) {
                if resumeAfterCancel && coach.paused { coach.pause() }
            }
        } message: {
            Text("Your completed intervals and partial effort will appear in History.")
        }
    }

    private func chartContext(_ engine: Engine, _ step: Step) -> String {
        let value: String
        switch step.trigger {
        case .time(let duration): value = RunFormat.clock(ceil(max(0, Double(duration) - engine.seconds)))
        case .distance(let meters):
            let remaining = max(0, meters - engine.distance)
            value = RunFormat.remainingDistanceNumber(remaining, miles: paceMiles) + " " + RunFormat.intervalUnit(remaining, miles: paceMiles)
        case .manual: value = RunFormat.clock(engine.seconds)
        }
        return (coach.paused ? "Paused" : RunFormat.stageTitle(for: step)) + " · " + value
    }

    private func askToFinish() {
        resumeAfterCancel = !coach.paused
        if !coach.paused { coach.pause() }
        confirming = true
    }

    private var preparingView: some View {
        VStack(spacing: 24) {
            Spacer()
            ProgressView("Preparing sensors…")
                .tint(RunTheme.lime)
            Spacer()
            Button("Cancel") { coach.cancelPreparation() }
                .buttonStyle(.bordered)
                .controlSize(.extraLarge)
                .accessibilityIdentifier("live.cancelCountdownButton")
        }
        .padding()
    }

    private func preparation(_ count: Int, bounds: GeometryProxy) -> some View {
        let countFontSize = min(200, max(108, bounds.size.height * 0.27))
        return VStack(spacing: 16) {
            Text(coach.engine?.plan.name ?? "Get ready")
                .font(.title2.bold())
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Spacer()
            Text("\(count)")
                .font(.system(size: countFontSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.45)
                .lineLimit(1)
                .foregroundStyle(RunTheme.lime)
                .scaleEffect(popped || reduce ? 1 : 0.72)
                .opacity(popped || reduce ? 1 : 0)
                .id(count)
                .transition(reduce ? .identity : .scale(scale: 0.72).combined(with: .opacity))
                .accessibilityIdentifier("live.countdownValue")
                .onAppear {
                    popped = false
                    withAnimation(reduce ? nil : .spring(response: 0.34, dampingFraction: 0.68)) {
                        popped = true
                    }
                }
                .onChange(of: count) { _, _ in
                    guard !reduce else {
                        popped = true
                        return
                    }
                    popped = false
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.68)) {
                        popped = true
                    }
                }
            Spacer()
            if let step = coach.engine?.current {
                VStack(spacing: 4) {
                    Text("FIRST UP")
                        .font(.caption.bold())
                        .tracking(1.2)
                        .foregroundStyle(.secondary)
                    Text(RunFormat.stageTitle(for: step))
                        .font(.largeTitle.bold())
                        .minimumScaleFactor(0.65)
                        .lineLimit(1)
                    Text(RunFormat.goal(step.trigger, miles: paceMiles))
                        .font(.title2)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
            Spacer()
            Button("Cancel") { coach.cancelPreparation() }
                .buttonStyle(.bordered)
                .controlSize(.extraLarge)
                .accessibilityIdentifier("live.cancelCountdownButton")
        }
        .animation(reduce ? nil : .spring(response: 0.34, dampingFraction: 0.72), value: count)
        .padding()
    }

    private func header(_ engine: Engine) -> some View {
        HStack {
            Button(action: askToFinish) {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(PressFeedbackButtonStyle(scale: 0.94, pressedOpacity: 0.8))
            .accessibilityLabel("Finish run")
            .accessibilityIdentifier("live.closeButton")

            Spacer()

            Text(engine.plan.name)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.65)

            Spacer()

            Button { coach.voice.toggle() } label: {
                Image(systemName: coach.voice ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(PressFeedbackButtonStyle(scale: 0.94, pressedOpacity: 0.8))
            .accessibilityLabel(coach.voice ? "Mute voice" : "Enable voice")
            .accessibilityIdentifier("live.voiceButton")
        }
    }

    private func bannerPill(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                coach.banner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.bold())
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss notice")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(RunTheme.darkSurface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(.white.opacity(0.14), lineWidth: 0.5)
        )
        .transition(reduce ? .identity : .move(edge: .top).combined(with: .opacity))
    }

    private func stageTitle(_ engine: Engine, _ step: Step, _ color: Color, compact: Bool) -> some View {
        let label = RunFormat.stageTitle(for: step)
        let inBody = engine.phase == .body
        let stack = engine.repeatStack

        return VStack(spacing: compact ? 5 : 8) {
            if coach.paused {
                Text("PAUSED")
                    .font(.caption.bold())
                    .tracking(1.4)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(.white, in: Capsule())
                    .transition(reduce ? .identity : .scale(scale: 0.85).combined(with: .opacity))
                    .accessibilityIdentifier("live.pausedBadge")
            }

            if inBody {
                if engine.plan.open {
                    Text("FREE RUN")
                        .font(.caption.bold())
                        .tracking(1.2)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("live.roundLabel")
                } else if stack.count > 1, let outer = stack.first, let inner = stack.last {
                    if inner.totalRounds > 1 && inner.totalRounds <= 20 {
                        roundCapsules(current: inner.round, total: inner.totalRounds, color: color)
                    }
                    Text("SET \(outer.round) / \(outer.totalRounds) · ROUND \(inner.round) / \(inner.totalRounds)")
                        .font(.caption.bold())
                        .tracking(1.1)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(reduce ? .identity : .numericText())
                        .accessibilityIdentifier("live.roundLabel")
                } else if engine.totalRounds > 1 {
                    if engine.totalRounds <= 20 {
                        roundCapsules(current: engine.round, total: engine.totalRounds, color: color)
                    }
                    Text("ROUND \(engine.round) / \(engine.totalRounds)")
                        .font(.caption.bold())
                        .tracking(1.2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(reduce ? .identity : .numericText())
                        .accessibilityIdentifier("live.roundLabel")
                } else if engine.totalRounds == 1,
                          let idx = engine.bodyIndex,
                          let total = engine.totalBodySteps,
                          total > 1 {
                    Text("STAGE \(idx) / \(total)")
                        .font(.caption.bold())
                        .tracking(1.2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(reduce ? .identity : .numericText())
                        .accessibilityIdentifier("live.roundLabel")
                }
            }

            Text(label)
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .id("\(engine.index)-\(step.stage.rawValue)")
                .transition(reduce ? .identity : .move(edge: .bottom).combined(with: .opacity))
                .animation(reduce ? nil : .easeInOut(duration: 0.35), value: color)
                .accessibilityIdentifier("live.stageTitle")

            if let pace = step.pace {
                Text("Target \(RunFormat.pace(Double(pace), miles: paceMiles)) /\(unit)")
                    .font(.subheadline)
                    .monospacedDigit()
            }
            if let hr = step.heart {
                Text("Target \(hr) bpm")
                    .font(.subheadline)
                    .monospacedDigit()
            }
        }
        .animation(motion, value: engine.index)
        .animation(motion, value: coach.paused)
    }

    private func roundCapsules(current: Int, total: Int, color: Color) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<total, id: \.self) { i in
                Capsule()
                    .fill(i < current ? color : .white.opacity(0.18))
                    .frame(maxWidth: 40, maxHeight: 5)
            }
        }
        .frame(maxWidth: 246)
        .frame(height: 5)
        .animation(reduce ? nil : .easeInOut(duration: 0.3), value: current)
        .animation(reduce ? nil : .easeInOut(duration: 0.35), value: color)
        .accessibilityHidden(true)
    }

    private func upcoming(_ engine: Engine, _ step: Step) -> some View {
        let nextDescription: String
        if let next = engine.upcoming {
            let title = RunFormat.stageTitle(for: next)
            nextDescription = next.trigger == .manual ? title : "\(title) · \(RunFormat.goal(next.trigger, miles: paceMiles))"
        } else {
            nextDescription = "Finish run"
        }

        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            Text(typeSize.isAccessibilitySize ? "NEXT" : "NEXT ·")
                .font(.caption.bold())
                .tracking(1.1)
                .foregroundStyle(.secondary)
            Text(nextDescription)
                .font(.headline)
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(0.75)
                .id("\(engine.index)-\(nextDescription)")
                .transition(reduce ? .identity : .opacity)
        }
        .animation(motion, value: engine.index)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Next: \(nextDescription)")
        .accessibilityIdentifier("live.upcomingLabel")
    }

    private func metrics(_ engine: Engine, compact: Bool) -> some View {
        let heartText = RunFormat.whole(coach.bpm)
        let distanceText = RunFormat.distanceNumber(engine.meters, miles: paceMiles)
        let elapsedText = RunFormat.clock(engine.elapsed)

        let distUnitSpoken = paceMiles ? "miles" : "kilometers"

        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 6))
        return VStack(spacing: compact ? 8 : 12) {
            Divider()
            if !typeSize.isAccessibilitySize {
                pacePanel(engine, compact: compact)
                Divider()
            }
            layout {
                metric(
                    label: "Heart rate",
                    value: heartText,
                    spokenLabel: "Heart rate",
                    spokenValue: heartText == "—" ? "No data" : "\(heartText) beats per minute",
                    heart: true,
                    compact: compact
                )
                Divider()
                metric(
                    label: "Distance · \(unit)",
                    value: distanceText,
                    spokenLabel: "Distance",
                    spokenValue: distanceText == "—" ? "No data" : "\(distanceText) \(distUnitSpoken)",
                    compact: compact
                )
                Divider()
                metric(
                    label: "Elapsed",
                    value: elapsedText,
                    spokenLabel: "Total elapsed",
                    spokenValue: elapsedText,
                    compact: compact
                )
            }
            Divider()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func pacePanel(_ engine: Engine, compact: Bool) -> some View {
        let trace = coach.livePace
        let tint = RunTheme.color(for: engine.current?.stage ?? .hard)
        let value = RunFormat.pace(trace.current, miles: paceMiles)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 18))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(coach.paused ? "LAST" : "LIVE") PACE / \(unit.uppercased())")
                    .font(.caption2.bold())
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(minWidth: compact ? 92 : 108, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(coach.paused ? "Last" : "Current") pace per \(paceMiles ? "mile" : "kilometer")")
            .accessibilityValue(trace.current == nil ? "Unavailable" : value)
            .accessibilityIdentifier("live.currentPace")

            VStack(spacing: 4) {
                paceCaption(engine, trace: trace)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(maxWidth: .infinity, alignment: .leading)
                LivePaceChart(pace: trace, tint: tint, miles: paceMiles)
                    .frame(height: compact ? 34 : 45)
            }
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func paceCaption(_ engine: Engine, trace: LivePace) -> some View {
        if trace.easing(stage: engine.current?.stage ?? .walk, elapsed: engine.elapsed, paused: coach.paused) {
            Text("Pace easing · Find your rhythm")
                .foregroundStyle(RunTheme.lime)
                .accessibilityIdentifier("live.paceNudge")
        } else if let first = trace.points.first, let current = trace.current, trace.span >= 1 {
            let change = ((first.secondsPerKm - current) * RunFormat.multiplier(paceMiles)).rounded()
            HStack(spacing: 4) {
                Text("Last \(Int(trace.span.rounded()))s")
                Spacer(minLength: 2)
                if change == 0 {
                    Text("Steady")
                } else {
                    Text("\(Int(abs(change)))s/\(unit) \(change > 0 ? "faster" : "slower")")
                }
            }
            .accessibilityHidden(true)
        } else if !coach.paceAvailable {
            Text("Timer only · Pace unavailable")
        } else if coach.paused {
            Text(trace.current == nil ? "No pace recorded yet" : "Pace at pause")
        } else {
            Text(trace.current == nil ? "Waiting for movement" : "Building pace chart")
        }
    }

    private func metric(
        label: String,
        value: String,
        spokenLabel: String,
        spokenValue: String,
        heart: Bool = false,
        compact: Bool
    ) -> some View {
        VStack(spacing: 3) {
            Text(label.uppercased())
                .tracking(1)
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
            HStack(spacing: 5) {
                if heart {
                    Image(systemName: "heart.fill")
                        .font(compact ? .body : .title3)
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                }
                Text(value)
                    .font(compact ? .title2.bold() : .title.bold())
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .contentTransition(reduce ? .identity : .numericText())
                    .animation(reduce ? nil : .easeOut(duration: 0.2), value: value)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityValue(spokenValue)
    }

    @ViewBuilder
    private func actionLabel(_ title: String, icon: String) -> some View {
        if typeSize.isAccessibilitySize {
            Text(title).padding(.horizontal, 6)
        } else {
            Label(title, systemImage: icon).padding(.horizontal, 12)
        }
    }

    private func actions(_ engine: Engine, _ step: Step, _ color: Color, compact: Bool) -> some View {
        let manual = step.trigger == .manual && !coach.paused
        let isManualFinal = manual && engine.upcoming == nil
        let finish = coach.paused || (!manual && engine.upcoming == nil)

        let primaryTitle: String
        let primaryIcon: String
        if manual {
            if isManualFinal {
                primaryTitle = "Finish"
                primaryIcon = "checkmark"
            } else {
                primaryTitle = engine.plan.open ? "Switch" : (step.stage == .walk ? "Ready" : "Next")
                primaryIcon = "forward.end.fill"
            }
        } else {
            primaryTitle = coach.paused ? "Resume" : "Pause"
            primaryIcon = coach.paused ? "play.fill" : "pause.fill"
        }

        let secondaryTitle = finish ? "Finish" : (manual ? "Pause" : "Skip")
        let secondaryIcon = finish ? "stop.fill" : (manual ? "pause.fill" : "forward.end.fill")
        let buttonHeight: CGFloat = compact ? 56 : 66

        return HStack(spacing: 12) {
            Button {
                if manual { coach.next() } else { coach.pause() }
            } label: {
                actionLabel(primaryTitle, icon: primaryIcon)
                    .frame(maxWidth: .infinity, minHeight: buttonHeight)
                    .background(color, in: Capsule())
                    .foregroundStyle(.black)
                    .animation(reduce ? nil : .easeInOut(duration: 0.35), value: color)
            }
            .buttonStyle(PressFeedbackButtonStyle(scale: 0.97, pressedOpacity: 0.85))
            .accessibilityIdentifier("live.primaryButton")

            Button {
                if finish { askToFinish() } else if manual { coach.pause() } else { coach.next() }
            } label: {
                actionLabel(secondaryTitle, icon: secondaryIcon)
                    .frame(maxWidth: .infinity, minHeight: buttonHeight)
                    .background(.white.opacity(0.1), in: Capsule())
                    .foregroundStyle(finish ? Color.red : .white)
            }
            .buttonStyle(PressFeedbackButtonStyle(scale: 0.97, pressedOpacity: 0.85))
            .accessibilityIdentifier("live.secondaryButton")
        }
        .font(.title3.bold())
        .lineLimit(1)
        .minimumScaleFactor(0.4)
        .disabled(coach.busy)
    }
}

#if DEBUG
private struct SimulatorHUD: View {
    @ObservedObject var coach: Coach
    @ObservedObject var sim: SimulatorEnvironment
    @Binding var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    private let speeds: [Double] = [1, 10, 60]

    var body: some View {
        VStack(spacing: 8) {
            Button {
                withAnimation(reduce ? nil : .easeInOut(duration: 0.2)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.caption2.bold())
                    Text("SIMULATED · \(Int(sim.speed))×")
                        .font(.caption2.bold())
                        .tracking(0.9)
                        .monospacedDigit()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.bold())
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color(red: 1.0, green: 0.76, blue: 0.22), in: Capsule())
            }
            .buttonStyle(PressFeedbackButtonStyle(scale: 0.96, pressedOpacity: 0.85))
            .accessibilityIdentifier("live.simulatedBadge")

            if expanded {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(speeds, id: \.self) { speed in
                            let active = Int(sim.speed) == Int(speed)
                            Button("\(Int(speed))×") {
                                sim.speed = speed
                            }
                            .font(.caption.bold())
                            .monospacedDigit()
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(active ? RunTheme.lime : RunTheme.darkSurface, in: Capsule())
                            .foregroundStyle(active ? .black : .white)
                        }

                        Button("-4s") {
                            coach.debugJumpNearStageEnd()
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RunTheme.darkSurface, in: Capsule())
                        .foregroundStyle(.white)

                        Button("Next") {
                            coach.debugJumpToNextStage()
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RunTheme.darkSurface, in: Capsule())
                        .foregroundStyle(.white)

                        Button(sim.isMoving ? "GPS On" : "GPS Off") {
                            sim.isMoving.toggle()
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(sim.isMoving ? Color.green.opacity(0.28) : Color.red.opacity(0.28), in: Capsule())
                        .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)
                .transition(reduce ? .identity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}
#endif
