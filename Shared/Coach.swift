import Combine
import Foundation
import RunCore
import SwiftData

struct Record: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var date: Date
    var engine: Engine
    var heart: [Double?]
    var averageHeart: Double?
    var energy: Double?
    var samples: [Double]
    var activeSampleStart: Int? = nil
    var isSimulated: Bool = false
    var imported = false
    var trace = RunTrace()

    init(
        id: UUID,
        date: Date,
        engine: Engine,
        heart: [Double?],
        averageHeart: Double?,
        energy: Double?,
        samples: [Double],
        activeSampleStart: Int? = nil,
        isSimulated: Bool = false,
        trace: RunTrace = RunTrace()
    ) {
        self.id = id
        self.date = date
        self.engine = engine
        self.heart = heart
        self.averageHeart = averageHeart
        self.energy = energy
        self.samples = samples
        self.activeSampleStart = activeSampleStart
        self.isSimulated = isSimulated
        self.trace = trace
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, engine, heart, averageHeart, energy, samples, activeSampleStart, isSimulated, trace, imported
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        date = try container.decode(Date.self, forKey: .date)
        engine = try container.decode(Engine.self, forKey: .engine)
        heart = try container.decode([Double?].self, forKey: .heart)
        averageHeart = try container.decodeIfPresent(Double.self, forKey: .averageHeart)
        energy = try container.decodeIfPresent(Double.self, forKey: .energy)
        samples = try container.decode([Double].self, forKey: .samples)
        activeSampleStart = try container.decodeIfPresent(Int.self, forKey: .activeSampleStart)
        isSimulated = try container.decodeIfPresent(Bool.self, forKey: .isSimulated) ?? false
        imported = try container.decodeIfPresent(Bool.self, forKey: .imported) ?? false
        trace = try container.decodeIfPresent(RunTrace.self, forKey: .trace) ?? RunTrace()
    }
}

@Model final class Entry {
    @Attribute(.unique) var key: String
    var data: Data
    init(_ key: String, _ data: Data) {
        self.key = key
        self.data = data
    }
}

