#if DEBUG
import Combine
import Foundation
import RunCore

enum SimulatorFault: String, CaseIterable, Identifiable, Sendable {
    case none
    case healthDenied
    case locationDenied
    case noHeartRate
    case midRunFailure

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "None"
        case .healthDenied: return "Health permission denied"
        case .locationDenied: return "Location denied"
        case .noHeartRate: return "No heart rate"
        case .midRunFailure: return "Mid-run failure (5s)"
        }
    }
}

@MainActor
final class AdjustableClock: RunClock {
    private var realAnchor: ContinuousClock.Instant = ContinuousClock.now
    private var virtualAnchor: ContinuousClock.Instant = ContinuousClock.now
    private var _speed: Double = 1.0

    var speed: Double {
        get { _speed }
        set {
            let clamped = max(0.1, min(newValue, 120.0))
            guard clamped != _speed else { return }
            virtualAnchor = now
            realAnchor = ContinuousClock.now
            _speed = clamped
        }
    }

    var now: ContinuousClock.Instant {
        let delta = realAnchor.duration(to: ContinuousClock.now)
        let realSeconds = Double(delta.components.seconds) + Double(delta.components.attoseconds) / 1e18
        return virtualAnchor.advanced(by: .seconds(realSeconds * _speed))
    }

    func sleep(for duration: Duration) async throws {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        guard seconds > 0 else { return }
        let scaled = seconds / _speed
        let realSeconds = _speed >= 10.0 ? max(0.05, scaled) : max(0.01, scaled)
        try await Task.sleep(for: .seconds(realSeconds))
    }
}

@MainActor
final class SimulatedTracker: WorkoutTracking {
    var isSimulated: Bool { true }
    var onInterrupted: (() -> Void)?
    var onResumed: (() -> Void)?
    var onTerminated: ((String) -> Void)?

    private weak var env: SimulatorEnvironment?
    private var running = false
    private var paused = false
    private var prepared = false
    private var currentStage: Stage = .warmup
    private var meters = 0.0
    private var heartRate = 112.0
    private var energy = 0.0
    private var simulatedElapsed = 0.0
    private var lastTick: ContinuousClock.Instant?
    private var tickTask: Task<Void, Never>?
    private var onSample: (@MainActor (WorkoutSample) -> Void)?
    private var onError: (@MainActor (String) -> Void)?
    private var midRunFailureFired = false
    private var locationDeniedReported = false

    init(env: SimulatorEnvironment) {
        self.env = env
    }

    func authorize() async throws {
        if env?.fault == .healthDenied {
            throw Tracker.Failure.denied
        }
    }

    func prepare() throws {
        if env?.fault == .healthDenied {
            throw Tracker.Failure.denied
        }
        prepared = true
    }

    func start(
        id: UUID,
        onSample: @escaping @MainActor (WorkoutSample) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) async throws {
        if env?.fault == .healthDenied {
            throw Tracker.Failure.denied
        }
        _ = id
        tickTask?.cancel()
        tickTask = nil

        prepared = false
        running = true
        paused = false
        meters = 0.0
        heartRate = 112.0
        energy = 0.0
        simulatedElapsed = 0.0
        midRunFailureFired = false
        locationDeniedReported = false
        self.onSample = onSample
        self.onError = onError
        lastTick = env?.clock.now ?? ContinuousClock.now

        if env?.fault == .locationDenied {
            locationDeniedReported = true
            onError("Location permission denied (Simulated). Distance intervals require manual skipping.")
        }

        startTickLoop()
    }

    func stageDidChange(_ stage: Stage?) {
        if let stage {
            currentStage = stage
        }
    }

    func pause() {
        guard running, !paused else { return }
        paused = true
        tickTask?.cancel()
        tickTask = nil
    }

    func resume() {
        guard running, paused else { return }
        paused = false
        lastTick = env?.clock.now ?? ContinuousClock.now
        startTickLoop()
    }

    func finish() async throws {
        stopInternal()
    }

    func discard() {
        stopInternal()
    }

