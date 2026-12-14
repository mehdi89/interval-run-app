import CoreLocation
import Foundation
import HealthKit
import RunCore

/// Only the recording device creates a Tracker. Its live builder owns the
/// workout write. Core Location contributes the route series (attached lazily
/// via `builder.seriesBuilder(for:)`) and provides a local-only iOS distance
/// fallback when HealthKit has not yet delivered distance samples.
@MainActor
final class Tracker: NSObject, WorkoutTracking {
    private let store = HKHealthStore()
    private let location = CLLocationManager()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var route: HKWorkoutRouteBuilder?
    private var routeWrite: Task<Void, Never>?
    private var stopContinuation: CheckedContinuation<Void, Never>?
    private var locationAuthContinuation: CheckedContinuation<Void, Never>?

    private var prepared = false
    private var paused = false
    private var desiredPaused = false
    private var awaitingTargetState: HKWorkoutSessionState?
    private var awaitingTargetDeadline: ContinuousClock.Instant?
    private var stopping = false
    private var finishInvoked = false
    private var hasReportedTermination = false

    private var routeFailed = false
    private var hkDistanceReceived = false
    private var collectingSince: Date?
    private var distance = WorkoutDistance()
    private var lastGPSLocation: CLLocation?
    private var lastPulseDate: Date?
    private var lastSpeedDate: Date?

    private var samples: (@MainActor (WorkoutSample) -> Void)?
    private var report: (@MainActor (String) -> Void)?

    var onInterrupted: (() -> Void)?
    var onResumed: (() -> Void)?
    var onTerminated: ((String) -> Void)?

