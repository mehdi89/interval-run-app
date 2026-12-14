import Foundation

public struct PaceChange: Equatable, Sendable {
    public let first: Double
    public let last: Double
    public let trigger: Trigger?
    public var secondsFaster: Double { first - last }
    public var percentChange: Double { (last - first) / first * 100 }

    fileprivate init?(_ splits: [Split]) {
        guard splits.count >= 2, let a = splits.first, let b = splits.last,
              a.completed, b.completed,
              let before = WorkoutMetrics.splitPaceSecondsPerKm(a),
              let after = WorkoutMetrics.splitPaceSecondsPerKm(b) else { return nil }
        first = before
        last = after
        trigger = a.step.trigger == b.step.trigger ? a.step.trigger : nil
    }
}

public struct WorkoutMetrics: Equatable, Sendable {
    public static let kilometersPerMile = 1.609344

    public let completedHardCount: Int
    public let expectedHardCount: Int?
    public let averageHardPace: Double?
    public let completedEasyCount: Int
    public let averageEasyPace: Double?
    public let completedWalkCount: Int
    public let averageWalkPace: Double?
    public let finishChange: PaceChange?
    public let matchedEfforts: [PaceChange]
    public let paceSpread: Double?
    public let averageHardHeartRate: Double?
    public let averageRecoveryHeartRate: Double?
    public let isComparable: Bool
    public let isCompletedAsPlanned: Bool

    public init(engine: Engine, splitHeartRates: [Double?] = []) {
        let hard = engine.results.filter { $0.step.stage == .hard }
        let completedHardSplits = hard.filter(\.completed)
        let easy = engine.results.filter { $0.step.stage == .easy && $0.completed }
        let walks = engine.results.filter { $0.step.stage == .walk && $0.completed }
        self.completedHardCount = completedHardSplits.count
        completedEasyCount = easy.count
        averageEasyPace = Self.weightedPace(easy)
        completedWalkCount = walks.count
        averageWalkPace = Self.weightedPace(walks)
        averageHardPace = Self.weightedPace(completedHardSplits)
        finishChange = PaceChange(hard)
        let groups = Dictionary(grouping: completedHardSplits, by: \.step.trigger)
        var visited = Set<Trigger>()
        matchedEfforts = completedHardSplits.compactMap { split in
            let trigger = split.step.trigger
            guard trigger != .manual, visited.insert(trigger).inserted else { return nil }
            return PaceChange(groups[trigger] ?? [])
        }

        let expected: Int? = engine.plan.open ? nil : engine.plan.expectedHardCount
        self.expectedHardCount = expected

        let hardPaces = completedHardSplits.compactMap(Self.splitPaceSecondsPerKm)
        if hardPaces.count >= 2, let slowest = hardPaces.max(), let fastest = hardPaces.min() {
            self.paceSpread = slowest - fastest
        } else {
            self.paceSpread = nil
        }

        var hardHeartRates: [Double] = []
        var recoveryHeartRates: [Double] = []
        for (index, split) in engine.results.enumerated() {
            guard split.completed,
                  index < splitHeartRates.count,
                  let hr = splitHeartRates[index],
                  hr.isFinite, hr > 0 else { continue }
            if split.step.stage == .hard {
                hardHeartRates.append(hr)
            } else if split.step.stage == .easy || split.step.stage == .walk {
                recoveryHeartRates.append(hr)
            }
        }

        self.averageHardHeartRate = hardHeartRates.isEmpty
            ? nil
            : hardHeartRates.reduce(0, +) / Double(hardHeartRates.count)
        self.averageRecoveryHeartRate = recoveryHeartRates.isEmpty
            ? nil
            : recoveryHeartRates.reduce(0, +) / Double(recoveryHeartRates.count)

        self.isComparable = !engine.plan.open
            && (expected ?? 0) > 0
            && completedHardCount == expected
            && averageHardPace != nil
        self.isCompletedAsPlanned = engine.completedAsPlanned
    }

    /// Positive values mean faster than `baseline` (lower seconds per distance unit).
    public func paceDelta(from baseline: WorkoutMetrics, miles: Bool = false) -> Double? {
        guard let previous = baseline.averageHardPace, let current = averageHardPace else {
            return nil
        }
        return (previous - current) * (miles ? Self.kilometersPerMile : 1.0)
    }

    private static func weightedPace(_ splits: [Split]) -> Double? {
        guard !splits.isEmpty, splits.allSatisfy({ splitPaceSecondsPerKm($0) != nil }) else { return nil }
        let seconds = splits.reduce(0) { $0 + $1.seconds }
        let meters = splits.reduce(0) { $0 + $1.meters }
        let pace = seconds * 1000 / meters
        return pace.isFinite && pace > 0 ? pace : nil
    }

    public static func splitPaceSecondsPerKm(_ split: Split) -> Double? {
        guard split.meters.isFinite, split.seconds.isFinite,
              split.meters > 0, split.seconds > 0 else { return nil }
        let pace = split.seconds * 1000.0 / split.meters
        return pace.isFinite && pace > 0 ? pace : nil
    }
}
