import Foundation
import RunCore

/// Active seconds since the countdown. No coordinates or wall-clock sample dates.
struct RunTrace: Codable, Equatable, Sendable {
    struct Distance: Codable, Equatable, Sendable {
        let elapsed: Double
        let meters: Double
    }
    struct Pulse: Codable, Equatable, Sendable {
        let elapsed: Double
        let bpm: Double
    }
    struct Pause: Codable, Equatable, Sendable {
        let elapsed: Double
        let meters: Double
        let duration: Double
    }

    var distances: [Distance] = []
    var pulses: [Pulse] = []
    var pauses: [Pause] = []
    var energyAtSplit: [Double?] = []

    /// Last continuous minute of the current effort. Keep older and delayed
    /// readings for the saved report without showing them as live readings.
    func recentPulses(elapsed: Double, intervalSeconds: Double) -> [Pulse] {
        let start = elapsed - min(60, intervalSeconds)
        let resumed = pauses.last?.elapsed ?? -.infinity
        var end = elapsed
        var window: [Pulse] = []
        for pulse in pulses.reversed() {
            guard pulse.elapsed <= elapsed else { continue }
            guard pulse.elapsed >= start, pulse.elapsed > resumed, end - pulse.elapsed <= 20 else { break }
            guard pulse.elapsed != window.last?.elapsed else { continue }
            window.append(pulse)
            end = pulse.elapsed
        }
        return window.reversed()
    }

    mutating func measure(_ engine: Engine) {
        guard engine.meters > (distances.last?.meters ?? 0),
              engine.elapsed - (distances.last?.elapsed ?? 0) >= 2 else { return }
        distances.append(Distance(elapsed: engine.elapsed, meters: engine.meters))
    }
}

struct ReportInterval: Identifiable {
    struct Segment: Identifiable {
        let id: Double
        let end: Double
        let pace: Double
    }
    struct Recovery {
        let first: Double
        let last: Double
        var drop: Double { first - last }
    }

    let id: Int
    let number: Int
    let split: Split
    let segments: [Segment]
    let recovery: Recovery?
    var stage: Stage { split.step.stage }
    var pace: Double? { WorkoutMetrics.splitPaceSecondsPerKm(split) }
    var label: String {
        switch stage {
        case .hard: "Hard \(number)"
        case .easy: "Easy \(number)"
        case .walk: "Walk \(number)"
        case .warmup, .cooldown: stage.title
        }
    }

    init(id: Int, number: Int, split: Split, start: Double, meters: Double,
         distances: ArraySlice<RunTrace.Distance>, pulses: ArraySlice<RunTrace.Pulse>) {
        self.id = id
        self.number = number
        self.split = split
        let end = start + split.seconds
        // Compare observed endpoints near either edge. A single reading or a stale
        // mid-interval pair cannot describe recovery over the whole jog.
        let margin = min(15, split.seconds / 3)
        if split.completed, split.step.stage == .easy || split.step.stage == .walk,
           let a = pulses.first, let b = pulses.last, b.elapsed > a.elapsed,
           a.elapsed <= start + margin, b.elapsed >= end - margin,
           a.bpm.isFinite, b.bpm.isFinite, a.bpm > 0, b.bpm > 0 {
            recovery = Recovery(first: a.bpm, last: b.bpm)
        } else {
            recovery = nil
        }

        // Use measured windows, never interpolate fictitious samples across a gap.
        var windows: [Segment] = []
        var t = start
        var d = meters
        let width = min(30, max(10, split.seconds / 3))
        func append(until time: Double, distance: Double) {
            let elapsed = time - t
            let movement = distance - d
            if movement > 0, elapsed > 0, elapsed <= width * 1.6 {
                let pace = elapsed * 1000 / movement
                if pace.isFinite { windows.append(Segment(id: t - start, end: time - start, pace: pace)) }
            }
            t = time
            d = distance
        }
        for point in distances where point.elapsed - t >= width && end - point.elapsed >= width / 2 {
            append(until: point.elapsed, distance: point.meters)
        }
        append(until: end, distance: meters + split.meters)
        segments = windows.count > 1 ? windows : []
    }
}

extension Record {
    var metrics: WorkoutMetrics { WorkoutMetrics(engine: engine, splitHeartRates: heart) }

    var progressPace: Double? {
        guard engine.completedAsPlanned else { return nil }
        if engine.plan.open || engine.plan.expectedHardCount > 0 { return metrics.averageHardPace }
        // An easy-only or walking routine has no hard efforts to compare.
        guard engine.results.allSatisfy({ WorkoutMetrics.splitPaceSecondsPerKm($0) != nil }) else { return nil }
        return engine.elapsed * 1000 / engine.meters
    }

    var comparable: Bool { progressPace != nil }

    func sameWorkout(as other: Record) -> Bool {
        isSimulated == other.isSimulated && engine.plan.comparisonID == other.engine.plan.comparisonID
            && engine.plan.matches(other.engine.plan)
    }

    func matching(_ records: [Record]) -> [Record] {
        records.filter { $0.date <= date && sameWorkout(as: $0) && $0.comparable }
            .sorted { $0.date < $1.date }
    }

    var intervals: [ReportInterval] {
        var counts: [Stage: Int] = [:]
        var elapsed = 0.0, meters = 0.0
        var distances = trace.distances[...]
        var pulses = trace.pulses[...]
        return engine.results.enumerated().map { index, split in
            let end = elapsed + split.seconds
            let points = distances.prefix { $0.elapsed < end }
            let beats = pulses.prefix { $0.elapsed < end }
            counts[split.step.stage, default: 0] += 1
            defer {
                distances = distances.dropFirst(points.count)
                pulses = pulses.dropFirst(beats.count)
                elapsed = end
                meters += split.meters
            }
            return ReportInterval(id: index, number: counts[split.step.stage, default: 1],
                                  split: split, start: elapsed, meters: meters,
                                  distances: points, pulses: beats)
        }
    }
}

struct WorkoutProgress {
    let runs: [Record]
    let first: Double
    let last: Double

    init?(plan: Plan, history: [Record]) {
        let candidates = history.filter { $0.engine.plan.comparisonID == plan.comparisonID && plan.matches($0.engine.plan) }
        let real = candidates.filter { !$0.isSimulated }
        #if DEBUG
        let source = real.isEmpty ? candidates : real
        #else
        let source = real
        #endif
        runs = source.filter(\.comparable).sorted { $0.date < $1.date }
        guard let start = runs.first?.progressPace, let end = runs.last?.progressPace else { return nil }
        first = start
        last = end
    }

    var simulated: Bool { runs.first?.isSimulated == true }

    func summary(miles: Bool) -> String {
        let prefix = simulated ? "Simulated · " : ""
        if runs.count == 1 {
            return prefix + "First run · \(RunFormat.pace(first, miles: miles))/\(RunFormat.unit(miles))"
        }
        return prefix + RunFormat.paceChange(from: first, to: last, miles: miles) + " · \(runs.count) runs"
    }
}
