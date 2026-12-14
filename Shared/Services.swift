import Foundation
import RunCore

/// HealthKit can report the same distance on a later heart or energy callback.
/// The observation time belongs to the increase, never to the callback.
struct WorkoutDistance {
    private(set) var meters = 0.0
    private(set) var measuredAt: Date?

    mutating func observe(_ total: Double, at date: Date) {
        guard total.isFinite, total > meters else { return }
        meters = total
        measuredAt = date
    }

    func age(at now: Date = Date()) -> TimeInterval {
        guard let measuredAt, measuredAt <= now else { return .infinity }
        return now.timeIntervalSince(measuredAt)
    }
}

struct WorkoutSample: Equatable, Sendable {
    var meters: Double
    var heartRate: Double?
    var paceSecondsPerKm: Double?
    var activeEnergyKcal: Double?
    var heartRateAge: TimeInterval = 0
    var speedAge: TimeInterval = 0
    var distanceAge: TimeInterval = 0
}

enum CueKind: Equatable, Sendable {
    case countdown
    case warning
    case startHard
    case startRecovery
    case startWarmup
    case pause
    case resume
    case complete
}

@MainActor
protocol WorkoutTracking: AnyObject {
    var isSimulated: Bool { get }
    var onInterrupted: (() -> Void)? { get set }
    var onResumed: (() -> Void)? { get set }
    var onTerminated: ((String) -> Void)? { get set }

    func authorize() async throws
    func prepare() throws
    func start(
        id: UUID,
        onSample: @escaping @MainActor (WorkoutSample) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) async throws
    func pause()
    func resume()
    func finish() async throws
    func discard()
    func stageDidChange(_ stage: Stage?)
    func recoverOrphanedSessionIfNeeded() async
}

extension WorkoutTracking {
    var isSimulated: Bool { false }
    func stageDidChange(_ stage: Stage?) {}
    func recoverOrphanedSessionIfNeeded() async {}
}

@MainActor
protocol CuePlaying: AnyObject {
    func play(_ message: String, kind: CueKind, voice: Bool, tones: Bool, haptics: Bool)
    func stop()
}

@MainActor
protocol RunClock: AnyObject {
    var now: ContinuousClock.Instant { get }
    var speed: Double { get set }
    func sleep(for duration: Duration) async throws
}

@MainActor
final class SystemClock: RunClock {
    var now: ContinuousClock.Instant { ContinuousClock.now }

    var speed: Double {
        get { 1.0 }
        set { _ = newValue }
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

@MainActor
protocol DeviceSyncing: AnyObject {
    var onError: ((String) -> Void)? { get set }
    var isStored: ((UUID) -> Bool)? { get set }

    func connect(onPlans: @escaping ([Plan]) -> Bool, onRecord: @escaping (Record) -> Void)
    func sendPlans(_ plans: [Plan])
    func sendRecord(_ record: Record)
}
