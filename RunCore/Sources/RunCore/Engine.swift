import Foundation

public struct Split: Codable, Equatable, Sendable {
    public let step: Step
    public let seconds: Double
    public let meters: Double
    public let completed: Bool

    public init(step: Step, seconds: Double, meters: Double, completed: Bool) {
        self.step = step
        self.seconds = seconds
        self.meters = meters
        self.completed = completed
    }
}

/// A value-type state machine. Its serialized value is the active workout checkpoint.
/// The recorder supplies active elapsed time and accepted cumulative meters, excluding pauses.
public struct Engine: Codable, Equatable, Sendable {
    public static let maxSplits = 10_000
    public static let maxSampleValue = 1e9

    public enum Phase: String, Codable, Equatable, Hashable, Sendable {
        case warmup, body, cooldown, finished
    }

    public let plan: Plan
    public private(set) var elapsed = 0.0
    public private(set) var meters = 0.0
    public private(set) var results: [Split] = []
    public private(set) var phase: Phase
    public private(set) var finished: Bool
    private var bodyPosition = 0
    private var endedEarly = false
    private var startTime = 0.0
    private var startMeters = 0.0

    public init(plan: Plan) {
        self.plan = plan
        if !plan.isValid {
            phase = .finished
            finished = true
        } else if plan.warmup > 0 {
            phase = .warmup
            finished = false
        } else {
            phase = .body
            finished = false
        }
    }

    /// Construct a historical activity without replaying the recording state machine.
    public static func activity(name: String, laps: [Split]) -> Engine? {
        guard !laps.isEmpty, laps.count <= maxSplits,
              laps.allSatisfy({ $0.step.isValid && $0.seconds.isFinite && $0.meters.isFinite &&
                  $0.seconds >= 0 && $0.meters >= 0 }) else { return nil }
        let blocks = laps.map { Block.step($0.step) }
        let groups = blocks.count <= Plan.maxItemsPerBlock ? blocks :
            stride(from: 0, to: blocks.count, by: Plan.maxItemsPerBlock).map { offset in
                Block.repeatBlock(rounds: 1, items: Array(blocks.dropFirst(offset).prefix(Plan.maxItemsPerBlock)), finalRecovery: true)
            }
        var result = Engine(plan: Plan(name: name, blocks: groups))
        result.elapsed = laps.reduce(0) { $0 + $1.seconds }
        result.meters = laps.reduce(0) { $0 + $1.meters }
        guard result.plan.isValid, (0...Double(Plan.maxDurationSeconds)).contains(result.elapsed),
              result.elapsed > 0, result.meters <= Plan.maxDistanceMeters else { return nil }
        result.results = laps
        result.phase = .finished
        result.finished = true
        result.bodyPosition = laps.count
        result.startTime = result.elapsed
        result.startMeters = result.meters
        return result
    }

    // MARK: - Codable (v2 + legacy v1 + invariant validation)

    private enum CodingKeys: String, CodingKey {
        case plan, elapsed, meters, results, phase, finished, bodyPosition, endedEarly, startTime, startMeters
        // Legacy v1 key
        case forcedCooldown
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPlan = try container.decode(Plan.self, forKey: .plan)
        let decodedElapsed = try container.decode(Double.self, forKey: .elapsed)
        let decodedMeters = try container.decode(Double.self, forKey: .meters)
        let decodedResults = try container.decode([Split].self, forKey: .results)
        let decodedFinished = try container.decode(Bool.self, forKey: .finished)
        let decodedStartTime = try container.decode(Double.self, forKey: .startTime)
        let decodedStartMeters = try container.decode(Double.self, forKey: .startMeters)

