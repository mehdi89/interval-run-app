import Foundation

/// Only portable instructions. No record, persistent device ID, or preferences.
public struct TrainingFile: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case workout, plan, revision, goal }
    public struct Slot: Codable, Equatable, Sendable {
        public var week: Int
        public var day: Int // Monday = 1
        public var workout: String
        public init(week: Int, day: Int, workout: String) {
            self.week = week
            self.day = day
            self.workout = workout
        }
    }

    public struct Workout: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        var warmupSec: Int?
        var cooldownSec: Int?
        var open: Bool?
        var blocks: [Item]

        public init(_ plan: Plan, id: String) {
            self.id = id
            name = plan.name
            warmupSec = plan.warmup > 0 ? plan.warmup : nil
            cooldownSec = plan.cooldown > 0 ? plan.cooldown : nil
            open = plan.open ? true : nil
            blocks = plan.blocks.map(Item.init)
        }

        public func makePlan() throws -> Plan {
            let plan = Plan(name: name, blocks: try blocks.map { try $0.block() },
                            warmup: warmupSec ?? 0, cooldown: cooldownSec ?? 0, open: open ?? false)
            guard plan.isValid else { throw Failure.invalid }
            guard TrainingFile.validText(name, limit: 1_000_000) else { throw Failure.text("workout name") }
            return plan
        }
    }

    struct Item: Codable, Equatable, Sendable {
        var stage: Stage?
        var seconds: Int?
        var metres: Double?
        var manual: Bool?
        var paceSecondsPerKm: Int?
        var heartBpm: Int?
        var `repeat`: Int?
        var steps: [Item]?
        var finalRecovery: Bool?

        init(_ block: Block) {
            switch block {
            case .step(let step):
                stage = step.stage
                paceSecondsPerKm = step.pace
                heartBpm = step.heart
                switch step.trigger {
                case .time(let time): seconds = time
                case .distance(let distance): metres = distance
                case .manual: manual = true
                }
            case .repeatBlock(let group):
                self.repeat = group.rounds
                finalRecovery = group.finalRecovery
                steps = group.items.map(Item.init)
            }
        }

        func block() throws -> Block {
            if let rounds = self.repeat, let steps, let finalRecovery,
               stage == nil, seconds == nil, metres == nil, manual == nil,
               heartBpm == nil, paceSecondsPerKm == nil {
                return .repeatBlock(rounds: rounds, items: try steps.map { try $0.block() },
                                    finalRecovery: finalRecovery)
            }
            guard let stage, self.repeat == nil, steps == nil, finalRecovery == nil,
                  (1...36000).contains(paceSecondsPerKm ?? 1), (1...300).contains(heartBpm ?? 1)
            else { throw Failure.invalid }
            let trigger: Trigger
            switch (seconds, metres, manual) {
            case (let seconds?, nil, nil): trigger = .time(seconds)
            case (nil, let metres?, nil): trigger = .distance(metres)
            case (nil, nil, true): trigger = .manual
            default: throw Failure.invalid
            }
            return .step(Step(stage: stage, trigger: trigger, pace: paceSecondsPerKm, heart: heartBpm))
        }
    }

    public enum Failure: LocalizedError {
        case invalid, version, tooLarge, text(String)
        public var errorDescription: String? {
            switch self {
            case .invalid: "Check the training JSON, interval limits and schedule. No changes were made."
            case .version: "Use interval-run.training/v1. This file needs a different version."
            case .tooLarge: "This file exceeds the supported size or nesting limit."
            case let .text(field): "Check the \(field) for missing text, excessive length or unsupported control characters."
            }
        }
    }

    public var schema = "interval-run.training/v1"
    public var kind: Kind
    public var title: String
    public var author: String?
    public var audience: String?
    public var equipment: String?
    public var notes: String?
    public var workouts: [Workout]?
    public var schedule: [Slot]?
    public var base: String?
    public var targetMetres: Double?
    public var aim: String?

    public init(kind: Kind, title: String, workouts: [Workout]? = nil, schedule: [Slot]? = nil) {
        self.kind = kind
        self.title = title
        self.workouts = workouts
        self.schedule = schedule
    }

    static func validText(_ text: String, limit: Int = 100, optional: Bool = false, multiline: Bool = false) -> Bool {
        (optional || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) && text.count <= limit &&
        text.unicodeScalars.allSatisfy {
            if $0.value == 0x200C || $0.value == 0x200D { return true } // Script and emoji joiners
            if multiline && ($0 == "\n" || $0 == "\r" || $0 == "\t") { return true }
            return !CharacterSet.controlCharacters.contains($0) && !$0.properties.isBidiControl
        }
    }

    public func validate() throws {
        guard schema == "interval-run.training/v1" else { throw Failure.version }
        guard Self.validText(title, limit: 1_000_000) else { throw Failure.text("title") }
        for (field, value) in [("author", author), ("audience", audience), ("equipment", equipment)] {
            if let value, !Self.validText(value, optional: true) { throw Failure.text(field + " (100 characters max)") }
        }
        if let notes, !Self.validText(notes, limit: 600, optional: true, multiline: true) {
            throw Failure.text("notes (600 characters max)")
        }
        if let base, !Self.validText(base) { throw Failure.invalid }
        if kind == .goal {
            guard let targetMetres, (100...500000).contains(targetMetres), aim == "finish",
                  workouts == nil, schedule == nil else { throw Failure.invalid }
            return
        }
        guard targetMetres == nil, aim == nil, let workouts, (1...100).contains(workouts.count) else {
            throw Failure.invalid
        }
        var ids = Set<String>()
        var budget = 25000
        for item in workouts {
            guard Self.validText(item.id, limit: 64), ids.insert(item.id).inserted else { throw Failure.invalid }
            let plan = try item.makePlan()
            budget -= plan.bodyStepCount
            guard budget >= 0 else { throw Failure.tooLarge }
        }
        if kind == .workout {
            guard workouts.count == 1, schedule == nil, base == nil else { throw Failure.invalid }
        } else {
            guard let schedule, (1...364).contains(schedule.count), kind != .revision || base != nil,
                  Set(schedule.map(\.workout)) == ids else { throw Failure.invalid }
            var occupied = Set<Int>()
            for slot in schedule {
                guard (1...52).contains(slot.week), (1...7).contains(slot.day),
                      occupied.insert(slot.week * 7 + slot.day).inserted else { throw Failure.invalid }
            }
        }
    }

    public func data() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(self)
        guard bytes.count <= 1_000_000 else { throw Failure.tooLarge }
        return bytes
    }

    public static func parse(_ bytes: Data) throws -> Self {
        try checkJSON(bytes, maxBytes: 1_000_000, depth: 20)
        do {
            let file = try JSONDecoder().decode(Self.self, from: bytes)
            // Reject unknown fields that Codable would otherwise silently drop.
            let original = try JSONSerialization.jsonObject(with: bytes) as? NSDictionary
            let output = try JSONSerialization.jsonObject(with: file.data()) as? NSDictionary
            guard let original, original == output else { throw Failure.invalid }
            return file
        } catch let reason as Failure { throw reason }
        catch { throw Failure.invalid }
    }

    public static func checkJSON(_ data: Data, maxBytes: Int, depth: Int) throws {
        guard data.count <= maxBytes, !data.contains(0) else { throw Failure.tooLarge }
        var nesting = 0, quoted = false, escaped = false
        for byte in data {
            if escaped { escaped = false; continue }
            if quoted && byte == 92 { escaped = true; continue }
            if byte == 34 { quoted.toggle() }
            if quoted { continue }
            if byte == 91 || byte == 123 { nesting += 1 }
            if byte == 93 || byte == 125 { nesting -= 1 }
            guard nesting >= 0, nesting <= depth else { throw Failure.tooLarge }
        }
    }
}