@MainActor final class Coach: ObservableObject {
    @Published private(set) var engine: Engine?
    @Published private(set) var paused = false
    @Published private(set) var countdown: Int?
    @Published private(set) var busy = false
    @Published private(set) var starting = false
    @Published private(set) var bpm: Double?
    @Published private(set) var livePace = LivePace()
    var pace: Double? { livePace.current }
    var paceAvailable: Bool { recording || starting }
    var intervalPulses: [RunTrace.Pulse] {
        guard let engine else { return [] }
        return trace.recentPulses(elapsed: engine.elapsed, intervalSeconds: engine.seconds)
    }
    @Published var error: String?
    @Published var banner: String?
    @Published var selected: Record?
    @Published private(set) var saved: [Plan] = []
    @Published private(set) var history: [Record] = []
    @Published var isSimulating = false
    @Published var voice = UserDefaults.standard.object(forKey: "voice") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(voice, forKey: "voice")
            if !voice { activeAudio.stop() }
        }
    }
    @Published var tones = UserDefaults.standard.object(forKey: "tones") as? Bool ?? true {
        didSet { UserDefaults.standard.set(tones, forKey: "tones") }
    }
    @Published var haptics = UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true {
        didSet { UserDefaults.standard.set(haptics, forKey: "haptics") }
    }

    private let prodTracker: any WorkoutTracking
    private let audio: any CuePlaying
    private let prodSync: any DeviceSyncing
    private let prodClock: any RunClock

    #if DEBUG
    @Published var sim: SimulatorEnvironment
    private var simCancellables: Set<AnyCancellable> = []
    private var appliedLaunchArguments = false
    #endif

    private var store: ModelContainer?
    private var entryCache: [String: Entry] = [:]
    private var displayDimmed = false
    private var task: Task<Void, Never>?
    private var id = UUID()
    private var date = Date()
    private var anchor = ContinuousClock.now
    private var offset = 0.0
    private var meters = 0.0
    private var energy: Double?
    private var samples = [Double]()
    private var trace = RunTrace()
    private var pausedAt: ContinuousClock.Instant?
    private var simulatedRun = false
    #if os(iOS)
    private var strava: StravaSync?
    @Published private(set) var training = TrainingState()
    private var unreadableKeys = Set<String>()
    #endif
    private var splitStart = 0
    private var heart = [Double?]()
    private var checkpointTime = 0.0
    private var recording = false
    private var lastHR: ContinuousClock.Instant?

    private var activeTracker: any WorkoutTracking {
        #if DEBUG
        return sim.enabled ? sim.tracker : prodTracker
        #else
        return prodTracker
        #endif
    }

    private var activeClock: any RunClock {
        #if DEBUG
        return sim.enabled ? sim.clock : prodClock
        #else
        return prodClock
        #endif
    }

    private var activeSync: any DeviceSyncing {
        #if DEBUG
        return sim.enabled ? sim.sync : prodSync
        #else
        return prodSync
        #endif
    }

    private var activeAudio: any CuePlaying {
        #if DEBUG
        return sim.enabled ? sim.cues : audio
        #else
        return audio
        #endif
    }

    convenience init() {
        self.init(
            tracker: Tracker(),
            audio: Cues(),
            sync: DeviceSync(),
            clock: SystemClock(),
            storeDirectory: nil,
            useInMemoryStore: false,
            useDefaultSimulator: true,
            applyLaunchArgs: true
        )
    }

    convenience init(
        tracker: any WorkoutTracking,
        audio: any CuePlaying,
        sync: any DeviceSyncing,
        clock: any RunClock,
        storeDirectory: URL? = nil,
        useInMemoryStore: Bool = false
    ) {
        self.init(
            tracker: tracker,
            audio: audio,
            sync: sync,
            clock: clock,
            storeDirectory: storeDirectory,
            useInMemoryStore: useInMemoryStore,
            useDefaultSimulator: false,
            applyLaunchArgs: false
        )
    }

    private init(
        tracker: any WorkoutTracking,
        audio: any CuePlaying,
        sync: any DeviceSyncing,
        clock: any RunClock,
        storeDirectory: URL?,
        useInMemoryStore: Bool,
        useDefaultSimulator: Bool,
        applyLaunchArgs: Bool
    ) {
        self.prodTracker = tracker
        self.audio = audio
        self.prodSync = sync
        self.prodClock = clock
        #if os(iOS)
        if applyLaunchArgs { strava = .shared }
        #endif

        #if DEBUG
        let env = SimulatorEnvironment()
        if !useDefaultSimulator {
            env.enabled = false
        }
        self.sim = env
        self.isSimulating = env.enabled
        #else
        self.isSimulating = false
        #endif

        self.anchor = (self.isSimulating ? self.activeClock : clock).now

        var plansDecodeFailed = false
        do {
            let db = try Self.makeStoreContainer(
                storeDirectory: storeDirectory,
                useInMemoryStore: useInMemoryStore
            )
            store = db
            let rows = try db.mainContext.fetch(FetchDescriptor<Entry>())
            for row in rows {
                entryCache[row.key] = row
            }
            let decoder = JSONDecoder()
            var corruptCount = 0

            for row in rows {
                if row.key == "plans" {
                    do {
                        saved = try decoder.decode([Plan].self, from: row.data)
                    } catch {
                        plansDecodeFailed = true
                        corruptCount += 1
                    }
                } else if row.key.hasPrefix("run.") {
                    do {
                        history.append(try decoder.decode(Record.self, from: row.data))
                    } catch {
                        corruptCount += 1
                    }
                }
            }
            history.sort { $0.date > $1.date }

            #if os(iOS)
            if let data = entryCache["training"]?.data {
                do { training = try decoder.decode(TrainingState.self, from: data) }
                catch { unreadableKeys.insert("training"); corruptCount += 1 }
            }
            if plansDecodeFailed { unreadableKeys.insert("plans") }
            #endif

            if let activeRow = entryCache["active"] {
                if let r = try? decoder.decode(Record.self, from: activeRow.data),
                   !history.contains(where: { $0.id == r.id }),
                   !r.engine.finished,
                   r.engine.current != nil
                {
                    id = r.id
                    date = r.date
                    engine = r.engine
                    paused = true
                    offset = r.engine.elapsed
                    meters = r.engine.meters
                    samples = r.samples
                    trace = r.trace
                    simulatedRun = r.isSimulated || activeTracker.isSimulated
                    heart = r.heart
                    energy = r.energy
                    splitStart = max(0, min(r.activeSampleStart ?? samples.count, samples.count))
                    banner =
                        "Recovered your last checkpoint. Resume in timer-only mode or finish locally. Health recording cannot be restored automatically."
                } else {
                    removeEntry("active")
                }
            }

            if corruptCount > 0 && banner == nil {
                banner = "Some older local entries could not be read and were skipped."
            }
        } catch {
            self.error = "Local storage unavailable. " + error.localizedDescription
        }

        #if DEBUG
        bindSimulator()
        #endif

        wireActiveServices()

        #if os(iOS)
        if error == nil && !plansDecodeFailed {
            syncLibrary()
        }
        #endif

        // Always recover/clean up any orphaned HealthKit workout session from a prior crash,
        // including when a local checkpoint was restored (since restored runs resume timer-only).
        Task { [weak self] in
            await self?.activeTracker.recoverOrphanedSessionIfNeeded()
        }

        #if DEBUG
        if applyLaunchArgs {
            applyDebugLaunchArgumentsIfNeeded()
        }
        #endif
    }

    private static func makeStoreContainer(
        storeDirectory: URL?,
        useInMemoryStore: Bool
    ) throws -> ModelContainer {
        if useInMemoryStore {
            let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            return try ModelContainer(for: Entry.self, configurations: config)
        }

        let manager = FileManager.default
        var directory: URL
        if let storeDirectory {
            directory = storeDirectory
        } else {
            let appSupport = try manager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            directory = appSupport.appendingPathComponent("IntervalRunStore", isDirectory: true)
        }

        try manager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        var dirValues = URLResourceValues()
        dirValues.isExcludedFromBackup = true
        try directory.setResourceValues(dirValues)

        var storeURL = directory.appendingPathComponent("runs.store")
        let config = ModelConfiguration(url: storeURL, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Entry.self, configurations: config)

        try? manager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: storeURL.path
        )
        var fileValues = URLResourceValues()
        fileValues.isExcludedFromBackup = true
        try? storeURL.setResourceValues(fileValues)

        return container
    }

    private func wireActiveServices() {
        #if DEBUG
        prodTracker.onInterrupted = nil
        prodTracker.onResumed = nil
        prodTracker.onTerminated = nil
        sim.tracker.onInterrupted = nil
        sim.tracker.onResumed = nil
        sim.tracker.onTerminated = nil
        #endif

        let tracker = activeTracker
        tracker.onInterrupted = { [weak self] in self?.setPaused(true, external: true) }
        tracker.onResumed = { [weak self] in self?.setPaused(false, external: true) }
        tracker.onTerminated = { [weak self] reason in
            guard let self, self.engine != nil else { return }
            self.recording = false
            self.banner = reason
            if self.starting {
                return
            }
            if !self.paused && !self.busy && self.countdown == nil {
                self.setPaused(true, external: true)
            } else if !self.paused {
                self.paused = true
                self.task?.cancel()
                self.task = nil
                self.checkpoint()
            }
        }

        let sync = activeSync
        sync.onError = { [weak self] message in
            guard let self else { return }
            if self.engine != nil {
                self.banner = message
            } else {
                self.error = message
            }
        }
        sync.isStored = { [weak self] key in
            self?.history.contains { $0.id == key } == true
        }
        sync.connect(
            onPlans: { [weak self] plans in
                #if os(watchOS)
                guard let self else { return false }
                guard self.write("plans", plans) else { return false }
                self.saved = plans
                return true
                #else
                return true
                #endif
            },
            onRecord: { [weak self] record in
                #if os(iOS)
                self?.insert(record)
                #endif
            }
        )
    }

    #if DEBUG
    private func bindSimulator() {
        sim.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &simCancellables)

        sim.$enabled
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                if self.engine != nil || self.countdown != nil || self.starting || self.busy {
                    if enabled != self.isSimulating {
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.sim.enabled = self.isSimulating
                        }
                    }
                    return
                }
                if self.isSimulating != enabled {
                    self.isSimulating = enabled
                    self.wireActiveServices()
                }
            }
            .store(in: &simCancellables)
    }
    #endif

    // MARK: - Persistence

    private func replaceData(_ data: Data, in entry: Entry, context: ModelContext) {
        #if os(iOS)
        // Keep the original bytes in the same protected store, atomically with the replacement.
        if unreadableKeys.contains(entry.key) {
            context.insert(Entry("recovery.\(entry.key).\(UUID().uuidString)", entry.data))
        }
        #endif
        entry.data = data
    }

    @discardableResult
    private func write<T: Encodable>(_ key: String, _ value: T, routeToBanner: Bool = false) -> Bool {
        guard let db = store?.mainContext else {
            if routeToBanner {
                banner = "Could not save workout checkpoint locally."
            } else {
                error = "Could not save locally."
            }
            return false
        }
        do {
            let data = try JSONEncoder().encode(value)
            if let cached = entryCache[key] {
                replaceData(data, in: cached, context: db)
            } else {
                let created = Entry(key, data)
                db.insert(created)
                entryCache[key] = created
            }
            try db.save()
            #if os(iOS)
            unreadableKeys.remove(key)
            #endif
            return true
        } catch {
            db.rollback()
            if entryCache[key]?.modelContext == nil {
                entryCache.removeValue(forKey: key)
            }
            if routeToBanner {
                banner = "Checkpoint save delayed. " + error.localizedDescription
            } else {
                self.error = error.localizedDescription
            }
            return false
        }
    }

    @discardableResult
    private func removeEntry(_ key: String) -> Bool {
        guard let db = store?.mainContext else { return false }
        do {
            if let cached = entryCache.removeValue(forKey: key) {
                db.delete(cached)
                try db.save()
            }
            return true
        } catch {
            db.rollback()
            self.error = error.localizedDescription
            return false
        }
    }

    private func insert(_ record: Record) {
        if history.contains(where: { $0.id == record.id }) { return }
        if write("run." + record.id.uuidString, record) {
            history.append(record)
            history.sort { $0.date > $1.date }
            #if os(iOS)
            if !record.isSimulated {
                if !record.imported { strava?.enqueue(record) }
                if !training.schedule.sessions.isEmpty { syncLibrary() }
            }
            #endif
        }
    }

    func delete(_ record: Record) {
        if removeEntry("run." + record.id.uuidString) || store == nil {
            #if os(iOS)
            strava?.remove(id: record.id)
            if training.checkins[record.id] != nil {
                var updated = training
                updated.checkins.removeValue(forKey: record.id)
                _ = saveTraining(updated)
            }
            #endif
            history.removeAll { $0.id == record.id }
            #if os(iOS)
            if !training.schedule.sessions.isEmpty { syncLibrary() }
            #endif
            if selected?.id == record.id {
                selected = nil
            }
        }
    }

    func save(_ plan: Plan) {
        var plan = plan
        plan.scheduledDay = nil
        plan.sourceWorkoutID = nil
        guard plan.isValid else {
            error = "Check the workout steps and durations."
            return
        }
        var plans = saved.filter { $0.id != plan.id }
        plans.insert(plan, at: 0)
        if write("plans", plans) {
            saved = plans
            syncLibrary()
        }
    }

    func remove(_ plan: Plan) {
        let plans = saved.filter { $0.id != plan.id }
        if write("plans", plans) {
            saved = plans
            syncLibrary()
        }
    }

    func syncLibrary() {
        #if os(iOS)
        if let next = training.schedule.next(in: history) {
            var plan = next.plan
            plan.scheduledDay = next.day
            activeSync.sendPlans([plan] + saved)
            return
        }
        #endif
        activeSync.sendPlans(saved)
    }

    #if os(iOS)
    @discardableResult
    func saveTraining(_ value: TrainingState) -> Bool {
        var updated = value
        updated.revision = UUID()
        guard write("training", updated) else { return false }
        training = updated
        syncLibrary()
        return true
    }

    /// Apply only the reviewed snapshot. Undo cannot erase intervening edits or arriving Watch runs.
    func commit(_ library: RunnerLibrary, replacing snapshot: RunnerLibrary, undo: Bool = false) throws {
        guard let db = store?.mainContext, engine == nil, !starting, !busy, countdown == nil,
              selected == nil, snapshot == RunnerLibrary(self) else {
            throw TrainingIssue("Your library changed or a run is active. Finish the run and review again.")
        }
        let ids = Set(library.runs.map(\.id))
        let old = Set(snapshot.runs.map(\.id))
        guard snapshot.runs.allSatisfy({ ids.contains($0.id) || (undo && $0.imported) }) else {
            throw TrainingIssue("Existing runs must be preserved.")
        }
        var cache = entryCache
        var merged = library
        var updates: [String: Data] = [:]
        let encoder = JSONEncoder()
        updates["plans"] = try encoder.encode(library.plans)
        updates["training"] = try encoder.encode(library.training)
        for i in merged.runs.indices where !old.contains(merged.runs[i].id) {
            merged.runs[i].imported = true
            let key = "run." + merged.runs[i].id.uuidString
            guard cache[key] == nil else { throw TrainingIssue("A run already exists with this ID.") }
            updates[key] = try encoder.encode(merged.runs[i])
        }
        do {
            for (key, data) in updates {
                if let entry = cache[key] { replaceData(data, in: entry, context: db) }
                else {
                    let row = Entry(key, data)
                    db.insert(row)
                    cache[key] = row
                }
            }
            for id in old.subtracting(ids) {
                if let entry = cache.removeValue(forKey: "run." + id.uuidString) { db.delete(entry) }
            }
            try db.save()
        } catch {
            db.rollback()
            throw error
        }
        entryCache = cache
        unreadableKeys.subtract(updates.keys)
        history = merged.runs
        saved = merged.plans
        training = merged.training
        if merged.settings != snapshot.settings { merged.settings.apply(to: self) }
        syncLibrary()
    }
    #endif

    func dismissSummary() {
        if let r = selected, !history.contains(where: { $0.id == r.id }) {
            insert(r)
        }
        selected = nil
    }

    // MARK: - Workout Lifecycle

    func start(_ plan: Plan) {
        guard !busy, !starting, engine == nil, plan.isValid else { return }
        id = UUID()
        selected = nil
        paused = false
        recording = false
        heart = []
        samples = []
        trace = RunTrace()
        pausedAt = nil
        simulatedRun = activeTracker.isSimulated
        splitStart = 0
        meters = 0
        offset = 0
        checkpointTime = 0
        energy = nil
        bpm = nil
        livePace = LivePace()
        lastHR = nil
        banner = nil
        starting = true
        busy = true
        countdown = nil
        engine = Engine(plan: plan)

        let sessionID = id
        let tracker = activeTracker
        let clock = activeClock

        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled, self.id == sessionID else {
                self.cleanupCancelledStart(sessionID: sessionID, tracker: tracker)
                return
            }

            // Authorize and warm up sensors BEFORE the 3-2-1 countdown so system
            // permission prompts never interrupt the countdown or live workout.
            var prepFailure: Error?
            do {
                try await tracker.authorize()
                if Task.isCancelled || self.id != sessionID {
                    self.cleanupCancelledStart(sessionID: sessionID, tracker: tracker)
                    return
                }
                try tracker.prepare()
            } catch {
                if error is CancellationError || Task.isCancelled || self.id != sessionID {
                    self.cleanupCancelledStart(sessionID: sessionID, tracker: tracker)
                    return
                }
                prepFailure = error
            }
            self.busy = false

            guard !Task.isCancelled, self.id == sessionID else {
                self.cleanupCancelledStart(sessionID: sessionID, tracker: tracker)
                return
            }

            #if DEBUG
            let skipCountdown = self.sim.enabled && self.sim.skipCountdown
            #else
            let skipCountdown = false
            #endif

            if !skipCountdown {
                for n in (1...3).reversed() {
                    guard !Task.isCancelled, self.id == sessionID else {
                        self.cleanupCancelledStart(sessionID: sessionID, tracker: tracker)
                        return
                    }
                    self.countdown = n
                    self.cue(String(n), kind: .countdown)
                    do {
                        try await clock.sleep(for: .seconds(1))
                    } catch {
                        self.cleanupCancelledStart(sessionID: sessionID, tracker: tracker)
                        return
                    }
                }
            }

            guard !Task.isCancelled, self.id == sessionID else {
                self.cleanupCancelledStart(sessionID: sessionID, tracker: tracker)
                return
            }

            self.countdown = nil
            self.busy = true
            do {
                if let prepFailure { throw prepFailure }
                try await tracker.start(
                    id: sessionID,
                    onSample: { [weak self] sample in
                        guard let self, self.id == sessionID, !self.paused, self.engine != nil else { return }
                        if sample.meters.isFinite {
                            self.meters = max(self.meters, sample.meters)
                        }
                        let now = self.offset + self.durationSeconds(self.anchor.duration(to: self.activeClock.now))
                        if let pulse = sample.heartRate, pulse.isFinite, pulse > 0 {
                            let time = now - sample.heartRateAge
                            if (0...20).contains(sample.heartRateAge), time > (self.trace.pauses.last?.elapsed ?? -.infinity) {
                                self.bpm = pulse
                                self.lastHR = self.activeClock.now.advanced(by: .seconds(-sample.heartRateAge))
                            }
                            if !self.starting, time >= (self.trace.pauses.last?.elapsed ?? 0),
                               time >= (self.trace.pulses.last?.elapsed ?? 0) {
                                self.samples.append(pulse)
                                self.trace.pulses.append(.init(elapsed: time, bpm: pulse))
                            }
                        }
                        if self.recording && !self.starting {
                            self.livePace.record(elapsed: now, meters: sample.meters,
                                                 secondsPerKm: sample.paceSecondsPerKm,
                                                 speedAge: sample.speedAge, distanceAge: sample.distanceAge)
                        }
                        if let kcal = sample.activeEnergyKcal, kcal.isFinite {
                            self.energy = kcal
                        }
                    },
                    onError: { [weak self] message in
                        guard let self, self.id == sessionID else { return }
                        if self.engine != nil {
                            self.banner = message
                        } else {
                            self.error = message
                        }
                    }
                )
                if Task.isCancelled || self.id != sessionID {
                    self.cleanupCancelledStart(sessionID: sessionID, tracker: tracker)
                    return
                }
                self.recording = true
            } catch {
                if error is CancellationError || Task.isCancelled || self.id != sessionID {
                    self.cleanupCancelledStart(sessionID: sessionID, tracker: tracker)
                    return
                }
                self.recording = false
                self.banner =
                    "Timer only. Health recording unavailable. Distance steps require manual skipping. "
                    + error.localizedDescription
            }

            guard !Task.isCancelled, self.id == sessionID else {
                self.cleanupCancelledStart(sessionID: sessionID, tracker: tracker)
                return
            }

            self.busy = false
            self.starting = false
            self.countdown = nil
            self.anchor = clock.now
            self.date = Date()
            tracker.stageDidChange(self.engine?.current?.stage)
            self.announce()
            self.checkpoint()
            self.schedule()
        }
    }

    func cancelPreparation() {
        guard starting || countdown != nil else { return }
        task?.cancel()
        task = nil
        starting = false
        busy = false
        countdown = nil
        engine = nil
        recording = false
        bpm = nil
        livePace = LivePace()
        lastHR = nil
        banner = nil
        activeTracker.discard()
        activeAudio.stop()
        removeEntry("active")
    }

    private func cleanupCancelledStart(sessionID: UUID, tracker: any WorkoutTracking) {
        guard id == sessionID else { return }
        starting = false
        busy = false
        countdown = nil
        engine = nil
        recording = false
        bpm = nil
        livePace = LivePace()
        lastHR = nil
        tracker.discard()
        activeAudio.stop()
        removeEntry("active")
    }

    func setDisplayDimmed(_ dimmed: Bool) {
        guard displayDimmed != dimmed else { return }
        displayDimmed = dimmed
        if !dimmed && engine != nil && !paused && !busy && !starting && countdown == nil {
            tick()
        }
    }

    private func schedule() {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval: Duration
                if self.activeClock.speed >= 10 {
                    interval = .milliseconds(50)
                } else if self.displayDimmed {
                    interval = .seconds(1)
                } else {
                    interval = .milliseconds(200)
                }
                do {
                    try await self.activeClock.sleep(for: interval)
                } catch {
                    return
                }
                if Task.isCancelled { return }
                self.tick()
            }
        }
    }

    private func durationSeconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    private func tick() {
        guard !paused, !busy, !starting, countdown == nil, let old = engine else { return }
        let now = activeClock.now
        // RunClock.now already incorporates any virtual speed scaling (e.g. AdjustableClock
        // advances virtual time at `realDelta * speed` and rebases its anchor on speed changes).
        let simDelta = max(0, durationSeconds(anchor.duration(to: now)))
        let startElapsed = offset
        let targetElapsed = startElapsed + simDelta
        offset = targetElapsed
        anchor = now

        if let lastHR, durationSeconds(lastHR.duration(to: now)) > 20 { bpm = nil }
        if let last = livePace.points.last, targetElapsed - last.elapsed > 15 {
            livePace.expire(at: targetElapsed)
        }

        advanceEngine(from: old, startElapsed: startElapsed, targetElapsed: targetElapsed, targetMeters: max(old.meters, meters))
    }

    private func advanceEngine(
        from old: Engine,
        startElapsed: Double,
        targetElapsed: Double,
        targetMeters: Double
    ) {
        let totalDelta = max(0, targetElapsed - startElapsed)
        let stepCount = totalDelta > 1.0 ? Int(min(ceil(totalDelta), 600.0)) : 1
        let startMeters = old.meters
        #if DEBUG
        let emitIntermediateCues = activeClock.speed > 1.0 && stepCount <= 10
        #endif

        var e = old
        var transitioned = false

        for i in 1...stepCount {
            let prev = e
            let fraction = Double(i) / Double(stepCount)
            let subElapsed = i == stepCount ? targetElapsed : startElapsed + totalDelta * fraction
            let subMeters = i == stepCount ? targetMeters : startMeters + (targetMeters - startMeters) * fraction

            e.update(elapsed: subElapsed, meters: subMeters)
            if i == stepCount || e.finished { trace.measure(e) }

            if e.finished {
                engine = e
                complete()
                return
            }

            if e.results.count != prev.results.count {
                engine = e
                align(e)
                transitioned = true
                #if DEBUG
                if emitIntermediateCues {
                    activeTracker.stageDidChange(e.current?.stage)
                    announce()
                }
                #endif
                continue
            }

            #if DEBUG
            if emitIntermediateCues {
                checkWarnings(previous: prev, current: e)
            }
            #endif
        }

        engine = e
        #if DEBUG
        let emittedDuringSubsteps = emitIntermediateCues
        #else
        let emittedDuringSubsteps = false
        #endif

        if transitioned {
            if !emittedDuringSubsteps {
                activeTracker.stageDidChange(e.current?.stage)
                announce()
            }
            checkpoint()
        } else {
            if !emittedDuringSubsteps {
                checkWarnings(previous: old, current: e)
            }
            if e.elapsed - checkpointTime >= 10 {
                checkpoint()
            }
        }
    }

    private func checkWarnings(previous old: Engine, current e: Engine) {
        guard old.index == e.index else { return }
        switch e.current?.trigger {
        case .time(let duration):
            let oldLeft = duration - Int(old.seconds)
            let newLeft = duration - Int(e.seconds)
            guard newLeft < oldLeft else { return }
            for mark in [10, 3, 2, 1] where newLeft <= mark && mark < oldLeft {
                cue(mark == 10 ? "Ten seconds remaining" : String(mark), kind: .warning)
            }
        case .distance(let goal):
            if goal - old.distance > 500 && goal - e.distance <= 500 {
                cue("500 meters remaining", kind: .warning)
            }
        default:
            break
        }
    }

    func pause() { setPaused(!paused, external: false) }

    private func setPaused(_ value: Bool, external: Bool) {
        guard engine != nil, !busy, !starting, countdown == nil, paused != value else { return }
        if value {
            tick()
            guard let e = engine else { return }
            offset = e.elapsed
            pausedAt = activeClock.now
            paused = true
            task?.cancel()
            task = nil
            if recording && !external { activeTracker.pause() }
            cue("Paused", kind: .pause)
        } else {
            resumeClock()
            if recording && !external { activeTracker.resume() }
            schedule()
            cue("Resumed. " + (engine?.current?.stage.title ?? ""), kind: .resume)
        }
        checkpoint()
    }

    private func resumeClock() {
        anchor = activeClock.now
        bpm = nil
        lastHR = nil
        if let e = engine {
            livePace = LivePace(elapsed: e.elapsed, meters: e.meters)
            let gap = pausedAt.map { durationSeconds($0.duration(to: anchor)) }
                ?? (Date().timeIntervalSince(date) - e.elapsed - trace.pauses.reduce(0) { $0 + $1.duration })
            if gap.isFinite, gap > 0 {
                trace.pauses.append(.init(elapsed: e.elapsed, meters: e.meters, duration: gap))
            }
        }
        pausedAt = nil
        paused = false
    }

    func next() {
        guard !paused, !busy, !starting, countdown == nil, let before = engine else { return }
        tick()
        guard let e = engine, e.results.count == before.results.count else { return }
        engine?.next()
        transition()
    }

    func cooldown() {
        guard !busy, !starting, countdown == nil, engine != nil else { return }
        if !paused { tick() }
        guard let active = engine, active.phase == .warmup || active.phase == .body else { return }
        engine?.beginCooldown()
        guard let e = engine else { return }
        if e.finished {
            complete()
            return
        }
        align(e)
        if paused {
            resumeClock()
            if recording { activeTracker.resume() }
            schedule()
        }
        activeTracker.stageDidChange(e.current?.stage)
        announce()
        checkpoint()
    }

    func finish() {
        if starting || countdown != nil {
            cancelPreparation()
            return
        }
        guard !busy, engine != nil else { return }
        if !paused { tick() }
        guard let currentEngine = engine else { return }
        if currentEngine.elapsed < 1 && currentEngine.results.isEmpty {
            task?.cancel()
            task = nil
            activeTracker.discard()
            removeEntry("active")
            engine = nil
            paused = false
            recording = false
            bpm = nil
            livePace = LivePace()
            lastHR = nil
            banner = nil
            activeAudio.stop()
            return
        }
        engine?.finish()
        complete()
    }

    private func transition() {
        guard let e = engine else { return }
        if e.finished {
            complete()
            return
        }
        align(e)
        activeTracker.stageDidChange(e.current?.stage)
        announce()
        checkpoint()
    }

    private func align(_ e: Engine) {
        livePace = LivePace(elapsed: e.elapsed, meters: e.meters)
        let missing = e.results.count - heart.count
        guard missing > 0 else { return }
        while trace.energyAtSplit.count < e.results.count - 1 { trace.energyAtSplit.append(nil) }
        trace.energyAtSplit.append(energy)
        if missing == 1 {
            heart.append(mean(samples.dropFirst(splitStart)))
        } else {
            for _ in 0..<missing {
                heart.append(nil)
            }
        }
        splitStart = samples.count
    }

    private func mean(_ a: ArraySlice<Double>) -> Double? {
        a.isEmpty ? nil : a.reduce(0, +) / Double(a.count)
    }

    private func record(_ e: Engine) -> Record {
        var averages = heart
        // A Watch batch can cross a boundary after its checkpoint was saved.
        // Older checkpoints lack times, so preserve their recorded split averages.
        if e.finished && trace.pulses.count == samples.count {
            var pulses = trace.pulses[...]
            var end = 0.0
            averages = e.results.map { split in
                end += split.seconds
                let measured = pulses.prefix { $0.elapsed < end }
                pulses = pulses.dropFirst(measured.count)
                return measured.isEmpty ? nil : measured.reduce(0) { $0 + $1.bpm } / Double(measured.count)
            }
        }
        return Record(
            id: id,
            date: date,
            engine: e,
            heart: averages,
            averageHeart: mean(samples[...]),
            energy: energy,
            samples: samples,
            activeSampleStart: splitStart,
            isSimulated: simulatedRun,
            trace: trace
        )
    }

    private func checkpoint() {
        guard let e = engine else { return }
        checkpointTime = e.elapsed
        write("active", record(e), routeToBanner: true)
    }

    private func complete() {
        guard let e = engine else { return }
        task?.cancel()
        task = nil
        align(e)
        let r = record(e)
        insert(r)
        removeEntry("active")
        #if os(watchOS)
        activeSync.sendRecord(r)
        #endif
        engine = nil
        paused = false
        bpm = nil
        livePace = LivePace()
        lastHR = nil
        banner = nil
        selected = r
        cue("Workout complete. Well done.", kind: .complete)
        if recording {
            let tracker = activeTracker
            busy = true
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await tracker.finish()
                } catch {
                    self.error = "Health save failed. " + error.localizedDescription
                }
                self.busy = false
                self.recording = false
            }
        }
    }

    private func announce() {
        guard let e = engine, let s = e.current else { return }
        let prefix: String
        if s.stage == .hard && !e.plan.open && e.totalRounds > 1 {
            let isFinalRound = !e.repeatStack.isEmpty && e.repeatStack.allSatisfy { $0.round == $0.totalRounds }
            prefix = isFinalRound
                ? "Last round. "
                : "Round \(e.round) of \(e.totalRounds). "
        } else {
            prefix = ""
        }
        let label: String
        switch s.trigger {
        case .manual:
            label = s.stage == .walk ? "Walk back down. Tap when ready." : s.stage.title
        case .distance(let m):
            label = "\(s.stage.title) for \(Int(m)) meters"
        case .time(let t):
            if t % 60 == 0 {
                let minutes = t / 60
                label = "\(s.stage.title) for \(minutes) \(minutes == 1 ? "minute" : "minutes")"
            } else {
                label = "\(s.stage.title) for \(t) \(t == 1 ? "second" : "seconds")"
            }
        }
        cue(prefix + label, kind: cueKind(for: s.stage))
    }

    private func cueKind(for stage: Stage) -> CueKind {
        switch stage {
        case .hard: return .startHard
        case .easy, .walk, .cooldown: return .startRecovery
        case .warmup: return .startWarmup
        }
    }

    private func cue(_ text: String, kind: CueKind) {
        activeAudio.play(text, kind: kind, voice: voice, tones: tones, haptics: haptics)
    }

    // MARK: - DEBUG Simulator Helpers

    #if DEBUG
    func debugJumpNearStageEnd() {
        guard !busy, !starting, countdown == nil, engine != nil else { return }
        if !paused { tick() }
        guard let e = engine, let step = e.current else { return }

        switch step.trigger {
        case .time(let duration):
            let delta = max(0, Double(duration) - 4.0 - e.seconds)
            guard delta > 0 else { return }
            let canMeasureDistance = sim.enabled && sim.isMoving && sim.fault != .locationDenied && recording
            let extraMeters = canMeasureDistance ? delta * Self.simulatedSpeedMPS(for: step.stage) : 0
            debugAdvance(seconds: delta, extraMeters: extraMeters)
        case .distance(let goal):
            let deltaMeters = max(0, goal - 20.0 - e.distance)
            guard deltaMeters > 0 else { return }
            let deltaSeconds = deltaMeters / Self.simulatedSpeedMPS(for: step.stage)
            debugAdvance(seconds: deltaSeconds, extraMeters: deltaMeters)
        case .manual:
            debugJumpToNextStage()
        }
    }

    func debugJumpToNextStage() {
        guard !busy, !starting, countdown == nil, engine != nil else { return }
        if !paused {
            next()
            return
        }
        engine?.next()
        transition()
    }

    func debugSeedHistory() {
        for record in SimulatorEnvironment.seedRecords() {
            insert(record)
        }
    }

    func debugClearHistory() {
        if let db = store?.mainContext {
            do {
                let keysToRemove = entryCache.keys.filter { $0.hasPrefix("run.") || $0 == "active" }
                for key in keysToRemove {
                    if let row = entryCache.removeValue(forKey: key) {
                        db.delete(row)
                    }
                }
                if !keysToRemove.isEmpty {
                    try db.save()
                }
            } catch {
                db.rollback()
                self.error = error.localizedDescription
            }
        }
        history = []
        selected = nil
        if engine != nil && !recording {
            task?.cancel()
            task = nil
            engine = nil
            paused = false
            banner = nil
        }
    }

    func debugClearPlans() {
        removeEntry("plans")
        saved = []
        #if os(iOS)
        activeSync.sendPlans([])
        #endif
    }

    func debugInjectWatchRecord() {
        let plan = Plan.presets[0]
        var simEngine = Engine(plan: plan)
        var t = 0.0
        var d = 0.0
        var splitHearts: [Double?] = []
        var allSamples: [Double] = []

        while let step = simEngine.current {
            let duration: Double
            let speedMPS = Self.simulatedSpeedMPS(for: step.stage)
            let baseHR: Double
            switch step.trigger {
            case .time(let seconds):
                duration = Double(seconds)
            case .distance(let goal):
                duration = goal / speedMPS
            case .manual:
                duration = 60
            }
            switch step.stage {
            case .hard: baseHR = 172
            case .easy, .warmup, .cooldown: baseHR = 144
            case .walk: baseHR = 120
            }
            t += duration
            d += duration * speedMPS
            simEngine.update(elapsed: t, meters: d)
            let stageSamples = (0..<8).map { i in baseHR + Double(i % 3) - 1.0 }
            allSamples.append(contentsOf: stageSamples)
            splitHearts.append(stageSamples.reduce(0, +) / Double(stageSamples.count))
        }

        let watchRecord = Record(
            id: UUID(uuidString: "57A7C400-2026-4100-9000-000000000001")!,
            date: Date().addingTimeInterval(-300),
            engine: simEngine,
            heart: splitHearts,
            averageHeart: mean(allSamples[...]),
            energy: 412,
            samples: allSamples,
            activeSampleStart: allSamples.count,
            isSimulated: true
        )

        if !sim.enabled {
            sim.sync.connect(
                onPlans: { _ in true },
                onRecord: { [weak self] record in
                    #if os(iOS)
                    self?.insert(record)
                    #endif
                }
            )
        }
        sim.sync.simulateIncomingWatchRecord(watchRecord)
    }

    func debugToggleSimulatedMode(_ on: Bool) {
        guard engine == nil, countdown == nil, !starting, !busy else {
            banner = "Finish the current run before switching simulator mode."
            return
        }
        sim.enabled = on
        isSimulating = on
        wireActiveServices()
    }

    func applyDebugLaunchArgumentsIfNeeded(_ arguments: [String] = ProcessInfo.processInfo.arguments) {
        guard !appliedLaunchArguments else { return }
        let knownFlags: Set<String> = [
            "--seed-history", "--clear-history", "--clear-plans", "--reset-store",
            "--speed", "--skip-countdown", "--fault", "--auto-start", "--jump-stages",
            "--advance-seconds", "--advance-meters", "--pause-after-start", "--open-summary"
        ]
        guard arguments.contains(where: { knownFlags.contains($0) }) else { return }
        appliedLaunchArguments = true

        func value(after flag: String) -> String? {
            guard let idx = arguments.firstIndex(of: flag), idx + 1 < arguments.count else { return nil }
            return arguments[idx + 1]
        }

        let resetStore = arguments.contains("--reset-store")
        let clearHistory = resetStore || arguments.contains("--clear-history")
        let clearPlans = resetStore || arguments.contains("--clear-plans")
        let seedHistory = arguments.contains("--seed-history")
        let skipCountdown = arguments.contains("--skip-countdown")
        let pauseAfterStart = arguments.contains("--pause-after-start")
        let openSummary = arguments.contains("--open-summary")
        let speedValue = value(after: "--speed").flatMap(Double.init)
        let faultValue = value(after: "--fault").flatMap { raw in
            SimulatorFault.allCases.first { $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame }
        }
        let autoStartIndex = value(after: "--auto-start").flatMap(Int.init)
        let jumpStages = value(after: "--jump-stages").flatMap(Int.init) ?? 0
        let advanceSeconds = value(after: "--advance-seconds").flatMap(Double.init)
        let advanceMeters = value(after: "--advance-meters").flatMap(Double.init)

        #if os(iOS)
        if resetStore {
            training = TrainingState()
            if entryCache["training"] != nil { removeEntry("training") }
        }
        #endif
        if clearHistory {
            debugClearHistory()
        }
        if clearPlans {
            debugClearPlans()
        }
        if seedHistory {
            debugSeedHistory()
        }
        #if os(watchOS) && targetEnvironment(simulator)
        if resetStore && arguments.contains("--training-example") {
            var plan = Plan(name: "Easy run", steps: [Step(stage: .easy, trigger: .time(1500))])
            plan.scheduledDay = Calendar.current.startOfDay(for: .now)
            saved = [plan]
        }
        #elseif os(iOS) && targetEnvironment(simulator)
        if resetStore && arguments.contains("--race-example") {
            let start = Date().trainingDay
            var goal = RunGoal()
            goal.started = start
            goal.event = start.addingDays(56)
            goal.level = .regular
            goal.metres = 42195
            goal.aim = .steady
            goal.limit = 60
            goal.baselineMinutes = 40
            goal.days = Set([0, 2, 5].map { start.addingDays($0).weekdayIndex })
            var state = TrainingState()
            state.routine.backups = Set([1, 3].map { start.addingDays($0).weekdayIndex })
            try? state.schedule.replaceGoal(goal, history: [])
            _ = saveTraining(state)
        }
        if resetStore && arguments.contains("--training-example") {
            var goal = RunGoal()
            goal.level = .regular
            goal.baselineMinutes = 35
            goal.limit = 60
            goal.started = Date().trainingDay.addingDays(-24)
            goal.days = Set(1...7)
            var state = TrainingState()
            let start = Date().trainingDay.addingDays(-2)
            var runs = [PlannedRun]()
            // Keep the longest comfortable effort outside the seven-day history window.
            for (i, distance) in [4200.0, 5400, 6800, 5200].enumerated() {
                let day = start.addingDays(7 * (i - 3))
                let session = PlannedRun.easy(on: day, minutes: 40, walking: false)
                var engine = Engine(plan: session.plan)
                engine.update(elapsed: 2400, meters: distance)
                let r = Record(id: UUID(), date: day, engine: engine, heart: [], averageHeart: nil, energy: nil,
                               samples: [], isSimulated: true)
                insert(r)
                state.checkins[r.id] = .comfortable
                runs.append(session)
            }
            runs.append(.easy(on: start.addingDays(2), minutes: 25, walking: false))
            runs.append(.easy(on: start.addingDays(4), minutes: 40, walking: false))
            state.schedule = TrainingSchedule(goal: goal, sessions: runs, week: 4, weekStart: start)
            saveTraining(state)
        }
        #endif

        let needsSimulator = skipCountdown || speedValue != nil || faultValue != nil || autoStartIndex != nil
        if needsSimulator && !sim.enabled && engine == nil && countdown == nil {
            debugToggleSimulatedMode(true)
        }
        if let speedValue, speedValue > 0 {
            sim.speed = speedValue
            sim.clock.speed = speedValue
        }
        if skipCountdown {
            sim.skipCountdown = true
        }
        if let faultValue {
            sim.fault = faultValue
        }

        if let autoStartIndex, Plan.presets.indices.contains(autoStartIndex) {
            if engine != nil && !recording {
                task?.cancel()
                task = nil
                engine = nil
                paused = false
                banner = nil
                removeEntry("active")
            }
            let plan = Plan.presets[autoStartIndex]
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.start(plan)
                for _ in 0..<200 {
                    if !self.starting && self.countdown == nil { break }
                    try? await Task.sleep(for: .milliseconds(25))
                }
                guard self.engine != nil else { return }

                if jumpStages > 0 {
                    for _ in 0..<jumpStages {
                        guard self.engine != nil else { break }
                        self.debugJumpToNextStage()
                    }
                }
                if let advanceSeconds, advanceSeconds > 0, let stage = self.engine?.current?.stage {
                    let canMeasureDistance = self.sim.isMoving && self.sim.fault != .locationDenied && self.recording
                    let metersDelta = advanceMeters ?? (canMeasureDistance ? advanceSeconds * Self.simulatedSpeedMPS(for: stage) : 0)
                    self.debugAdvance(seconds: advanceSeconds, extraMeters: metersDelta)
                } else if let advanceMeters, advanceMeters > 0 {
                    self.debugAdvance(seconds: 0, extraMeters: advanceMeters)
                }
                if pauseAfterStart && !self.paused && self.engine != nil {
                    self.pause()
                }
                if openSummary && self.engine != nil {
                    if let current = self.engine, current.elapsed < 1 && current.results.isEmpty {
                        self.debugAdvance(seconds: 2, extraMeters: 0)
                    }
                    self.finish()
                }
            }
        } else if openSummary {
            if value(after: "--summary-preset") == "mixed" {
                selected = SimulatorEnvironment.mixedRecoveryRecord()
                return
            }
            if history.isEmpty && !clearHistory {
                debugSeedHistory()
            }
            if let index = value(after: "--summary-preset").flatMap(Int.init), Plan.presets.indices.contains(index) {
                selected = history.first { $0.isSimulated && $0.engine.plan.id == Plan.presets[index].id }
            } else {
                selected = history.first
            }
        }
    }

    private func debugAdvance(seconds: Double, extraMeters: Double) {
        guard let old = engine, !old.finished else { return }
        simulatedRun = true
        let startElapsed = offset
        let targetElapsed = startElapsed + max(0, seconds)
        offset = targetElapsed
        anchor = activeClock.now

        if extraMeters > 0 {
            if sim.enabled {
                sim.tracker.simulateDistanceBoost(extraMeters)
            }
            meters = max(meters, old.meters + extraMeters)
        }
        advanceEngine(
            from: old,
            startElapsed: startElapsed,
            targetElapsed: targetElapsed,
            targetMeters: max(old.meters, meters)
        )
    }

    private static func simulatedSpeedMPS(for stage: Stage) -> Double {
        switch stage {
        case .hard: return 1000.0 / 240.0
        case .easy: return 1000.0 / 345.0
        case .walk: return 1000.0 / 600.0
        case .warmup, .cooldown: return 1000.0 / 360.0
        }
    }
    #endif
}