    enum Failure: LocalizedError {
        case unavailable, denied, active, interrupted

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "Health tracking is unavailable on this device."
            case .denied:
                return "Allow Interval Run to write workouts in Health to record your run."
            case .active:
                return "A recording is already active."
            case .interrupted:
                return "Health tracking was interrupted. This run may only be available locally."
            }
        }
    }

    func recoverOrphanedSessionIfNeeded() async {
        guard HKHealthStore.isHealthDataAvailable(), session == nil, !stopping else { return }
        guard let orphaned = try? await store.recoverActiveWorkoutSession() else { return }
        guard session == nil, !stopping else { return }
        orphaned.associatedWorkoutBuilder().discardWorkout()
        if orphaned.state != .ended {
            orphaned.end()
        }
    }

    func authorize() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw Failure.unavailable }
        guard session == nil, !stopping else { throw Failure.active }

        let workout = HKObjectType.workoutType()
        let routeType = HKSeriesType.workoutRoute()
        let read: Set<HKObjectType> = [
            workout,
            HKQuantityType(.heartRate),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.runningSpeed),
            HKQuantityType(.activeEnergyBurned)
        ]

        try await store.requestAuthorization(toShare: [workout, routeType], read: read)
        try Task.checkCancellation()
        guard store.authorizationStatus(for: workout) == .sharingAuthorized else {
            throw Failure.denied
        }

        // Request outdoor location authorization before countdown, independent of
        // workoutRoute sharing status, so permission UI does not appear mid-run
        // and HKLiveWorkoutDataSource receives outdoor GPS on iPhone.
        try await requestLocationAuthorizationIfNeeded()
    }

    func prepare() throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw Failure.unavailable }
        guard store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized else {
            throw Failure.denied
        }
        guard !stopping else { throw Failure.active }
        if prepared, let existing = session, builder != nil,
           existing.state != .ended, existing.state != .stopped {
            return
        }
        if prepared {
            builder?.discardWorkout()
            cleanUp()
        }
        guard session == nil else { throw Failure.active }

        let (live, data) = try makeSessionAndBuilder()
        session = live
        builder = data
        prepared = true
        live.delegate = self
        data.delegate = self
        live.prepare()
    }

    func start(
        id: UUID,
        onSample: @escaping @MainActor (WorkoutSample) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw Failure.unavailable }
        if store.authorizationStatus(for: HKObjectType.workoutType()) != .sharingAuthorized {
            try await authorize()
        }
        try Task.checkCancellation()
        guard !stopping else { throw Failure.active }

        let live: HKWorkoutSession
        let data: HKLiveWorkoutBuilder

        if prepared, let existingSession = session, let existingBuilder = builder {
            if existingSession.state == .ended || existingSession.state == .stopped {
                existingBuilder.discardWorkout()
                cleanUp()
                (live, data) = try makeSessionAndBuilder()
                session = live
                builder = data
                live.delegate = self
                data.delegate = self
            } else {
                live = existingSession
                data = existingBuilder
                prepared = false
            }
        } else {
            guard session == nil else { throw Failure.active }
            (live, data) = try makeSessionAndBuilder()
            session = live
            builder = data
            live.delegate = self
            data.delegate = self
        }

        samples = onSample
        report = onError
        distance = WorkoutDistance()
        hkDistanceReceived = false
        lastGPSLocation = nil
        lastPulseDate = nil
        lastSpeedDate = nil
        paused = false
        desiredPaused = false
        setAwaitingTargetState(nil)
        finishInvoked = false
        hasReportedTermination = false
        route = nil
        routeWrite = nil
        routeFailed = false

        do {
            let start = Date()
            live.startActivity(with: start)
            try await data.beginCollection(at: start)
            try Task.checkCancellation()
            guard self.session === live, !stopping else { throw CancellationError() }
            try await data.addMetadata([
                HKMetadataKeySyncIdentifier: "IntervalRun-" + id.uuidString,
                HKMetadataKeySyncVersion: 1
            ])
            try Task.checkCancellation()
            guard self.session === live, !stopping else { throw CancellationError() }
            if !paused {
                collectingSince = start
                configureLocationIfNeeded()
            }
        } catch {
            if self.session === live {
                if !stopping {
                    data.discardWorkout()
                    cleanUp()
                }
            } else {
                live.delegate = nil
                data.delegate = nil
                data.discardWorkout()
                if live.state != .ended {
                    live.end()
                }
            }
            throw error
        }
    }

    func pause() {
        guard !paused, !stopping else { return }
        paused = true
        desiredPaused = true
        collectingSince = nil
        lastGPSLocation = nil
        updateLocation()
        if let session, session.state == .running {
            setAwaitingTargetState(.paused)
            session.pause()
        } else if activeAwaitingTargetState() == .running {
            setAwaitingTargetState(.paused)
        }
    }

    func resume() {
        guard paused, !stopping, let session,
              session.state != .ended, session.state != .stopped else { return }
        paused = false
        desiredPaused = false
        collectingSince = Date()
        lastGPSLocation = nil
        if session.state == .paused {
            setAwaitingTargetState(.running)
            session.resume()
        } else if activeAwaitingTargetState() == .paused {
            setAwaitingTargetState(.running)
        }
        configureLocationIfNeeded()
    }

    func finish() async throws {
        guard !stopping, let session, let builder else { return }
        stopping = true
        var invokedFinishWorkout = false
        defer { cleanUp() }

        location.stopUpdatingLocation()
        let end = max(Date(), builder.startDate ?? .distantPast)

        do {
            if session.state != .stopped && session.state != .ended {
                session.stopActivity(with: end)
                await waitForSessionStop(session)
            }
            guard session.state == .stopped || session.state == .ended else {
                throw Failure.interrupted
            }

            // Flush all queued route inserts before ending collection so
            // finishWorkout() commits the attached route series atomically.
            await routeWrite?.value
            try await builder.endCollection(at: end)

            // A locked device can acknowledge the save without returning a
            // readable workout. Never retry or discard once finishWorkout() is invoked.
            invokedFinishWorkout = true
            finishInvoked = true
            _ = try await builder.finishWorkout()

            if routeFailed {
                report?("Your workout was saved, but the route could not be saved.")
            }
        } catch {
            if !invokedFinishWorkout {
                builder.discardWorkout()
            }
            throw error
        }
    }

    func discard() {
        guard !stopping, !finishInvoked else { return }
        stopping = true
        defer { cleanUp() }
        location.stopUpdatingLocation()
        builder?.discardWorkout()
    }

    // MARK: - Private helpers

    private func makeSessionAndBuilder() throws -> (HKWorkoutSession, HKLiveWorkoutBuilder) {
        let config = HKWorkoutConfiguration()
        config.activityType = .running
        config.locationType = .outdoor
        let live = try HKWorkoutSession(healthStore: store, configuration: config)
        let data = live.associatedWorkoutBuilder()
        data.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
        return (live, data)
    }

    private var canRecordRoute: Bool {
        store.authorizationStatus(for: HKSeriesType.workoutRoute()) == .sharingAuthorized
    }

    private var needsLocationUpdates: Bool {
        guard session != nil, !prepared, !paused, !stopping, collectingSince != nil else { return false }
        let wantsRoute = canRecordRoute && !routeFailed
        #if os(iOS)
        return wantsRoute || !hkDistanceReceived
        #else
        return wantsRoute
        #endif
    }

    private func requestLocationAuthorizationIfNeeded() async throws {
        guard location.authorizationStatus == .notDetermined else { return }
        try Task.checkCancellation()

        location.delegate = self

        let timeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                return
            }
            self?.resumeLocationAuthContinuation()
        }
        defer { timeoutTask.cancel() }

        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || self.location.authorizationStatus != .notDetermined {
                    continuation.resume()
                    return
                }
                self.resumeLocationAuthContinuation()
                self.locationAuthContinuation = continuation
                self.location.requestWhenInUseAuthorization()
                if self.location.authorizationStatus != .notDetermined {
                    self.resumeLocationAuthContinuation()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumeLocationAuthContinuation()
            }
        }

        try Task.checkCancellation()
    }

    private func resumeLocationAuthContinuation() {
        let continuation = locationAuthContinuation
        locationAuthContinuation = nil
        continuation?.resume()
    }

    private func activeAwaitingTargetState() -> HKWorkoutSessionState? {
        guard let target = awaitingTargetState else { return nil }
        if let deadline = awaitingTargetDeadline, ContinuousClock.now > deadline {
            awaitingTargetState = nil
            awaitingTargetDeadline = nil
            return nil
        }
        return target
    }

    private func setAwaitingTargetState(_ state: HKWorkoutSessionState?) {
        awaitingTargetState = state
        awaitingTargetDeadline = state == nil ? nil : ContinuousClock.now.advanced(by: .seconds(2))
    }

    private func configureLocationIfNeeded() {
        guard needsLocationUpdates else {
            updateLocation()
            return
        }
        location.delegate = self
        location.activityType = .fitness
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.distanceFilter = 5
        #if os(iOS)
        location.allowsBackgroundLocationUpdates = true
        location.pausesLocationUpdatesAutomatically = false
        #endif
        updateLocation()
    }

    private func updateLocation() {
        guard needsLocationUpdates else {
            location.stopUpdatingLocation()
            #if os(iOS)
            location.allowsBackgroundLocationUpdates = false
            #endif
            return
        }
        switch location.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            #if os(iOS)
            location.allowsBackgroundLocationUpdates = true
            #endif
            location.startUpdatingLocation()
        default:
            location.stopUpdatingLocation()
            #if os(iOS)
            location.allowsBackgroundLocationUpdates = false
            #endif
        }
    }

    private func waitForSessionStop(_ session: HKWorkoutSession) async {
        guard session.state != .stopped && session.state != .ended else { return }
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.resumeStopContinuation()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if session.state == .stopped || session.state == .ended {
                continuation.resume()
                return
            }
            self.stopContinuation = continuation
        }
        timeoutTask.cancel()
    }

    private func resumeStopContinuation() {
        let continuation = stopContinuation
        stopContinuation = nil
        continuation?.resume()
    }

    private func handleUnexpectedTermination(_ message: String) {
        guard !hasReportedTermination else { return }
        hasReportedTermination = true
        let terminate = onTerminated
        if !finishInvoked {
            builder?.discardWorkout()
        }
        cleanUp(keepPaused: true)
        terminate?(message)
    }

    private func cleanUp(keepPaused: Bool = false) {
        location.stopUpdatingLocation()
        #if os(iOS)
        location.allowsBackgroundLocationUpdates = false
        #endif
        location.delegate = nil
        session?.delegate = nil
        builder?.delegate = nil
        if let session, session.state != .ended {
            session.end()
        }
        session = nil
        builder = nil
        route = nil
        routeWrite = nil
        collectingSince = nil
        lastGPSLocation = nil
        lastPulseDate = nil
        lastSpeedDate = nil
        samples = nil
        report = nil
        prepared = false
        paused = keepPaused
        desiredPaused = keepPaused
        setAwaitingTargetState(nil)
        hkDistanceReceived = false
        routeFailed = false
        finishInvoked = false
        stopping = false
        resumeStopContinuation()
        resumeLocationAuthContinuation()
    }

    private func emit(_ live: HKLiveWorkoutBuilder) {
        guard live === builder, !prepared, !paused, !stopping else { return }

        func total(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double? {
            live.statistics(for: HKQuantityType(id))?.sumQuantity()?.doubleValue(for: unit)
        }

        if let stats = live.statistics(for: HKQuantityType(.distanceWalkingRunning)),
           let total = stats.sumQuantity()?.doubleValue(for: .meter()), total.isFinite, total > 0 {
            if !hkDistanceReceived {
                hkDistanceReceived = true
                updateLocation()
            }
            distance.observe(total, at: stats.mostRecentQuantityDateInterval()?.end ?? stats.endDate)
        }

        // Heart and energy callbacks also expose the last speed. Deliver it once.
        let speed: Double? = {
            guard let stats = live.statistics(for: HKQuantityType(.runningSpeed)),
                  let date = stats.mostRecentQuantityDateInterval()?.end,
                  date >= (collectingSince ?? .distantPast),
                  date > (lastSpeedDate ?? .distantPast),
                  Date().timeIntervalSince(date) < 15 else { return nil }
            lastSpeedDate = date
            return stats.mostRecentQuantity()?.doubleValue(for: HKUnit.meter().unitDivided(by: .second()))
        }()

        let pace = speed.flatMap { $0 > 0 && $0.isFinite ? 1000.0 / $0 : nil }

        // Emit every newly recorded HR sample without a 15s cutoff so dimmed/locked
        // HealthKit batches are preserved for split averages and charts.
        let heartRate: Double? = {
            guard let stats = live.statistics(for: HKQuantityType(.heartRate)),
                  let date = stats.mostRecentQuantityDateInterval()?.end,
                  date >= (collectingSince ?? .distantPast),
                  date > (lastPulseDate ?? .distantPast),
                  let value = stats.mostRecentQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())),
                  value.isFinite, value > 0 else { return nil }
            lastPulseDate = date
            return value
        }()

        samples?(WorkoutSample(
            meters: distance.meters,
            heartRate: heartRate,
            paceSecondsPerKm: pace,
            activeEnergyKcal: total(.activeEnergyBurned, .kilocalorie()),
            heartRateAge: lastPulseDate.map { max(0, -$0.timeIntervalSinceNow) } ?? 0,
            speedAge: lastSpeedDate.map { max(0, -$0.timeIntervalSinceNow) } ?? 0,
            distanceAge: distance.age()
        ))
    }

    private func append(_ locations: [CLLocation]) {
        guard let collectingSince, !prepared, !paused, !stopping, session != nil else { return }

        #if os(iOS)
        if !hkDistanceReceived {
            let status = location.authorizationStatus
            if status == .authorizedAlways || status == .authorizedWhenInUse {
                let ordered = locations
                    .filter { $0.timestamp >= collectingSince && $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 25 }
                    .sorted { $0.timestamp < $1.timestamp }

                var movement: CLLocation?
                for fix in ordered {
                    if let previous = lastGPSLocation {
                        let dt = fix.timestamp.timeIntervalSince(previous.timestamp)
                        guard dt > 0 else { continue }
                        let delta = fix.distance(from: previous)
                        if delta >= 1 && delta <= 150 && (delta / dt) <= 12.0 {
                            distance.observe(distance.meters + delta, at: fix.timestamp)
                            lastGPSLocation = fix
                            movement = fix
                        } else if delta > 150 && dt > 15 {
                            // Re-anchor after a long GPS gap (e.g. tunnel) without inflating distance.
                            lastGPSLocation = fix
                        }
                    } else {
                        lastGPSLocation = fix
                    }
                }

                if let fix = movement {
                    let age = distance.age()
                    let reliable = fix.speed > 0 && fix.speedAccuracy >= 0 && fix.speedAccuracy <= 0.5
                    samples?(WorkoutSample(
                        meters: distance.meters,
                        heartRate: nil,
                        paceSecondsPerKm: reliable ? 1000 / fix.speed : nil,
                        activeEnergyKcal: nil,
                        speedAge: age, distanceAge: age
                    ))
                }
            }
        }
        #endif

        guard canRecordRoute, !routeFailed, let builder else { return }
        let points = locations.filter {
            $0.timestamp >= collectingSince && $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 30
        }
        guard !points.isEmpty else { return }

        if route == nil {
            route = builder.seriesBuilder(for: HKSeriesType.workoutRoute()) as? HKWorkoutRouteBuilder
        }
        guard let activeRoute = route else { return }

        let previous = routeWrite
        routeWrite = Task { [weak self] in
            await previous?.value
            guard let self, self.route === activeRoute, !self.routeFailed else { return }
            do {
                try await activeRoute.insertRouteData(points)
            } catch {
                if self.route === activeRoute {
                    self.routeFailed = true
                    self.updateLocation()
                }
            }
        }
    }
}