    func simulateDistanceBoost(_ extraMeters: Double) {
        guard running, !paused, extraMeters.isFinite, extraMeters > 0 else { return }
        let fault = env?.fault ?? .none
        guard fault != .locationDenied else { return }

        meters += extraMeters
        energy += (extraMeters / 15.0) * 1.05
        let (speed, _) = stageTargets(for: currentStage)
        let pace = (env?.isMoving ?? true) ? (1000.0 / speed) : nil
        let hr: Double? = fault == .noHeartRate ? nil : heartRate

        onSample?(WorkoutSample(
            meters: meters,
            heartRate: hr,
            paceSecondsPerKm: pace,
            activeEnergyKcal: energy
        ))
    }

    func triggerInterruption() {
        guard running, !paused else { return }
        paused = true
        tickTask?.cancel()
        tickTask = nil
        onInterrupted?()
    }

    func triggerResume() {
        guard running, paused else { return }
        paused = false
        lastTick = env?.clock.now ?? ContinuousClock.now
        startTickLoop()
        onResumed?()
    }

    func triggerSessionDrop() {
        guard running else { return }
        running = false
        paused = true
        tickTask?.cancel()
        tickTask = nil
        onTerminated?("Health session interrupted (Simulated).")
    }

    // MARK: - Private simulation loop

    private func stopInternal() {
        tickTask?.cancel()
        tickTask = nil
        running = false
        paused = false
        prepared = false
        currentStage = .warmup
        lastTick = nil
        onSample = nil
        onError = nil
    }

    private func startTickLoop() {
        tickTask?.cancel()
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.running, !self.paused else { return }
                let speed = self.env?.speed ?? 1.0
                let realInterval: Duration = speed >= 10.0 ? .milliseconds(50) : .milliseconds(200)
                do {
                    try await Task.sleep(for: realInterval)
                } catch {
                    return
                }
                self.stepSimulation()
            }
        }
    }

    private func stageTargets(for stage: Stage) -> (speedMetersPerSecond: Double, targetHeartRate: Double) {
        switch stage {
        case .hard:
            return (1000.0 / 240.0, 172.0) // ~4:00/km
        case .easy:
            return (1000.0 / 345.0, 142.0) // ~5:45/km
        case .walk:
            return (1000.0 / 600.0, 110.0) // ~10:00/km
        case .warmup, .cooldown:
            return (1000.0 / 360.0, 132.0) // ~6:00/km
        }
    }

    private func stepSimulation() {
        guard running, !paused else { return }

        let now = env?.clock.now ?? ContinuousClock.now
        let previous = lastTick ?? now
        lastTick = now
        let delta = previous.duration(to: now)
        let rawDt = Double(delta.components.seconds) + Double(delta.components.attoseconds) / 1e18
        let dt = max(0.0, min(rawDt, 30.0))
        guard dt > 0 else { return }

        simulatedElapsed += dt
        let fault = env?.fault ?? .none

        if fault == .midRunFailure, !midRunFailureFired, simulatedElapsed >= 5.0 {
            midRunFailureFired = true
            triggerSessionDrop()
            return
        }

        if fault == .locationDenied, !locationDeniedReported {
            locationDeniedReported = true
            onError?("Location permission denied (Simulated). Distance intervals require manual skipping.")
        }

        let isMoving = env?.isMoving ?? true
        let (baseSpeed, stageTargetHR) = stageTargets(for: currentStage)

        let emittedPace: Double?
        let emittedHR: Double

        if isMoving {
            let cadenceWave = 1.0 + sin(simulatedElapsed * 0.13) * 0.015
            let easing = env?.simulateEasing == true && currentStage == .hard && simulatedElapsed >= 12
            let actualSpeed = baseSpeed * cadenceWave * (easing ? 0.85 : 1)
            let deltaMeters = actualSpeed * dt
            let alpha = 1.0 - exp(-dt / 14.0)
            heartRate += (stageTargetHR - heartRate) * alpha
            emittedHR = heartRate + sin(simulatedElapsed * 0.31) * 2.0
            energy += (deltaMeters / 15.0) * 1.05

            if fault == .locationDenied {
                emittedPace = nil
            } else {
                meters += deltaMeters
                emittedPace = 1000.0 / actualSpeed
            }
        } else {
            let alpha = 1.0 - exp(-dt / 18.0)
            heartRate += (95.0 - heartRate) * alpha
            emittedHR = heartRate + sin(simulatedElapsed * 0.25) * 1.5
            emittedPace = nil
        }

        let sample = WorkoutSample(
            meters: fault == .locationDenied ? 0.0 : meters,
            heartRate: fault == .noHeartRate ? nil : emittedHR,
            paceSecondsPerKm: emittedPace,
            activeEnergyKcal: energy
        )
        onSample?(sample)
    }
}

