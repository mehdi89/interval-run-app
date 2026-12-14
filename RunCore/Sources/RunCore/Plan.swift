import Foundation

public enum Stage: String, CaseIterable, Codable, Hashable, Sendable {
    case hard, easy, walk, warmup, cooldown

    public var title: String {
        switch self {
        case .hard: return "Run hard"
        case .easy: return "Easy jog"
        case .walk: return "Walk"
        case .warmup: return "Warm-up"
        case .cooldown: return "Cooldown"
        }
    }
}

public enum Trigger: Codable, Hashable, Sendable {
    case time(Int)
    case distance(Double)
    case manual
}

public struct Step: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var stage: Stage
    public var trigger: Trigger
    public var pace: Int?
    public var heart: Int?

    public init(id: UUID = UUID(), stage: Stage, trigger: Trigger,
                pace: Int? = nil, heart: Int? = nil) {
        self.id = id
        self.stage = stage
        self.trigger = trigger
        self.pace = pace
        self.heart = heart
    }

    public var isValid: Bool {
        guard (pace ?? 1) > 0, (heart ?? 1) > 0 else { return false }
        switch trigger {
        case .time(let seconds): return seconds > 0 && seconds <= Plan.maxDurationSeconds
        case .distance(let meters): return meters.isFinite && (1...Plan.maxDistanceMeters).contains(meters)
        case .manual: return true
        }
    }
}

public struct RepeatBlock: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var rounds: Int
    public var items: [Block]
    public var finalRecovery: Bool

    public init(id: UUID = UUID(), rounds: Int, items: [Block], finalRecovery: Bool = false) {
        self.id = id
        self.rounds = rounds
        self.items = items
        self.finalRecovery = finalRecovery
    }

    /// A repeat block may end in an effort; only trailing recovery steps can be omitted on the final round.
    public var omitsFinalRecovery: Bool {
        guard !finalRecovery, case .step(let last) = items.last else { return false }
        return last.stage == .easy || last.stage == .walk
    }
}

public enum Block: Identifiable, Codable, Hashable, Sendable {
    case step(Step)
    case repeatBlock(RepeatBlock)

    public var id: UUID {
        switch self {
        case .step(let step): return step.id
        case .repeatBlock(let block): return block.id
        }
    }

    public static func repeatBlock(
        id: UUID = UUID(),
        rounds: Int,
        items: [Block],
        finalRecovery: Bool = false
    ) -> Block {
        .repeatBlock(RepeatBlock(id: id, rounds: rounds, items: items, finalRecovery: finalRecovery))
    }

    var isStep: Bool {
        if case .step = self { return true }
        return false
    }
}

public struct RepeatProgress: Codable, Equatable, Hashable, Sendable {
    public let blockID: UUID
    public let round: Int
    public let totalRounds: Int

    public init(blockID: UUID, round: Int, totalRounds: Int) {
        self.blockID = blockID
        self.round = round
        self.totalRounds = totalRounds
    }
}

public struct ExpandedStep: Equatable, Hashable, Sendable {
    public let step: Step
    public let repeats: [RepeatProgress]

    public init(step: Step, repeats: [RepeatProgress]) {
        self.step = step
        self.repeats = repeats
    }
}

public struct Plan: Identifiable, Codable, Hashable, Sendable {
    public static let maxRounds = 1_000
    public static let maxItemsPerBlock = 1_000
    public static let maxNestingDepth = 5
    public static let maxExpandedSteps = 10_000
    public static let maxDurationSeconds = 86_400
    public static let maxDistanceMeters = 1_000_000.0

    static let warmupStepID = UUID(uuidString: "D341AA2F-3E41-4DF5-A62E-E240E00929A1")!
    static let cooldownStepID = UUID(uuidString: "D341AA2F-3E41-4DF5-A62E-E240E00929A2")!

