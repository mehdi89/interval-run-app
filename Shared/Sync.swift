import Foundation
import os
import RunCore
import WatchConnectivity

/// The phone owns the plan library. Only the recording Watch exports a finished
/// record to its phone. Receiving a file must never create a new Health workout.
@MainActor
final class DeviceSync: NSObject, WCSessionDelegate, DeviceSyncing {
    private static let maxContextBytes = 60_000
    private static let plansRevisionKey = "DeviceSync.plansRevision"
    private static let lastAppliedPlansRevKey = "DeviceSync.lastAppliedPlansRev"

    var onError: ((String) -> Void)?
    var isStored: ((UUID) -> Bool)?
    private var plansReceived: (([Plan]) -> Bool)?
    private var recordReceived: ((Record) -> Void)?
    private var plansData: Data?
    private var retryTask: Task<Void, Never>?
    private var retryDelay: UInt64 = 10

    #if os(iOS)
    private var plansRevision: Int64 = 0
    private var lastDeliveredPlansRevision: Int64 = -1
    private var plansPendingSync = false
    #else
    private nonisolated static let pendingDeliveriesLock = OSAllocatedUnfairLock(initialState: 0)

    private nonisolated static var pendingDeliveries: Int {
        pendingDeliveriesLock.withLock { $0 }
    }

    private nonisolated static func beginDelivery() {
        pendingDeliveriesLock.withLock { $0 += 1 }
    }

    private nonisolated static func endDelivery() {
        pendingDeliveriesLock.withLock { $0 = max(0, $0 - 1) }
    }