@MainActor
final class SimulatedSync: DeviceSyncing {
    var onError: ((String) -> Void)?
    var isStored: ((UUID) -> Bool)?

    private weak var env: SimulatorEnvironment?
    private var onPlans: (([Plan]) -> Bool)?
    private var onRecord: ((Record) -> Void)?

    private var queuedPlans: [Plan]?
    private var queuedOutgoingRecords: [Record] = []
    private var queuedIncomingRecords: [Record] = []

    private(set) var deliveredPlansCount = 0
    private(set) var deliveredOutgoingRecordsCount = 0

    init(env: SimulatorEnvironment) {
        self.env = env
    }

    func connect(onPlans: @escaping ([Plan]) -> Bool, onRecord: @escaping (Record) -> Void) {
        self.onPlans = onPlans
        self.onRecord = onRecord
        flushIfConnected()
    }

    func sendPlans(_ plans: [Plan]) {
        if env?.isDisconnected == true {
            queuedPlans = plans
            onError?("Workout sync is pending (Simulated offline). Will sync when reconnected.")
            return
        }
        queuedPlans = nil
        deliveredPlansCount += 1
    }

    func sendRecord(_ record: Record) {
        if env?.isDisconnected == true {
            if !queuedOutgoingRecords.contains(where: { $0.id == record.id }) {
                queuedOutgoingRecords.append(record)
            }
            onError?("Run queued for iPhone sync (Simulated offline). Will sync when reconnected.")
            return
        }
        deliveredOutgoingRecordsCount += 1
    }

    func simulateIncomingWatchRecord(_ record: Record) {
        if env?.isDisconnected == true {
            if !queuedIncomingRecords.contains(where: { $0.id == record.id }) {
                queuedIncomingRecords.append(record)
            }
            return
        }
        deliverIncoming(record)
    }

    func flushIfConnected() {
        guard env?.isDisconnected != true else { return }

        if queuedPlans != nil {
            queuedPlans = nil
            deliveredPlansCount += 1
        }

        if !queuedOutgoingRecords.isEmpty {
            deliveredOutgoingRecordsCount += queuedOutgoingRecords.count
            queuedOutgoingRecords.removeAll()
        }

        if !queuedIncomingRecords.isEmpty {
            let pending = queuedIncomingRecords
            queuedIncomingRecords.removeAll()
            for record in pending {
                deliverIncoming(record)
            }
        }
    }

    private func deliverIncoming(_ record: Record) {
        guard let onRecord else {
            if !queuedIncomingRecords.contains(where: { $0.id == record.id }) {
                queuedIncomingRecords.append(record)
            }
            return
        }
        onRecord(record)
        if isStored?(record.id) == false,
           !queuedIncomingRecords.contains(where: { $0.id == record.id }) {
            queuedIncomingRecords.append(record)
        }
    }
}

@MainActor
final class DebugCueProxy: CuePlaying {
    private weak var env: SimulatorEnvironment?
    private let underlying: Cues?

    init(env: SimulatorEnvironment) {
        self.env = env
        let silent = ProcessInfo.processInfo.arguments.contains("--silent-cues")
        self.underlying = silent ? nil : Cues()
    }

    func play(_ message: String, kind: CueKind, voice: Bool, tones: Bool, haptics: Bool) {
        env?.lastCueText = message
        if let env {
            env.cueHistory.append(message)
            if env.cueHistory.count > 50 {
                env.cueHistory.removeFirst(env.cueHistory.count - 50)
            }
        }
        underlying?.play(message, kind: kind, voice: voice, tones: tones, haptics: haptics)
    }

    func stop() {
        underlying?.stop()
    }
}

@MainActor
final class SimulatorEnvironment: ObservableObject {
    @Published var enabled: Bool
    @Published var speed: Double = 1.0 {
        didSet { clock.speed = speed }
    }
    @Published var isMoving: Bool = true
    let simulateEasing: Bool
    @Published var fault: SimulatorFault = .none
    @Published var isDisconnected: Bool = false {
        didSet {
            if !isDisconnected {
                sync.flushIfConnected()
            }
        }
    }
    @Published var skipCountdown: Bool = false
    @Published var lastCueText: String?
    @Published var cueHistory: [String] = []

