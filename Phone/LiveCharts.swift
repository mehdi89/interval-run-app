import SwiftUI
import Charts
import RunCore

struct LiveEffort {
    struct Duration: Identifiable {
        let id: Stage
        let seconds: Double
    }

    let average: Double?
    let previous: Double?
    let durations: [Duration]

    init(engine: Engine, step: Step, currentPace: Double?) {
        // Don't turn an initial GPS fix or a lost signal into a slowdown.
        if currentPace != nil, engine.seconds >= 5, engine.distance >= 3 {
            let pace = engine.seconds * 1000 / engine.distance
            average = LivePace.isPlausible(pace) ? pace : nil
        } else {
            average = nil
        }

        var totals = [step.stage: engine.seconds]
        var match: Double?
        for split in engine.results {
            totals[split.step.stage, default: 0] += split.seconds
            if step.trigger != .manual, split.completed, split.step.stage == step.stage,
               split.step.trigger == step.trigger {
                match = WorkoutMetrics.splitPaceSecondsPerKm(split)
            }
        }
        previous = match.flatMap { LivePace.isPlausible($0) ? $0 : nil }
        durations = [Stage.warmup, .hard, .easy, .walk, .cooldown].compactMap { stage in
            guard let seconds = totals[stage], seconds > 0 else { return nil }
            return Duration(id: stage, seconds: seconds)
        }
    }
}

struct LiveCharts: View {
    let engine: Engine
    let step: Step
    let currentPace: Double?
    let pulses: [RunTrace.Pulse]
    let paused: Bool
    let miles: Bool
    @Environment(\.dynamicTypeSize) private var type

    private var accent: Color { RunTheme.color(for: step.stage) }

    var body: some View {
        let effort = LiveEffort(engine: engine, step: step, currentPace: currentPace)
        VStack(spacing: 12) {
            comparison(effort)
            heart
            timeByEffort(effort.durations)
        }
        .monospacedDigit()
        .padding(.vertical, 4)
    }

    private func comparison(_ effort: LiveEffort) -> some View {
        let fastest = [currentPace, effort.average, effort.previous, step.pace.map(Double.init)]
            .compactMap { $0 }.min() ?? 0
        return VStack(alignment: .leading, spacing: 11) {
            Text("Pace · min/\(RunFormat.unit(miles))").font(.headline)
            if let pace = currentPace {
                paceBar(paused ? "At pause" : "Now", pace, fastest, accent)
            }
            if let average = effort.average {
                paceBar("Interval avg", average, fastest, .white)
            }
            if let previous = effort.previous {
                paceBar("Last " + RunFormat.goal(step.trigger, miles: miles), previous, fastest, .gray)
            }
            if let target = step.pace {
                paceBar("Target", Double(target), fastest, RunTheme.recovery)
            }
            if let pace = currentPace, let target = step.pace {
                Text(RunFormat.paceChange(from: Double(target), to: pace, miles: miles, compareDisplayedValues: true) + " vs target")
                    .font(.subheadline.bold()).foregroundStyle(accent)
            } else if let average = effort.average, let previous = effort.previous {
                Text("Avg · " + RunFormat.paceChange(from: previous, to: average, miles: miles, compareDisplayedValues: true) +
                     " vs last " + RunFormat.goal(step.trigger, miles: miles))
                    .font(.subheadline.bold()).foregroundStyle(accent)
            } else {
                Text(currentPace == nil ? "No current pace reading" : "Longer bars mean faster running")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .trainingCard(RunTheme.darkSurface)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("live.comparison")
    }

    private func paceBar(_ label: String, _ pace: Double, _ fastest: Double, _ color: Color) -> some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Text(label).font(.subheadline.weight(.medium))
                .frame(minWidth: 96, alignment: .leading)
            GeometryReader { geo in
                Capsule().fill(color).frame(width: geo.size.width * (fastest / pace))
            }
            .frame(height: 9).accessibilityHidden(true)
            Text(RunFormat.pace(pace, miles: miles)).font(.headline)
        }
    }

    private var heart: some View {
        VStack(alignment: .leading, spacing: 10) {
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                Text("Heart rate").font(.headline)
                if !type.isAccessibilitySize { Spacer() }
                if let target = step.heart {
                    Text("Target \(target) bpm").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let first = pulses.first, let last = pulses.last {
                let span = last.elapsed - first.elapsed
                let delta = last.bpm.rounded() - first.bpm.rounded()
                let change = delta == 0 ? "Steady" : "\(delta > 0 ? "Up" : "Down") \(RunFormat.whole(abs(delta))) bpm"
                layout {
                    Text("\(RunFormat.whole(last.bpm)) bpm")
                        .font(.system(.title2, design: .rounded, weight: .bold)).foregroundStyle(.pink)
                    if span >= 5 {
                        Text("\(change) in \(Int(span.rounded()))s").font(.subheadline.bold())
                    }
                }
                if pulses.count > 1 {
                    let values = pulses.map(\.bpm)
                    let low = values.min() ?? last.bpm
                    let high = values.max() ?? last.bpm
                    let padding = max(2, (12 - (high - low)) / 2)
                    Chart {
                        ForEach(pulses, id: \.elapsed) { sample in
                            LineMark(x: .value("Time", sample.elapsed), y: .value("BPM", sample.bpm))
                                .lineStyle(StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                        }
                        PointMark(x: .value("Time", last.elapsed), y: .value("BPM", last.bpm))
                    }
                    .foregroundStyle(.pink)
                    .chartXAxis(.hidden).chartYAxis(.hidden)
                    .chartXScale(domain: first.elapsed...last.elapsed, range: .plotDimension(padding: 5))
                    .chartYScale(domain: (low - padding)...(high + padding))
                    .frame(height: 54).accessibilityHidden(true)
                }
            } else {
                Text("No reading for this interval. Heart rate appears with a connected sensor.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .trainingCard(RunTheme.darkSurface)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("live.pulseTrend")
    }

    private func timeByEffort(_ times: [LiveEffort.Duration]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                Text("Time by effort")
                if !type.isAccessibilitySize { Spacer() }
                Text(RunFormat.clock(engine.elapsed))
            }.font(.headline)
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(times) { item in
                        RunTheme.color(for: item.id)
                            .frame(width: geo.size.width * (item.seconds / max(0.001, engine.elapsed)))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 14)
            .accessibilityHidden(true)
            ForEach(times) { item in
                layout {
                    HStack {
                        Circle().fill(RunTheme.color(for: item.id)).frame(width: 9, height: 9)
                        Text(item.id == .hard ? "Hard run" : item.id.title)
                    }
                    if !type.isAccessibilitySize { Spacer() }
                    Text(RunFormat.clock(item.seconds)).bold()
                }.font(.subheadline)
            }
        }
        .trainingCard(RunTheme.darkSurface)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("live.effortTime")
    }
}
