import Foundation
import CryptoKit
import CommonCrypto
import RunCore

struct RunnerPreferences: Codable, Equatable, Sendable {
    var miles: Bool
    var appearance: String
    var voice: Bool
    var tones: Bool
    var haptics: Bool

    @MainActor init(_ coach: Coach) {
        miles = UserDefaults.standard.bool(forKey: "paceMiles")
        appearance = UserDefaults.standard.string(forKey: "appearance") ?? "System"
        voice = coach.voice
        tones = coach.tones
        haptics = coach.haptics
    }

    @MainActor func apply(to coach: Coach) {
        UserDefaults.standard.set(miles, forKey: "paceMiles")
        UserDefaults.standard.set(appearance, forKey: "appearance")
        coach.voice = voice
        coach.tones = tones
        coach.haptics = haptics
    }
}

struct RunnerLibrary: Codable, Equatable, Sendable {
    var plans: [Plan]
    var runs: [Record]
    var training: TrainingState
    var settings: RunnerPreferences

    @MainActor init(_ coach: Coach) {
        plans = coach.saved
        runs = coach.history
        training = coach.training
        settings = RunnerPreferences(coach)
    }

    /// Raw pulse and energy samples and connected-account data stay on the source device.
    var portable: Self {
        var copy = self
        copy.runs = runs.filter { !$0.isSimulated && $0.engine.finished }.map { run in
            var r = run
            r.samples = []
            r.activeSampleStart = nil
            r.trace.pulses = []
            r.trace.energyAtSplit = []
            return r
        }
        let ids = Set(copy.runs.map(\.id))
        copy.training.checkins = training.checkins.filter { ids.contains($0.key) }
        return copy
    }

    func validate() throws {
        let invalid = TrainingIssue("This library contains unsupported or inconsistent data.")
        let presetIDs = Set(Plan.presets.map(\.id))
        guard ["Light","Dark","System"].contains(settings.appearance),
              Set(plans.map(\.id)).count == plans.count, Set(runs.map(\.id)).count == runs.count,
              plans.allSatisfy({ $0.isValid && !presetIDs.contains($0.id) && $0.scheduledDay == nil }),
              training.log.count <= 52, training.routine.valid,
              training.automaticHoldUntil?.safeTrainingDate ?? true else { throw invalid }
        for libraryFile in training.library {
            guard libraryFile.kind == .plan, libraryFile.base == nil else { throw invalid }
            try libraryFile.validate()
        }
        for state in [training.schedule, training.undo].compactMap({ $0 }) {
            guard state.goal?.valid ?? true, (1...100000).contains(state.week), state.weekStart.safeTrainingDate,
                  state.missedDays.count <= 365, state.missedDays.allSatisfy(\.safeTrainingDate),
                  state.projectedThrough?.safeTrainingDate ?? true,
                  Set(state.sessions.map(\.id)).count == state.sessions.count,
                  state.sessions.allSatisfy({ $0.day.safeTrainingDate && ($0.lastMissedOn?.safeTrainingDate ?? true) &&
                    $0.plan.isValid && $0.plan.scheduledDay == nil &&
                    !presetIDs.contains($0.id) && ($0.pinned || (1...240).contains($0.minutes)) }),
                  state.sessions.map(\.day) == state.sessions.map(\.day).sorted() else { throw invalid }
        }
        for run in runs {
            let e = run.engine
            guard !run.isSimulated, e.finished, e.plan.isValid, run.date.safeTrainingDate,
                  e.elapsed < Engine.maxSampleValue, e.meters < Engine.maxSampleValue,
                  e.results.allSatisfy({ $0.step.isValid && $0.seconds <= e.elapsed + 1 && $0.meters <= e.meters + 1 }),
                  run.trace.pauses.allSatisfy({ $0.duration >= 0 && $0.duration <= Engine.maxSampleValue &&
                      (0...e.elapsed).contains($0.elapsed) && (0...e.meters).contains($0.meters) }),
                  run.trace.distances.allSatisfy({ (0...e.elapsed).contains($0.elapsed) && (0...e.meters).contains($0.meters) }),
                  run.samples.isEmpty, run.trace.pulses.isEmpty, run.trace.energyAtSplit.isEmpty,
                  (0...1e8).contains(run.energy ?? 0), (0...400).contains(run.averageHeart ?? 0),
                  run.heart.allSatisfy({ (0...400).contains($0 ?? 0) }) else { throw invalid }
        }
    }
}

enum BackupCodec {
    // v1: authenticated magic + 16-byte salt + AES-GCM combined nonce/ciphertext/tag.
    private static let magic = Data("IRBACKUP1".utf8)
    static let maxSize = 64 * 1024 * 1024