        func corrupt(_ message: String) -> DecodingError {
            DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: message)
            )
        }

        guard decodedElapsed.isFinite, decodedElapsed >= 0,
              decodedMeters.isFinite, decodedMeters >= 0,
              decodedStartTime.isFinite, decodedStartTime >= 0,
              decodedStartMeters.isFinite, decodedStartMeters >= 0,
              decodedStartTime <= decodedElapsed,
              decodedStartMeters <= decodedMeters,
              decodedResults.count <= Self.maxSplits else {
            throw corrupt("Engine timing or distance invariants violated.")
        }

        for split in decodedResults {
            guard split.seconds.isFinite, split.seconds >= 0,
                  split.meters.isFinite, split.meters >= 0 else {
                throw corrupt("Split contains non-finite or negative metrics.")
            }
        }

        let decodedPhase: Phase
        let decodedBodyPosition: Int
        let decodedEndedEarly: Bool

        if let v2Phase = try container.decodeIfPresent(Phase.self, forKey: .phase) {
            decodedPhase = v2Phase
            decodedBodyPosition = try container.decode(Int.self, forKey: .bodyPosition)
            decodedEndedEarly = try container.decode(Bool.self, forKey: .endedEarly)
            guard (decodedPhase == .finished) == decodedFinished else {
                throw corrupt("Engine phase and finished flag disagree.")
            }
            guard decodedBodyPosition >= 0 else {
                throw corrupt("Engine bodyPosition must be non-negative.")
            }
        } else {
            let legacyForcedCooldown = try container.decodeIfPresent(Bool.self, forKey: .forcedCooldown) ?? false
            let warmupCount = decodedPlan.warmup > 0 ? 1 : 0
            let offset = decodedResults.count - warmupCount
            let bodyCount = decodedPlan.bodyStepCount

            if !decodedPlan.isValid {
                guard decodedFinished else {
                    throw corrupt("Invalid plan checkpoint must be finished.")
                }
                decodedPhase = .finished
                decodedBodyPosition = 0
                decodedEndedEarly = false
            } else if decodedFinished {
                decodedPhase = .finished
                decodedBodyPosition = max(0, offset)
                let expectedTotal = warmupCount + bodyCount + (decodedPlan.cooldown > 0 ? 1 : 0)
                decodedEndedEarly = !decodedPlan.open && (legacyForcedCooldown || decodedResults.count < expectedTotal)
            } else if legacyForcedCooldown {
                guard decodedPlan.cooldown > 0 else {
                    throw corrupt("Legacy forcedCooldown active without configured cooldown.")
                }
                decodedPhase = .cooldown
                decodedBodyPosition = max(0, offset)
                decodedEndedEarly = !decodedPlan.open
            } else if offset < 0 {
                decodedPhase = .warmup
                decodedBodyPosition = 0
                decodedEndedEarly = false
            } else if decodedPlan.open || offset < bodyCount {
                decodedPhase = .body
                decodedBodyPosition = offset
                decodedEndedEarly = false
            } else if offset == bodyCount && decodedPlan.cooldown > 0 {
                decodedPhase = .cooldown
                decodedBodyPosition = bodyCount
                decodedEndedEarly = false
            } else {
                throw corrupt("Legacy checkpoint position exceeds plan bounds while unfinished.")
            }
        }

        if !decodedPlan.isValid {
            guard decodedFinished, decodedPhase == .finished else {
                throw corrupt("Invalid plan checkpoint must be finished.")
            }
        } else if !decodedFinished {
            guard decodedResults.count < Self.maxSplits else {
                throw corrupt("Unfinished checkpoint cannot already be at split capacity.")
            }
            switch decodedPhase {
            case .warmup:
                guard decodedPlan.warmup > 0 else {
                    throw corrupt("Warmup phase active without configured warmup.")
                }
            case .body:
                guard decodedPlan.open || decodedBodyPosition < decodedPlan.bodyStepCount else {
                    throw corrupt("Body position out of range for structured plan.")
                }
            case .cooldown:
                guard decodedPlan.cooldown > 0 else {
                    throw corrupt("Cooldown phase active without configured cooldown.")
                }
            case .finished:
                throw corrupt("Finished phase inconsistent with unfinished flag.")
            }
        }

        self.plan = decodedPlan
        self.elapsed = decodedElapsed
        self.meters = decodedMeters
        self.results = decodedResults
        self.phase = decodedPhase
        self.finished = decodedFinished
        self.bodyPosition = decodedBodyPosition
        self.endedEarly = decodedEndedEarly
        self.startTime = decodedStartTime
        self.startMeters = decodedStartMeters
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(plan, forKey: .plan)
        try container.encode(elapsed, forKey: .elapsed)
        try container.encode(meters, forKey: .meters)
        try container.encode(results, forKey: .results)
        try container.encode(phase, forKey: .phase)
        try container.encode(finished, forKey: .finished)
        try container.encode(bodyPosition, forKey: .bodyPosition)
        try container.encode(endedEarly, forKey: .endedEarly)
        try container.encode(startTime, forKey: .startTime)
        try container.encode(startMeters, forKey: .startMeters)
    }

    // MARK: - State Inspection

    public var index: Int { results.count }
    public var seconds: Double { elapsed - startTime }
    public var distance: Double { meters - startMeters }

    public var currentContext: ExpandedStep? {
        switch phase {
        case .warmup:
            return ExpandedStep(step: Self.warmupStep(seconds: plan.warmup), repeats: [])
        case .body:
            guard let count = plan.validatedBodyStepCount else { return nil }
            let position = plan.open ? (bodyPosition % count) : bodyPosition
            return plan.uncheckedBodyStep(at: position)
        case .cooldown:
            return ExpandedStep(step: Self.cooldownStep(seconds: plan.cooldown), repeats: [])
        case .finished:
            return nil
        }
    }

    public var repeatStack: [RepeatProgress] {
        currentContext?.repeats ?? []
    }

    public var round: Int {
        if plan.open {
            return bodyPosition / max(1, plan.bodyStepCount) + 1
        }
        return repeatStack.last?.round ?? 1
    }

    public var totalRounds: Int {
        plan.open ? 1 : (repeatStack.last?.totalRounds ?? 1)
    }

    public var bodyIndex: Int? {
        phase == .body ? bodyPosition + 1 : nil
    }

    public var totalBodySteps: Int? {
        plan.open ? nil : plan.bodyStepCount
    }

    public var completedAsPlanned: Bool {
        guard finished, plan.isValid else { return false }
        if plan.open {
            return !results.isEmpty && results.allSatisfy(\.completed)
        }
        return !endedEarly && !results.isEmpty && results.allSatisfy(\.completed)
    }

    public var current: Step? { currentContext?.step }

    public var upcoming: Step? {
        switch phase {
        case .warmup:
            return plan.bodyStep(at: 0)?.step
        case .body:
            guard let count = plan.validatedBodyStepCount else { return nil }
            if plan.open {
                return plan.uncheckedBodyStep(at: (bodyPosition + 1) % count)?.step
            }
            if bodyPosition + 1 < count {
                return plan.uncheckedBodyStep(at: bodyPosition + 1)?.step
            }
            return plan.cooldown > 0 ? Self.cooldownStep(seconds: plan.cooldown) : nil
        case .cooldown, .finished:
            return nil
        }
    }

    // MARK: - State Transitions

    /// Cross every boundary up to this sample, including multiple steps after a delayed callback.
    /// Interpolate the other axis only within the latest sample pair, never across the entire step.
    public mutating func update(elapsed time: Double, meters reading: Double) {
        guard !finished, time.isFinite, time >= elapsed, time < Self.maxSampleValue,
              let bodyCount = plan.validatedBodyStepCount else { return }
        let endMeters = (reading.isFinite && reading < Self.maxSampleValue) ? max(meters, reading) : meters

        while !finished, results.count < Self.maxSplits, let step = currentStep(bodyCount: bodyCount) {
            switch step.trigger {
            case .time(let length):
                let boundary = startTime + Double(length)
                guard boundary.isFinite, boundary > startTime, time >= boundary else {
                    elapsed = time
                    meters = endMeters
                    return
                }
                let dt = time - elapsed
                let fraction = dt > 0 ? min(1, max(0, (boundary - elapsed) / dt)) : 0
                meters += (endMeters - meters) * fraction
                elapsed = boundary
            case .distance(let length):
                let boundary = startMeters + length
                guard boundary.isFinite, boundary > startMeters, endMeters >= boundary else {
                    elapsed = time
                    meters = endMeters
                    return
                }
                let dm = endMeters - meters
                let fraction = dm > 0 ? min(1, max(0, (boundary - meters) / dm)) : 0
                elapsed += (time - elapsed) * fraction
                meters = boundary
            case .manual:
                elapsed = time
                meters = endMeters
                return
            }
            close(step, completed: true, bodyCount: bodyCount)
        }
    }

    /// Manual steps are explicitly completed. Skipped measured steps stay visible as partials.
    public mutating func next() {
        guard !finished, let bodyCount = plan.validatedBodyStepCount,
              let step = currentStep(bodyCount: bodyCount) else { return }
        close(step, completed: step.trigger == .manual, bodyCount: bodyCount)
    }

    /// Exit an open session (or end a structured block early) through the configured cooldown.
    public mutating func beginCooldown() {
        guard (phase == .warmup || phase == .body), let step = current else { return }
        guard plan.cooldown > 0 else {
            finish()
            return
        }
        if seconds > 0 || distance > 0 {
            results.append(Split(step: step, seconds: seconds, meters: distance, completed: step.trigger == .manual))
        }
        startTime = elapsed
        startMeters = meters
        if !plan.open {
            endedEarly = true
        }
        if results.count >= Self.maxSplits {
            phase = .finished
            finished = true
        } else {
            phase = .cooldown
        }
    }

    public mutating func finish() {
        guard !finished else { return }
        if let bodyCount = plan.validatedBodyStepCount,
           let step = currentStep(bodyCount: bodyCount),
           seconds > 0 || distance > 0 {
            let completed = step.trigger == .manual
            close(step, completed: completed, bodyCount: bodyCount)
            if !plan.open && (!finished || !completed) {
                endedEarly = true
            }
        } else if !plan.open {
            endedEarly = true
        }
        phase = .finished
        finished = true
    }

    private func currentStep(bodyCount: Int) -> Step? {
        switch phase {
        case .warmup:
            return Self.warmupStep(seconds: plan.warmup)
        case .body:
            let position = plan.open ? (bodyPosition % bodyCount) : bodyPosition
            return plan.uncheckedBodyStep(at: position)?.step
        case .cooldown:
            return Self.cooldownStep(seconds: plan.cooldown)
        case .finished:
            return nil
        }
    }

    private mutating func close(_ step: Step, completed: Bool, bodyCount: Int) {
        results.append(Split(step: step, seconds: seconds, meters: distance, completed: completed))
        startTime = elapsed
        startMeters = meters

        if results.count >= Self.maxSplits {
            if !plan.open {
                let reachedNaturalEnd: Bool
                switch phase {
                case .cooldown:
                    reachedNaturalEnd = true
                case .body:
                    reachedNaturalEnd = (bodyPosition + 1 >= bodyCount) && plan.cooldown == 0
                case .warmup, .finished:
                    reachedNaturalEnd = false
                }
                if !reachedNaturalEnd {
                    endedEarly = true
                }
            }
            phase = .finished
            finished = true
            return
        }

        switch phase {
        case .warmup:
            phase = .body
            bodyPosition = 0
        case .body:
            bodyPosition += 1
            if !plan.open && bodyPosition >= bodyCount {
                if plan.cooldown > 0 {
                    phase = .cooldown
                } else {
                    phase = .finished
                    finished = true
                }
            }
        case .cooldown:
            phase = .finished
            finished = true
        case .finished:
            finished = true
        }
    }

    private static func warmupStep(seconds: Int) -> Step {
        Step(id: Plan.warmupStepID, stage: .warmup, trigger: .time(seconds))
    }

    private static func cooldownStep(seconds: Int) -> Step {
        Step(id: Plan.cooldownStepID, stage: .cooldown, trigger: .time(seconds))
    }
}