    public var id: UUID
    public var name: String
    public var blocks: [Block]
    public var warmup: Int
    public var cooldown: Int
    public var open: Bool
    /// Set on the accepted session sent to Watch, never part of a public template.
    public var scheduledDay: Date?
    /// A calendar entry has a unique id, but its runs still belong to the source workout.
    public var sourceWorkoutID: UUID?
    public var comparisonID: UUID { sourceWorkoutID ?? id }

    public init(id: UUID = UUID(), name: String, blocks: [Block],
                warmup: Int = 0, cooldown: Int = 0, open: Bool = false) {
        self.id = id
        self.name = name
        self.blocks = blocks
        self.warmup = warmup
        self.cooldown = cooldown
        self.open = open
    }

    public init(id: UUID = UUID(), name: String, steps: [Step], rounds: Int = 1,
                finalRecovery: Bool = true, warmup: Int = 0, cooldown: Int = 0, open: Bool = false) {
        self.id = id
        self.name = name
        self.warmup = warmup
        self.cooldown = cooldown
        self.open = open
        let stepBlocks = steps.map(Block.step)
        if rounds != 1 || (!open && !finalRecovery) {
            self.blocks = [.repeatBlock(RepeatBlock(
                rounds: rounds,
                items: stepBlocks,
                finalRecovery: finalRecovery
            ))]
        } else {
            self.blocks = stepBlocks
        }
    }

    // MARK: - Codable (v2 + legacy v1)

    private enum CodingKeys: String, CodingKey {
        case id, name, blocks, warmup, cooldown, open, scheduledDay, sourceWorkoutID
        case steps, rounds, finalRecovery
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        warmup = try container.decode(Int.self, forKey: .warmup)
        cooldown = try container.decode(Int.self, forKey: .cooldown)
        open = try container.decode(Bool.self, forKey: .open)
        scheduledDay = try container.decodeIfPresent(Date.self, forKey: .scheduledDay)
        sourceWorkoutID = try container.decodeIfPresent(UUID.self, forKey: .sourceWorkoutID)