    private static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        let utf8 = Array(password.utf8)
        guard password.count >= 12, utf8.count <= 1024 else {
            throw TrainingIssue("Use a passphrase of at least 12 characters and at most 1 KB.")
        }
        var derived = [UInt8](repeating: 0, count: 32)
        defer { _ = derived.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let status = utf8.withUnsafeBytes { pass in
            salt.withUnsafeBytes { bytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pass.bindMemory(to: Int8.self).baseAddress,
                                    utf8.count, bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &derived, 32)
            }
        }
        guard status == kCCSuccess else { throw TrainingIssue("Could not protect this backup.") }
        return SymmetricKey(data: derived)
    }

    static func seal(_ library: RunnerLibrary, password: String) throws -> Data {
        let safe = library.portable
        try safe.validate()
        let plain = try JSONEncoder().encode(safe)
        try TrainingFile.checkJSON(plain, maxBytes: maxSize - 64, depth: 64)
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let header = magic + salt
        let box = try AES.GCM.seal(plain, using: key(password, salt: salt), authenticating: header)
        guard let payload = box.combined else { throw TrainingIssue("Backup creation failed.") }
        return header + payload
    }

    static func open(_ data: Data, password: String) throws -> RunnerLibrary {
        let start = magic.count + 16
        guard data.starts(with: magic), data.count >= start + 28, data.count <= maxSize else {
            throw TrainingIssue("Unsupported backup version or incomplete file.")
        }
        let header = data.prefix(start)
        let secret = try key(password, salt: header.suffix(16))
        let plain: Data
        do {
            plain = try AES.GCM.open(.init(combined: data.dropFirst(start)), using: secret, authenticating: header)
        } catch { throw TrainingIssue("Incorrect passphrase or damaged backup. No changes were made.") }
        try TrainingFile.checkJSON(plain, maxBytes: maxSize, depth: 64)
        let library = try JSONDecoder().decode(RunnerLibrary.self, from: plain)
        try library.validate()
        return library
    }

    static func saveLocal(_ data: Data) throws -> String {
        var folder = URL.documentsDirectory.appending(path: "Interval Run backups", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let name = "Interval Run " + Date.now.formatted(.iso8601.year().month().day()) + " " + UUID().uuidString.prefix(8)
        let file = folder.appending(path: String(name) + ".intervalbackup")
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        return file.lastPathComponent
    }
}

struct LibraryMerge {
    let original: RunnerLibrary
    let incoming: RunnerLibrary
    let additions: [Record]
    let conflicts: [Plan]
    let workouts: [Plan]
    let reassigned: Int

    init(_ original: RunnerLibrary, _ source: RunnerLibrary, activitiesOnly: Bool = false) {
        self.original = original
        var incoming = source
        var ids = Set(original.runs.map(\.id))
        let recorded = Dictionary(grouping: original.portable.runs, by: Self.runKey)
        var times = Set(recorded.keys)
        var added = [Record]()
        var rekeys = [UUID: UUID]()
        for var run in source.runs {
            let key = Self.runKey(run)
            if activitiesOnly && !times.insert(key).inserted { continue }
            if !ids.insert(run.id).inserted {
                // The same backup may be restored again after a previous ID collision.
                let duplicate = recorded[key]?.first { existing in
                    var copy = existing
                    copy.id = run.id
                    copy.imported = run.imported
                    return copy == run
                }
                if let duplicate {
                    if duplicate.id != run.id { rekeys[run.id] = duplicate.id }
                    continue
                }
                let id = UUID()
                rekeys[run.id] = id
                run.id = id
                ids.insert(id)
            }
            added.append(run)
        }
        for (old, new) in rekeys {
            incoming.training.checkins[new] = incoming.training.checkins.removeValue(forKey: old)
            if incoming.training.schedule.goal?.baselineID == old { incoming.training.schedule.goal?.baselineID = new }
            if incoming.training.undo?.goal?.baselineID == old { incoming.training.undo?.goal?.baselineID = new }
        }
        self.incoming = incoming
        additions = added
        reassigned = rekeys.count
        let existing = Set(original.plans.map(\.id))
        workouts = incoming.plans.filter { !existing.contains($0.id) }
        conflicts = incoming.plans.filter { item in
            existing.contains(item.id) && !original.plans.contains { TrainingFile.Workout($0, id: "w") == TrainingFile.Workout(item, id: "w") }
        }
    }

    static func runKey(_ record: Record) -> String {
        // TCX rounds the start to milliseconds. Ignore fraction-of-a-second clock differences.
        "\(Int64(record.date.timeIntervalSince1970.rounded()))-\(Int64(record.engine.elapsed.rounded()))-\(Int64(record.engine.meters.rounded()))"
    }

    func result(keepBoth: Bool, preferences: Bool, schedule: Bool) -> RunnerLibrary {
        var merged = original
        merged.runs = (original.runs + additions).sorted { $0.date > $1.date }
        merged.plans += workouts
        if keepBoth {
            for var plan in conflicts {
                plan.id = UUID()
                merged.plans.append(plan)
            }
        }
        if preferences {
            merged.settings = incoming.settings
            merged.training.savedRoutine = incoming.training.savedRoutine
        }
        if schedule {
            merged.training.automaticHoldUntil = incoming.training.automaticHoldUntil
            merged.training.undo = incoming.training.undo
            merged.training.schedule = incoming.training.schedule
            merged.training.log = incoming.training.log
        }
        for file in incoming.training.library where !merged.training.library.contains(file) {
            merged.training.library.append(file)
        }
        let ids = Set(merged.runs.map(\.id))
        merged.training.checkins.merge(incoming.training.checkins.filter { ids.contains($0.key) }) { old, _ in old }
        merged.training.revision = UUID()
        return merged
    }
}