extension Tracker: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(
        _ workoutBuilder: HKLiveWorkoutBuilder,
        didCollectDataOf collectedTypes: Set<HKSampleType>
    ) {
        Task { @MainActor [weak self] in
            self?.emit(workoutBuilder)
        }
    }
}

extension Tracker: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        Task { @MainActor [weak self] in
            guard let self, workoutSession === self.session else { return }
            if toState == .stopped || toState == .ended {
                self.resumeStopContinuation()
            }
            guard !self.stopping, workoutSession.state == toState else { return }

            let awaiting = self.activeAwaitingTargetState()

            switch toState {
            case .paused:
                if self.desiredPaused {
                    self.setAwaitingTargetState(nil)
                    self.paused = true
                    self.collectingSince = nil
                    self.lastGPSLocation = nil
                    self.updateLocation()
                } else if awaiting == .running {
                    // Local Resume was requested while HealthKit was still pausing.
                    self.setAwaitingTargetState(.running)
                    workoutSession.resume()
                } else {
                    self.setAwaitingTargetState(nil)
                    self.desiredPaused = true
                    self.paused = true
                    self.collectingSince = nil
                    self.lastGPSLocation = nil
                    self.updateLocation()
                    self.onInterrupted?()
                }

            case .running:
                if awaiting == .paused || (self.desiredPaused && fromState != .paused) {
                    // Local Pause was requested while a resume or initial start was still transitioning.
                    self.setAwaitingTargetState(.paused)
                    workoutSession.pause()
                } else if !self.desiredPaused {
                    self.setAwaitingTargetState(nil)
                    self.paused = false
                    if self.collectingSince != nil {
                        self.updateLocation()
                    }
                } else {
                    self.setAwaitingTargetState(nil)
                    self.desiredPaused = false
                    self.paused = false
                    self.collectingSince = date
                    self.lastGPSLocation = nil
                    self.configureLocationIfNeeded()
                    self.onResumed?()
                }

            case .stopped, .ended:
                if self.prepared {
                    self.builder?.discardWorkout()
                    self.cleanUp()
                    return
                }
                self.handleUnexpectedTermination(Failure.interrupted.localizedDescription)

            default:
                break
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        let description = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self, workoutSession === self.session else { return }
            if self.stopping {
                self.resumeStopContinuation()
                return
            }
            if self.prepared {
                self.builder?.discardWorkout()
                self.cleanUp()
                return
            }
            self.handleUnexpectedTermination(description)
        }
    }
}

extension Tracker: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.location.authorizationStatus != .notDetermined {
                self.resumeLocationAuthContinuation()
            }
            self.updateLocation()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor [weak self] in
            self?.append(locations)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard (error as? CLError)?.code == .denied else { return }
        Task { @MainActor [weak self] in
            self?.location.stopUpdatingLocation()
        }
    }
}