        if let decodedBlocks = try container.decodeIfPresent([Block].self, forKey: .blocks) {
            blocks = decodedBlocks
        } else {
            let legacySteps = try container.decode([Step].self, forKey: .steps)
            let legacyRounds = try container.decode(Int.self, forKey: .rounds)
            let legacyFinalRecovery = try container.decode(Bool.self, forKey: .finalRecovery)
            let stepBlocks = legacySteps.map(Block.step)
            if legacyRounds != 1 || (!open && !legacyFinalRecovery) {
                blocks = [.repeatBlock(RepeatBlock(
                    id: id,
                    rounds: legacyRounds,
                    items: stepBlocks,
                    finalRecovery: legacyFinalRecovery
                ))]
            } else {
                blocks = stepBlocks
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(blocks, forKey: .blocks)
        try container.encode(warmup, forKey: .warmup)
        try container.encode(cooldown, forKey: .cooldown)
        try container.encode(open, forKey: .open)
        try container.encodeIfPresent(scheduledDay, forKey: .scheduledDay)
        try container.encodeIfPresent(sourceWorkoutID, forKey: .sourceWorkoutID)
    }

    // MARK: - Backwards-compatible flat view

    public var isSingleFlatBlock: Bool {
        if blocks.allSatisfy(\.isStep) { return true }
        if blocks.count == 1, case .repeatBlock(let block) = blocks[0] {
            return block.items.allSatisfy(\.isStep)
        }
        return false
    }

    public var hasMultipleOrNestedBlocks: Bool { !isSingleFlatBlock }

    public var steps: [Step] {
        get { Self.leafSteps(in: blocks) }
        set {
            let stepBlocks = newValue.map(Block.step)
            if blocks.count == 1, case .repeatBlock(var block) = blocks[0],
               block.items.allSatisfy(\.isStep) {
                block.items = stepBlocks
                blocks = [.repeatBlock(block)]
            } else {
                blocks = stepBlocks
            }
        }
    }

    public var rounds: Int {
        get {
            if blocks.count == 1, case .repeatBlock(let block) = blocks[0] {
                return block.rounds
            }
            return 1
        }
        set {
            if blocks.count == 1, case .repeatBlock(var block) = blocks[0] {
                if newValue == 1 && open && block.items.allSatisfy(\.isStep) {
                    blocks = block.items
                } else {
                    block.rounds = newValue
                    blocks = [.repeatBlock(block)]
                }
            } else if newValue != 1 && blocks.allSatisfy(\.isStep) {
                blocks = [.repeatBlock(RepeatBlock(rounds: newValue, items: blocks, finalRecovery: true))]
            }
        }
    }

    public var finalRecovery: Bool {
        get {
            if blocks.count == 1, case .repeatBlock(let block) = blocks[0] {
                return block.finalRecovery
            }
            return true
        }
        set {
            if blocks.count == 1, case .repeatBlock(var block) = blocks[0] {
                block.finalRecovery = newValue
                blocks = [.repeatBlock(block)]
            } else if !newValue && !open && blocks.allSatisfy(\.isStep) {
                blocks = [.repeatBlock(RepeatBlock(rounds: 1, items: blocks, finalRecovery: false))]
            }
        }
    }

    /// True when this is a structured single top-level repeat block omitting its trailing recovery step.
    public var omitLast: Bool {
        guard !open, blocks.count == 1, case .repeatBlock(let block) = blocks[0] else {
            return false
        }
        return block.omitsFinalRecovery
    }

    // MARK: - Validation & O(AST nodes) Expansion

    var validatedBodyStepCount: Int? {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (0...Self.maxDurationSeconds).contains(warmup),
              (0...Self.maxDurationSeconds).contains(cooldown) else {
            return nil
        }
        guard let count = Self.expandedCount(of: blocks, depth: 0, maxTotal: Self.maxExpandedSteps),
              count >= 1, count <= Self.maxExpandedSteps else {
            return nil
        }
        return count
    }

    public var isValid: Bool {
        validatedBodyStepCount != nil
    }

    public var bodyStepCount: Int {
        validatedBodyStepCount ?? 0
    }

    public var expectedHardCount: Int {
        guard !open, isValid else { return 0 }
        return Self.hardCount(in: blocks)
    }

    public func bodyStep(at index: Int) -> ExpandedStep? {
        guard isValid, index >= 0 else { return nil }
        return uncheckedBodyStep(at: index)
    }

    func uncheckedBodyStep(at index: Int) -> ExpandedStep? {
        guard index >= 0 else { return nil }
        var repeats: [RepeatProgress] = []
        guard let step = Self.lookup(in: blocks, index: index, depth: 0, repeats: &repeats) else {
            return nil
        }
        return ExpandedStep(step: step, repeats: repeats)
    }

    public func previewSteps(limit: Int = 40) -> [Step] {
        guard let bodyCount = validatedBodyStepCount, limit > 0 else { return [] }
        var result: [Step] = []
        if warmup > 0 {
            result.append(Step(id: Self.warmupStepID, stage: .warmup, trigger: .time(warmup)))
        }
        let available = max(0, limit - result.count)
        let take = min(bodyCount, available)
        for index in 0..<take {
            if let expanded = uncheckedBodyStep(at: index) {
                result.append(expanded.step)
            }
        }
        if cooldown > 0 && take == bodyCount && result.count < limit {
            result.append(Step(id: Self.cooldownStepID, stage: .cooldown, trigger: .time(cooldown)))
        }
        return result
    }

    /// Configuration equality for historical comparisons, independent of storage IDs and block nesting.
    public func matches(_ other: Plan) -> Bool {
        guard open == other.open,
              warmup == other.warmup,
              cooldown == other.cooldown,
              let count = validatedBodyStepCount,
              let otherCount = other.validatedBodyStepCount,
              count == otherCount else {
            return false
        }
        for index in 0..<count {
            guard let a = uncheckedBodyStep(at: index)?.step,
                  let b = other.uncheckedBodyStep(at: index)?.step else { return false }
            guard a.stage == b.stage, a.trigger == b.trigger,
                  a.pace == b.pace, a.heart == b.heart else { return false }
        }
        return true
    }

    public var summary: String {
        summary { meters in
            let rounded = Int64(meters.rounded())
            return rounded % 1000 == 0 ? "\(rounded / 1000) km" : "\(rounded) m"
        }
    }

    public func summary(formatDistance: (Double) -> String) -> String {
        guard isValid else { return "Check intervals" }
        if open {
            let bookends = warmup + cooldown
            if bookends == 0 { return "Free-form intervals" }
            return "Free-form · " + Self.formatDuration(bookends)
        }
        var total = Self.totals(of: blocks)
        total.seconds += warmup + cooldown
        var parts: [String] = []
        if total.meters > 0 {
            parts.append(formatDistance(total.meters))
        }
        if total.seconds > 0 {
            parts.append(Self.formatDuration(total.seconds))
        }
        if total.manual { parts.append("manual") }
        let body = parts.joined(separator: " + ")
        let prefix: String
        if isSingleFlatBlock {
            prefix = rounds > 1 ? "\(rounds) rounds · " : ""
        } else if blocks.count == 1, case .repeatBlock(let outer) = blocks[0], outer.rounds > 1 {
            prefix = "\(outer.rounds) sets · "
        } else {
            let efforts = expectedHardCount
            if efforts == 1 {
                prefix = "1 effort · "
            } else if efforts > 1 {
                prefix = "\(efforts) efforts · "
            } else {
                prefix = ""
            }
        }
        return prefix + body
    }

    // MARK: - AST Helpers

    private static func leafSteps(in blocks: [Block]) -> [Step] {
        var result: [Step] = []
        for block in blocks {
            switch block {
            case .step(let step):
                result.append(step)
            case .repeatBlock(let repeatBlock):
                result.append(contentsOf: leafSteps(in: repeatBlock.items))
            }
        }
        return result
    }

    private static func expandedCount(of blocks: [Block], depth: Int, maxTotal: Int) -> Int? {
        guard (1...maxItemsPerBlock).contains(blocks.count) else { return nil }
        var total = 0
        for block in blocks {
            guard let count = expandedCount(of: block, depth: depth) else { return nil }
            let (next, overflow) = total.addingReportingOverflow(count)
            guard !overflow, next <= maxTotal else { return nil }
            total = next
        }
        return total
    }

    private static func expandedCount(of block: Block, depth: Int) -> Int? {
        switch block {
        case .step(let step):
            return step.isValid ? 1 : nil
        case .repeatBlock(let repeatBlock):
            let nextDepth = depth + 1
            guard nextDepth <= maxNestingDepth,
                  (1...maxRounds).contains(repeatBlock.rounds) else { return nil }
            let itemCap = repeatBlock.omitsFinalRecovery ? maxExpandedSteps + 1 : maxExpandedSteps
            guard let perRound = expandedCount(of: repeatBlock.items, depth: nextDepth, maxTotal: itemCap) else {
                return nil
            }
            let (product, overflow) = perRound.multipliedReportingOverflow(by: repeatBlock.rounds)
            guard !overflow else { return nil }
            let count = product - (repeatBlock.omitsFinalRecovery ? 1 : 0)
            guard count >= 1, count <= maxExpandedSteps else { return nil }
            return count
        }
    }

    private static func hardCount(in blocks: [Block]) -> Int {
        var total = 0
        for block in blocks {
            switch block {
            case .step(let step):
                if step.stage == .hard { total += 1 }
            case .repeatBlock(let repeatBlock):
                // omitsFinalRecovery only drops trailing .easy or .walk, never .hard.
                total += hardCount(in: repeatBlock.items) * repeatBlock.rounds
            }
        }
        return total
    }

    private static func lookup(
        in blocks: [Block],
        index: Int,
        depth: Int,
        repeats: inout [RepeatProgress]
    ) -> Step? {
        var remaining = index
        for block in blocks {
            guard let count = expandedCount(of: block, depth: depth) else { return nil }
            if remaining < count {
                switch block {
                case .step(let step):
                    return step
                case .repeatBlock(let repeatBlock):
                    let nextDepth = depth + 1
                    let itemCap = repeatBlock.omitsFinalRecovery ? maxExpandedSteps + 1 : maxExpandedSteps
                    guard let perRound = expandedCount(of: repeatBlock.items, depth: nextDepth, maxTotal: itemCap),
                          perRound > 0 else { return nil }
                    let roundIndex = remaining / perRound
                    let offset = remaining % perRound
                    repeats.append(RepeatProgress(
                        blockID: repeatBlock.id,
                        round: roundIndex + 1,
                        totalRounds: repeatBlock.rounds
                    ))
                    return lookup(in: repeatBlock.items, index: offset, depth: nextDepth, repeats: &repeats)
                }
            }
            remaining -= count
        }
        return nil
    }

    private struct Totals {
        var seconds = 0
        var meters = 0.0
        var manual = false
    }

    private static func totals(of blocks: [Block]) -> Totals {
        var result = Totals()
        for block in blocks {
            let sub = totals(of: block)
            result.seconds += sub.seconds
            result.meters += sub.meters
            result.manual = result.manual || sub.manual
        }
        return result
    }

    private static func totals(of block: Block) -> Totals {
        switch block {
        case .step(let step):
            switch step.trigger {
            case .time(let length): return Totals(seconds: length)
            case .distance(let length): return Totals(meters: length)
            case .manual: return Totals(manual: true)
            }
        case .repeatBlock(let repeatBlock):
            var result = Totals()
            for (index, item) in repeatBlock.items.enumerated() {
                let count = repeatBlock.rounds - (repeatBlock.omitsFinalRecovery && index == repeatBlock.items.count - 1 ? 1 : 0)
                guard count > 0 else { continue }
                let sub = totals(of: item)
                result.seconds += sub.seconds * count
                result.meters += sub.meters * Double(count)
                result.manual = result.manual || sub.manual
            }
            return result
        }
    }

    private static func formatDuration(_ seconds: Int) -> String {
        seconds % 60 == 0 ? "\(seconds / 60) min" : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Built-in Presets

    public static let presets: [Plan] = {
        // Reproducible IDs let both devices recognize the same built-in templates offline.
        func key(_ n: Int) -> UUID {
            UUID(uuidString: String(format: "94B73CEE-ED69-44C5-BFF2-%012d", n))!
        }
        func preset(_ n: Int, _ title: String, _ rounds: Int,
                    _ items: [(Stage, Trigger)], final: Bool = false, open: Bool = false) -> Plan {
            let stepBlocks = items.enumerated().map { offset, item in
                Block.step(Step(id: key(n * 100 + offset), stage: item.0, trigger: item.1))
            }
            let blocks: [Block]
            if rounds != 1 || (!open && !final) {
                blocks = [.repeatBlock(RepeatBlock(
                    id: key(n * 1000),
                    rounds: rounds,
                    items: stepBlocks,
                    finalRecovery: final
                ))]
            } else {
                blocks = stepBlocks
            }
            return Plan(id: key(n), name: title, blocks: blocks, open: open)
        }
        return [
            preset(1, "Norwegian 4×4", 4, [(.hard, .time(240)), (.easy, .time(180))]),
            preset(2, "Hill Repeats", 8, [(.hard, .time(60)), (.walk, .manual)]),
            preset(3, "The 30/30", 12, [(.hard, .time(30)), (.easy, .time(30))], final: true),
            preset(4, "Strong Kilometers", 5, [(.hard, .distance(1000)), (.walk, .time(60))]),
            preset(5, "Fartlek", 1, [(.hard, .manual), (.easy, .manual)], final: true, open: true),
            preset(6, "The Pyramid", 1, [
                (.hard, .time(60)), (.easy, .time(30)), (.hard, .time(120)), (.easy, .time(60)),
                (.hard, .time(180)), (.easy, .time(90)), (.hard, .time(120)), (.easy, .time(60)),
                (.hard, .time(60))
            ], final: false)
        ]
    }()
}