    let clock = AdjustableClock()
    lazy var tracker = SimulatedTracker(env: self)
    lazy var sync = SimulatedSync(env: self)
    lazy var cues = DebugCueProxy(env: self)

    init() {
        let args = ProcessInfo.processInfo.arguments
        #if targetEnvironment(simulator)
        self.enabled = !args.contains("--real-sensors")
        #else
        self.enabled = args.contains("--sim")
        #endif
        self.skipCountdown = args.contains("--skip-countdown")
        self.simulateEasing = args.contains("--simulate-easing")
    }

    func triggerInterruption() {
        tracker.triggerInterruption()
    }

    func triggerResume() {
        tracker.triggerResume()
    }

    func triggerSessionDrop() {
        tracker.triggerSessionDrop()
    }

    /// Builds completed Records driven through the real RunCore Engine
    /// with deterministic UUIDs so repeated seeding never duplicates records.
    static func seedRecords() -> [Record] {
        let now = Date()
        let norwegian = Plan.presets[0]       // Norwegian 4×4: 4×(4m hard, 3m easy), no final recovery
        let strongKm = Plan.presets[3]        // Strong Kilometers: 5×(1km hard, 1m walk), no final recovery

        // Norwegian 4×4 #1 (21 days ago): 4:22/km hard pace (262 s/km), avg 166 bpm, 4.95 km
        let n1 = simulateRecord(
            id: UUID(uuidString: "A1000000-5140-4000-8000-000000000001")!,
            plan: norwegian,
            date: now.addingTimeInterval(-21 * 86_400),
            splits: [
                (240, 906.0), (180, 428.0),
                (240, 912.0), (180, 429.0),
                (240, 920.0), (180, 428.878),
                (240, 926.122)
            ],
            targetAverageHeart: 166.0
        )

        // Norwegian 4×4 #2 (10 days ago): 4:11/km hard pace (251 s/km), avg 164 bpm, 5.15 km
        let n2 = simulateRecord(
            id: UUID(uuidString: "A1000000-5140-4000-8000-000000000002")!,
            plan: norwegian,
            date: now.addingTimeInterval(-10 * 86_400),
            splits: [
                (240, 948.0), (180, 441.0),
                (240, 954.0), (180, 442.0),
                (240, 960.0), (180, 442.299),
                (240, 962.701)
            ],
            targetAverageHeart: 164.0
        )

        // Norwegian 4×4 #3 (2 days ago): 4:01/km hard pace (241 s/km), avg 162 bpm, 5.34 km
        // 262 - 241 = 21 sec/km faster trend!
        let n3 = simulateRecord(
            id: UUID(uuidString: "A1000000-5140-4000-8000-000000000003")!,
            plan: norwegian,
            date: now.addingTimeInterval(-2 * 86_400),
            splits: [
                (240, 990.0), (180, 452.0),
                (240, 994.0), (180, 452.0),
                (240, 998.0), (180, 452.598),
                (240, 1001.402)
            ],
            targetAverageHeart: 162.0
        )

        // Strong Kilometers (5 days ago): 5×1km @ 3:58/km (238 s/km) + 4×1m walks, avg 168 bpm, 5.32 km
        let sk = simulateRecord(
            id: UUID(uuidString: "A1000000-5140-4000-8000-000000000004")!,
            plan: strongKm,
            date: now.addingTimeInterval(-5 * 86_400),
            splits: [
                (241.0, 1000.0), (60.0, 80.0),
                (239.0, 1000.0), (60.0, 80.0),
                (238.0, 1000.0), (60.0, 80.0),
                (237.0, 1000.0), (60.0, 80.0),
                (235.0, 1000.0)
            ],
            targetAverageHeart: 168.0
        )

        let pyramid = simulateRecord(
            id: UUID(uuidString: "A1000000-5140-4000-8000-000000000005")!,
            plan: Plan.presets[5],
            date: now.addingTimeInterval(-15 * 86_400),
            splits: [(60, 162), (30, 68), (120, 355), (60, 134), (180, 508),
                     (90, 192), (120, 298), (60, 132), (60, 184)],
            targetAverageHeart: 158
        )
        return [n3, sk, n2, pyramid, n1]
    }