    private var lastAppliedPlansRev: Int64 {
        get { (UserDefaults.standard.object(forKey: Self.lastAppliedPlansRevKey) as? NSNumber)?.int64Value ?? 0 }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastAppliedPlansRevKey) }
    }
    #endif

    override init() {
        super.init()
        #if os(iOS)
        plansRevision = (UserDefaults.standard.object(forKey: Self.plansRevisionKey) as? NSNumber)?.int64Value ?? 0
        #endif
    }

    func connect(onPlans: @escaping ([Plan]) -> Bool, onRecord: @escaping (Record) -> Void) {
        plansReceived = onPlans
        recordReceived = onRecord
        #if os(iOS)
        readInbox()
        #else
        readPlansInbox()
        #endif
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState == .activated {
            activated()
        } else {
            session.activate()
        }
    }

    func sendPlans(_ plans: [Plan]) {
        #if os(iOS)
        do {
            plansData = try encodeBinary(plans)
            let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
            plansRevision = max(plansRevision + 1, nowMillis)
            UserDefaults.standard.set(plansRevision, forKey: Self.plansRevisionKey)
            plansPendingSync = true
            flush()
        } catch {
            onError?("Could not prepare workouts for Apple Watch.")
        }
        #endif
    }

    func sendRecord(_ record: Record) {
        #if os(watchOS)
        do {
            let url = try Self.queue().appendingPathComponent(record.id.uuidString + ".run")
            try encodeBinary(record).write(to: url, options: .atomic)
            flush()
        } catch {
            onError?("Could not queue this run for iPhone sync. Check free space.")
        }
        #endif
    }

    private func encodeBinary<T: Encodable>(_ value: T) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(value)
    }

    /// Application Support persists across restarts. Never back up extra copies
    /// of private workout data, or expose metrics in transfer metadata.
    private nonisolated static func queue() throws -> URL {
        let manager = FileManager.default
        var folder = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: true)
            .appendingPathComponent("RunTransfers", isDirectory: true)
        try manager.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        return folder
    }

    private func queuedFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: Self.queue(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "run" }
    }

    private func quarantine(_ url: URL) {
        let target = url.deletingPathExtension().appendingPathExtension("corrupt")
        try? FileManager.default.removeItem(at: target)
        do {
            try FileManager.default.moveItem(at: url, to: target)
        } catch {
            let fallback = url.appendingPathExtension("corrupt")
            try? FileManager.default.moveItem(at: url, to: fallback)
        }
    }

    private func activated() {
        #if os(iOS)
        readInbox()
        #else
        readPlansInbox()
        receiveLatestPlans()
        #endif
        flush()
    }

    private func resetRetry() {
        retryTask?.cancel()
        retryTask = nil
        retryDelay = 10
    }

    private func flush() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        do {
            #if os(iOS)
            readInbox()
            guard session.isPaired, session.isWatchAppInstalled, let plansData else { return }
            if plansData.count <= Self.maxContextBytes {
                guard plansPendingSync || lastDeliveredPlansRevision != plansRevision else { return }
                for transfer in session.outstandingFileTransfers
                where transfer.file.metadata?["plans-file-v1"] != nil {
                    transfer.cancel()
                }
                // Context coalesces edits and deletions even when the Watch is offline.
                try session.updateApplicationContext([
                    "plans-v1": plansData,
                    "plans-rev": plansRevision
                ])
                lastDeliveredPlansRevision = plansRevision
                plansPendingSync = false
                resetRetry()
            } else {
                let alreadyInFlight = session.outstandingFileTransfers.contains {
                    ($0.file.metadata?["plans-file-v1"] as? NSNumber)?.int64Value == plansRevision
                }
                guard !alreadyInFlight, plansPendingSync || lastDeliveredPlansRevision != plansRevision else { return }
                let filename = "plans-\(plansRevision).bin"
                let url = try Self.queue().appendingPathComponent(filename)
                try plansData.write(to: url, options: .atomic)
                for transfer in session.outstandingFileTransfers
                where transfer.file.metadata?["plans-file-v1"] != nil {
                    transfer.cancel()
                }
                session.transferFile(url, metadata: [
                    "plans-file-v1": plansRevision,
                    "plans-file-name": filename
                ])
                plansPendingSync = false
            }
            #else
            // Reachability is NOT required for queued background transfers.
            let pending = Set(session.outstandingFileTransfers.compactMap {
                $0.file.metadata?["run-v1"] as? String
            })
            for file in try queuedFiles() where !pending.contains(file.lastPathComponent) {
                session.transferFile(file, metadata: ["run-v1": file.lastPathComponent])
            }
            #endif
        } catch {
            onError?("Workout sync is pending. The app will try again.")
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        let delay = retryDelay
        retryDelay = min(900, delay * 2)
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            guard WCSession.isSupported() else { return }
            if WCSession.default.activationState == .notActivated {
                WCSession.default.activate()
            } else {
                self.flush()
            }
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        let failed = error != nil
        #if os(watchOS)
        Self.beginDelivery()
        #endif
        Task { @MainActor [weak self] in
            #if os(watchOS)
            defer { Self.endDelivery() }
            #endif
            if state == .activated { self?.activated() }
            else if failed { self?.scheduleRetry() }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.flush() }
    }

    #if os(iOS)
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor [weak self] in
            if let self {
                self.lastDeliveredPlansRevision = -1
                if self.plansData != nil {
                    self.plansPendingSync = true
                }
            }
        }
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            guard let self, WCSession.isSupported() else { return }
            let active = WCSession.default
            if !active.isPaired || !active.isWatchAppInstalled {
                self.lastDeliveredPlansRevision = -1
                if self.plansData != nil {
                    self.plansPendingSync = true
                }
            } else if self.plansData != nil {
                self.flush()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard let rev = (fileTransfer.file.metadata?["plans-file-v1"] as? NSNumber)?.int64Value else { return }
        let fileName = fileTransfer.file.metadata?["plans-file-name"] as? String
        let success = error == nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let fileName,
               fileName.hasPrefix("plans-"),
               fileName.hasSuffix(".bin"),
               (success || rev < self.plansRevision),
               let url = try? Self.queue().appendingPathComponent(fileName) {
                try? FileManager.default.removeItem(at: url)
            }
            if success {
                if rev > self.lastDeliveredPlansRevision {
                    self.lastDeliveredPlansRevision = rev
                }
                self.resetRetry()
            } else if rev == self.plansRevision {
                self.plansPendingSync = true
                self.scheduleRetry()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard file.metadata?["run-v1"] is String else { return }
        do {
            // WCSession removes its temporary file as soon as this delegate returns.
            let url = try Self.queue().appendingPathComponent(UUID().uuidString + ".run")
            try FileManager.default.moveItem(at: file.fileURL, to: url)
            Task { @MainActor [weak self] in self?.readInbox() }
        } catch {
            Task { @MainActor [weak self] in self?.onError?("Could not store a run from Apple Watch.") }
        }
    }

    private func readInbox() {
        guard let recordReceived else { return }
        do {
            for url in try queuedFiles() {
                let data: Data
                do {
                    data = try Data(contentsOf: url)
                } catch {
                    onError?("A Watch run could not be read. The file was retained for retry.")
                    continue
                }
                let record: Record
                do {
                    record = try PropertyListDecoder().decode(Record.self, from: data)
                } catch {
                    quarantine(url)
                    onError?("A Watch run file was corrupted and could not be imported.")
                    continue
                }
                recordReceived(record) // Consumer upserts by UUID for restart-safe delivery.
                guard isStored?(record.id) != false else { continue }
                try? FileManager.default.removeItem(at: url)
            }
        } catch {
            onError?("Could not read the Watch workout inbox.")
        }
    }
    #else
    /// Keep the watchOS background task alive through activation and delivery,
    /// but don't wait for network reachability or consume the entire task budget.
    static func waitForDelivery() async {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.activationState == .notActivated {
            session.activate()
        }
        for _ in 0..<40 {
            if Task.isCancelled { return }
            if session.activationState == .activated && !session.hasContentPending && pendingDeliveries == 0 {
                await Task.yield()
                if !session.hasContentPending && pendingDeliveries == 0 {
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Self.beginDelivery()
        Task { @MainActor [weak self] in
            defer { Self.endDelivery() }
            self?.receiveLatestPlans()
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let rev = (file.metadata?["plans-file-v1"] as? NSNumber)?.int64Value else { return }
        Self.beginDelivery()
        do {
            // WCSession removes its temporary file as soon as this delegate returns.
            let url = try Self.queue().appendingPathComponent("plans-\(rev).bin")
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: file.fileURL, to: url)
            Task { @MainActor [weak self] in
                defer { Self.endDelivery() }
                self?.readPlansInbox()
            }
        } catch {
            Task { @MainActor [weak self] in
                defer { Self.endDelivery() }
                self?.onError?("Could not store workouts from iPhone.")
            }
        }
    }

    private func receiveLatestPlans() {
        guard let plansReceived else { return }
        let context = WCSession.default.receivedApplicationContext
        guard let data = context["plans-v1"] as? Data else { return }
        let rev = (context["plans-rev"] as? NSNumber)?.int64Value
        if let rev {
            guard rev > lastAppliedPlansRev else { return }
        } else if lastAppliedPlansRev > 0 {
            return
        }
        do {
            let plans = try PropertyListDecoder().decode([Plan].self, from: data)
            guard plansReceived(plans) else {
                scheduleRetry()
                return
            }
            if let rev {
                lastAppliedPlansRev = rev
            }
        } catch {
            onError?("Could not read workouts from iPhone. Check that both apps are updated.")
        }
    }

    private func readPlansInbox() {
        guard let plansReceived else { return }
        do {
            let files = try FileManager.default.contentsOfDirectory(
                at: Self.queue(),
                includingPropertiesForKeys: nil
            ).compactMap { url -> (Int64, URL)? in
                let name = url.lastPathComponent
                guard name.hasPrefix("plans-"), name.hasSuffix(".bin") else { return nil }
                let revString = String(name.dropFirst(6).dropLast(4))
                guard let rev = Int64(revString) else { return nil }
                return (rev, url)
            }.sorted { $0.0 < $1.0 }

            guard let latest = files.last else { return }
            for (_, staleURL) in files.dropLast() {
                try? FileManager.default.removeItem(at: staleURL)
            }

            let (rev, url) = latest
            guard rev > lastAppliedPlansRev else {
                try? FileManager.default.removeItem(at: url)
                return
            }

            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                onError?("Could not read workouts from iPhone. Will retry.")
                return
            }

            do {
                let plans = try PropertyListDecoder().decode([Plan].self, from: data)
                guard plansReceived(plans) else {
                    scheduleRetry()
                    return
                }
                lastAppliedPlansRev = rev
                try? FileManager.default.removeItem(at: url)
            } catch {
                quarantine(url)
                onError?("Could not read workouts from iPhone. Check that both apps are updated.")
            }
        } catch {
            onError?("Could not read the Watch plans inbox.")
        }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard let name = fileTransfer.file.metadata?["run-v1"] as? String,
              name.hasSuffix(".run"),
              UUID(uuidString: String(name.dropLast(4))) != nil else { return }
        let success = error == nil
        Self.beginDelivery()
        Task { @MainActor [weak self] in
            defer { Self.endDelivery() }
            guard let self else { return }
            if success {
                self.resetRetry()
                if let url = try? Self.queue().appendingPathComponent(name) {
                    try? FileManager.default.removeItem(at: url)
                }
            } else {
                self.scheduleRetry()
            }
        }
    }
    #endif
}
