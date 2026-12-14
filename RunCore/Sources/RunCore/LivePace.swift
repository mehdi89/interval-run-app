/// Disposable, interval-local display data. Never used to score or save a run.
public struct LivePace: Sendable {
    public struct Point: Equatable, Sendable {
        public let elapsed: Double
        public let secondsPerKm: Double
        fileprivate let fromDistance: Bool
    }

    public private(set) var points: [Point] = []
    public var current: Double? { points.last?.secondsPerKm }
    public var span: Double { (points.last?.elapsed ?? 0) - (points.first?.elapsed ?? 0) }

    private let start: Double
    private typealias Distance = (elapsed: Double, meters: Double)
    private var distances: [Distance]
    private var beganWithBatch = false
    private var lastSpeed: Double?

    public init(elapsed: Double = 0, meters: Double = 0) {
        start = elapsed
        distances = [(elapsed, meters)]
    }

    /// Both timestamps are in active workout seconds. Heart-only callbacks
    /// cannot refresh a previous speed or add a point to the chart.
    public mutating func record(elapsed: Double, meters: Double, secondsPerKm: Double? = nil,
                                speedAge: Double = 0, distanceAge: Double = 0) {
        guard elapsed.isFinite, elapsed >= start else { return }
        let distanceTime = elapsed - distanceAge
        let fallback = distancePace(at: distanceTime, meters: meters, age: distanceAge)
        let speedTime = elapsed - speedAge
        if let pace = secondsPerKm, Self.isPlausible(pace), (0...15).contains(speedAge),
           speedTime >= start, speedTime > (lastSpeed ?? -.infinity) {
            lastSpeed = speedTime
            append(pace, at: speedTime, fromDistance: false)
        }
        if let fallback, distanceTime - (lastSpeed ?? -.infinity) > 3 {
            append(fallback, at: distanceTime, fromDistance: true)
        }
    }

    public mutating func expire(at elapsed: Double) {
        if let last = points.last, elapsed - last.elapsed > 15 {
            points.removeAll(keepingCapacity: true)
        }
    }

    /// Shared bounds for live readings and the repeat used for comparison, in seconds per kilometre.
    public static func isPlausible(_ pace: Double) -> Bool {
        pace.isFinite && pace >= 1000 / 12.0 && pace <= 3600
    }

    private mutating func distancePace(at time: Double, meters: Double, age: Double) -> Double? {
        guard age.isFinite, age >= 0, meters.isFinite, let previous = distances.last,
              meters > previous.meters else { return nil }
        // A delayed total measured before this effort belongs in the starting
        // distance, never in the numerator of this effort's speed.
        if time <= start, previous.elapsed == start {
            distances = [(start, meters)]
            return nil
        }
        guard time >= previous.elapsed else { return nil }

        let interval = time - previous.elapsed
        if age > 15 || interval > (previous.elapsed == start ? 25 : 20) {
            distances = [(time, meters)]
            beganWithBatch = false
            return nil
        }
        // Use the interval anchor for a late first fix. Otherwise require
        // two slow deliveries separated only by a short burst. Restart the
        // rolling window even if there is no usable pace across this gap.
        if interval > 8 {
            let burstStart = distances.first ?? previous
            let burstDuration = previous.elapsed - burstStart.elapsed
            let repeated = beganWithBatch && burstDuration < 4
            distances = [(time, meters)]
            beganWithBatch = true
            guard previous.elapsed == start || repeated else { return nil }
            // Timing alone cannot separate a dropout from batched delivery.
            // When there is movement inside a burst, require the average
            // speed over the gap to be within a factor of two of that speed.
            if burstDuration > 0 {
                let burstSpeed = (previous.meters - burstStart.meters) / burstDuration
                let gapSpeed = (meters - previous.meters) / interval
                guard gapSpeed >= burstSpeed / 2, gapSpeed <= burstSpeed * 2 else { return nil }
            }
            return measuredPace(from: previous, to: (time, meters))
        }
        distances.removeAll { time - $0.elapsed > 26 }
        if previous.elapsed.rounded(.down) == time.rounded(.down), previous.elapsed != start {
            distances.removeLast()
        }
        distances.append((time, meters))
        let first = distances.first { time - $0.elapsed <= 10 } ?? previous
        return measuredPace(from: first, to: (time, meters))
    }

    private func measuredPace(from first: Distance, to last: Distance) -> Double? {
        let dt = last.elapsed - first.elapsed
        let delta = last.meters - first.meters
        guard dt >= 4, delta >= 3 else { return nil }
        let pace = 1000 * dt / delta
        return Self.isPlausible(pace) ? pace : nil
    }

    private mutating func append(_ pace: Double, at time: Double, fromDistance: Bool) {
        if let last = points.last {
            guard time >= last.elapsed else { return }
            if time - last.elapsed > 8 {
                points.removeAll(keepingCapacity: true)
            } else if last.elapsed.rounded(.down) == time.rounded(.down) {
                points.removeLast()
            }
        }
        points.removeAll { time - $0.elapsed > 60 }
        points.append(Point(elapsed: time, secondsPerKm: pace, fromDistance: fromDistance))
    }

    /// Compare the preceding 12 seconds with two consecutive six-second
    /// windows. A single spike, a gap or a recovery never earns a nudge.
    public func easing(stage: Stage, elapsed: Double, paused: Bool) -> Bool {
        guard stage == .hard, !paused, span >= 23, let last = points.last,
              elapsed - last.elapsed <= 4 else { return false }
        let recent = points.filter { last.elapsed - $0.elapsed < 24 }
        guard zip(recent, recent.dropFirst()).allSatisfy({ $1.elapsed - $0.elapsed <= 4 }) else { return false }
        // Overlapping rolling averages can spread one blip across both
        // windows. Check disjoint raw distance deltas in that case.
        if recent.contains(where: { $0.fromDistance }) {
            func nearest(_ age: Double) -> Distance? {
                let target = last.elapsed - age
                let match = distances.min { abs($0.elapsed - target) < abs($1.elapsed - target) }
                guard let match, abs(match.elapsed - target) <= 2 else { return nil }
                return match
            }
            guard let a = nearest(24), let b = nearest(12), let c = nearest(6), let d = nearest(0),
                  let baseline = measuredPace(from: a, to: b),
                  let middle = measuredPace(from: b, to: c),
                  let latest = measuredPace(from: c, to: d) else { return false }
            return sustained(baseline, middle, latest)
        }
        func sustained(_ baseline: Double, _ middle: Double, _ latest: Double) -> Bool {
            let threshold = baseline + max(12, baseline * 0.06)
            return middle >= threshold && latest >= threshold && last.secondsPerKm >= threshold
        }
        func median(_ range: Range<Double>, minimum: Int) -> Double? {
            let values = recent.filter { range.contains(last.elapsed - $0.elapsed) }.map(\.secondsPerKm).sorted()
            guard values.count >= minimum else { return nil }
            return values[(values.count - 1) / 2]
        }
        guard let baseline = median(12..<24, minimum: 4),
              let middle = median(6..<12, minimum: 2),
              let latest = median(0..<6, minimum: 2) else { return false }
        return sustained(baseline, middle, latest)
    }
}