    static func mixedRecoveryRecord() -> Record {
        let stages: [Stage] = [.hard, .easy, .hard, .walk, .hard]
        let plan = Plan(name: "Mixed recoveries", steps: stages.map { Step(stage: $0, trigger: .time(60)) })
        return simulateRecord(id: UUID(), plan: plan, date: .now,
                              splits: [(60, 200), (60, 125), (60, 200), (60, 80), (60, 200)],
                              targetAverageHeart: 155)
    }

    private static func simulateRecord(
        id: UUID,
        plan: Plan,
        date: Date,
        splits: [(seconds: Double, meters: Double)],
        targetAverageHeart: Double
    ) -> Record {
        var engine = Engine(plan: plan)
        var cumulativeSeconds = 0.0
        var cumulativeMeters = 0.0
        var trace = RunTrace()
        var boundaries: [(start: Double, end: Double, stage: Stage)] = []

        for split in splits {
            let stage = engine.current?.stage ?? .hard
            let start = cumulativeSeconds
            for t in stride(from: 5.0, to: split.seconds, by: 5) {
                let fraction = t / split.seconds
                let progression = fraction + 0.11 * min(fraction, 1 - fraction)
                trace.distances.append(.init(elapsed: start + t, meters: cumulativeMeters + split.meters * progression))
            }
            cumulativeSeconds += split.seconds
            cumulativeMeters += split.meters
            boundaries.append((start: start, end: cumulativeSeconds, stage: stage))
            engine.update(elapsed: cumulativeSeconds, meters: cumulativeMeters)
        }
        if !engine.finished {
            engine.finish()
        }

        let totalDuration = max(engine.elapsed, 1.0)
        let sampleCount = Int(totalDuration / 5)
        var rawSamples: [Double] = []
        rawSamples.reserveCapacity(sampleCount)

        var currentHR = targetAverageHeart - 24.0
        var sampleTimes: [Double] = []
        sampleTimes.reserveCapacity(sampleCount)

        for i in 0..<sampleCount {
            let t = (Double(i) + 0.5) / Double(sampleCount) * totalDuration
            sampleTimes.append(t)
            let progress = t / totalDuration
            let stage = boundaries.first(where: { t >= $0.start && t < $0.end })?.stage
                ?? boundaries.last?.stage ?? .hard

            let stageTarget: Double
            switch stage {
            case .hard:
                stageTarget = targetAverageHeart + 11.0 + progress * 6.0
            case .easy:
                stageTarget = targetAverageHeart - 17.0 + progress * 4.0
            case .walk:
                stageTarget = targetAverageHeart - 28.0 + progress * 3.0
            case .warmup, .cooldown:
                stageTarget = targetAverageHeart - 20.0
            }

            let stepDt = totalDuration / Double(sampleCount)
            let alpha = 1.0 - exp(-stepDt / 26.0)
            currentHR += (stageTarget - currentHR) * alpha
            let oscillation = sin(Double(i) * 0.72) * 1.4
            rawSamples.append(currentHR + oscillation)
        }

        let rawMean = rawSamples.reduce(0.0, +) / Double(rawSamples.count)
        let shift = targetAverageHeart - rawMean
        let samples = rawSamples.map { max(95.0, min(196.0, ($0 + shift).rounded())) }
        trace.pulses = zip(sampleTimes, samples).map { .init(elapsed: $0, bpm: $1) }
        let averageHeart = samples.reduce(0.0, +) / Double(samples.count)

        let splitHearts: [Double?] = boundaries.map { window in
            let inside = zip(sampleTimes, samples).compactMap { time, hr in
                (time >= window.start && time < window.end) ? hr : nil
            }
            if !inside.isEmpty {
                return inside.reduce(0.0, +) / Double(inside.count)
            }
            let midpoint = (window.start + window.end) * 0.5
            let nearestIndex = sampleTimes.enumerated().min(by: {
                abs($0.element - midpoint) < abs($1.element - midpoint)
            })?.offset ?? 0
            return samples[nearestIndex]
        }

        let energy = (engine.meters / 1000.0 * 70.0).rounded()

        return Record(
            id: id,
            date: date,
            engine: engine,
            heart: splitHearts,
            averageHeart: averageHeart,
            energy: energy,
            samples: samples,
            activeSampleStart: nil,
            isSimulated: true,
            trace: trace
        )
    }
}
#endif
