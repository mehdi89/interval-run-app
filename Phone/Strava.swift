import AuthenticationServices
import Security
import SwiftUI

// Only Strava may receive credentials or workout files, even on a redirect.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct StravaAPI: Sendable {
    enum Failure: Error { case authorization, response, storage }

    struct Tokens: Codable {
        let access_token: String
        let refresh_token: String
        let expires_at: TimeInterval
        let scope: String?
    }

    enum Status: Codable, Equatable {
        case queued, uncertain, processing(Int64), uploaded, rejected, removed
    }

    static let scheme = "org.example.intervalrun"
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    var send: @Sendable (URLRequest) async throws -> (Data, Int) = { request in
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func authorizationURL(client: String, state: String) -> URL {
        URL(string: "https://www.strava.com/oauth/mobile/authorize")!.appending(queryItems: [
            .init(name: "client_id", value: client),
            .init(name: "redirect_uri", value: "\(scheme)://localhost/strava"),
            .init(name: "response_type", value: "code"),
            .init(name: "approval_prompt", value: "force"),
            .init(name: "scope", value: "activity:write"),
            .init(name: "state", value: state)
        ])
    }

    private static func canWrite(_ scope: String) -> Bool {
        scope.split { ", +".contains($0) }.contains("activity:write")
    }

    static func code(_ url: URL, state: String) throws -> String {
        let callback = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = callback?.queryItems ?? []
        func unique(_ name: String) -> String? {
            let values = items.filter { $0.name == name }
            return values.count == 1 ? values.first?.value : nil
        }
        guard callback?.scheme == scheme, callback?.host == "localhost", callback?.path == "/strava",
              callback?.user == nil, callback?.port == nil, callback?.fragment == nil,
              !items.contains(where: { $0.name == "error" }), unique("state") == state,
              canWrite(unique("scope") ?? ""), let code = unique("code"), !code.isEmpty
        else { throw Failure.authorization }
        return code
    }

    private func form(_ path: String, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://www.strava.com/oauth/")!.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var encoded = URLComponents()
        encoded.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = encoded.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        return request
    }

    func tokens(client: String, secret: String, grant: String, refresh: Bool) async throws -> Tokens {
        let request = form("token", [
            "client_id": client, "client_secret": secret,
            "grant_type": refresh ? "refresh_token" : "authorization_code",
            (refresh ? "refresh_token" : "code"): grant
        ])
        let (data, status) = try await send(request)
        guard status == 200 else { throw Failure.authorization }
        let result = try JSONDecoder().decode(Tokens.self, from: data)
        guard !result.access_token.isEmpty, !result.refresh_token.isEmpty,
              result.expires_at > Date.now.timeIntervalSince1970,
              result.scope.map(Self.canWrite) ?? true else { throw Failure.authorization }
        return result
    }

    func revoke(client: String, secret: String, token: String) async throws {
        var request = form("revoke", ["token": token, "token_type_hint": "refresh_token"])
        let basic = Data("\(client):\(secret)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        guard try await send(request).1 == 200 else { throw Failure.response }
    }

    func upload(id: UUID, tcx: Data, token: String) async throws -> Status {
        var request = URLRequest(url: URL(string: "https://www.strava.com/api/v3/uploads")!)
        request.httpMethod = "POST"
        let boundary = UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        for (field, value) in ["data_type": "tcx", "external_id": id.uuidString,
                               "sport_type": "Run", "visibility": "only_me"] {
            body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"\r\n\r\n\(value)\r\n".utf8)
        }
        body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(id).tcx\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body.append(tcx)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        request.httpBody = body
        return try await result(request, token: token)
    }

    func poll(id: Int64, token: String) async throws -> Status {
        let url = URL(string: "https://www.strava.com/api/v3/uploads/\(id)")!
        return try await result(URLRequest(url: url), token: token)
    }

    private func result(_ request: URLRequest, token: String) async throws -> Status {
        struct Receipt: Decodable {
            let id: Int64
            let activity_id: Int64?
            let error: String?
        }
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, status) = try await send(request)
        if status == 401 || status == 403 { throw Failure.authorization }
        if status == 400 { return .rejected }
        guard (200...299).contains(status) else { throw Failure.response }
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.id > 0 else { throw Failure.response }
        if receipt.error != nil { return .rejected }
        return (receipt.activity_id ?? 0) > 0 ? .uploaded : .processing(receipt.id)
    }
}

private struct StravaAccount: Codable {
    let client: String
    let secret: String
    var tokens: StravaAPI.Tokens

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "org.example.intervalrun.strava",
         kSecAttrAccount as String: "personal"]
    }

    static func load() throws -> Self {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { throw StravaAPI.Failure.storage }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func save() throws {
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(self),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var result = SecItemUpdate(Self.query as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(Self.query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw StravaAPI.Failure.storage }
    }

    static func clear() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw StravaAPI.Failure.storage }
    }
}

@MainActor
final class StravaSync: ObservableObject {
    static let shared = StravaSync()
    private let api = StravaAPI()
    private let file = URL.applicationSupportDirectory.appending(path: "IntervalRunStore/strava.json")
    private var pending: [UUID: Record] = [:]
    private var worker: Task<Void, Never>?
    @Published private(set) var active: UUID?
    @Published private(set) var linking = false
    @Published private(set) var message: String?

    struct Ledger: Codable {
        var linked = false
        var automaticSince: Date?
        var statuses: [UUID: StravaAPI.Status] = [:]

        func shouldSend(_ record: Record) -> Bool {
            guard linked, !record.imported, let automaticSince, record.date >= automaticSince, record.canExport else { return false }
            return statuses[record.id] == nil
        }

        mutating func disconnect() {
            linked = false
            automaticSince = nil
            statuses = statuses.compactMapValues { status in
                switch status {
                case .queued: nil
                case .processing: .uncertain
                default: status
                }
            }
        }

        mutating func remove(id: UUID) {
            // Keep only a tombstone so a delayed Watch transfer cannot resubmit a deleted run.
            if statuses[id] != nil { statuses[id] = .removed }
        }
    }

    @Published private(set) var ledger = Ledger()

    private init() {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            ledger = try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: file))
            if UserDefaults.standard.bool(forKey: "stravaSharingBlocked") {
                ledger.disconnect()
                message = "Sharing stopped after a storage error. Reconnect to share runs."
            }
        } catch {
            message = "Couldn’t read Strava upload history. Automatic sharing is off."
        }
    }

    private func update(_ edit: (inout Ledger) -> Void) throws {
        var next = ledger
        edit(&next)
        try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        ledger = next
    }

    func connect(client: String, secret: String, session: WebAuthenticationSession) async {
        guard !ledger.linked, !linking else { return }
        linking = true
        defer { linking = false }
        message = nil
        let state = UUID().uuidString
        do {
            let callback = try await session.authenticate(
                using: StravaAPI.authorizationURL(client: client, state: state),
                callback: .customScheme(StravaAPI.scheme), preferredBrowserSession: .ephemeral,
                additionalHeaderFields: [:]
            )
            let code = try StravaAPI.code(callback, state: state)
            let tokens = try await api.tokens(client: client, secret: secret, grant: code, refresh: false)
            try StravaAccount(client: client, secret: secret, tokens: tokens).save()
            do {
                try update { $0.linked = true }
                UserDefaults.standard.removeObject(forKey: "stravaSharingBlocked")
            } catch {
                try StravaAccount.clear()
                throw error
            }
        } catch {
            message = "Strava wasn’t connected. Check your app details and allow activity uploads."
        }
    }

    func disconnect() async {
        guard ledger.linked, !linking else { return }
        linking = true
        defer { linking = false }
        cancelPending()
        let account = try? StravaAccount.load()
        do {
            try StravaAccount.clear()
            try update { $0.disconnect() }
        } catch {
            stopAfterStorageError()
            return
        }
        do {
            guard let account else { throw StravaAPI.Failure.storage }
            try await api.revoke(client: account.client, secret: account.secret, token: account.tokens.refresh_token)
            message = nil
        } catch {
            message = "Disconnected on iPhone. Revoke access in Strava’s app settings."
        }
    }

    func setAutomatic(_ enabled: Bool) {
        if !enabled { cancelPending() }
        do {
            try update {
                $0.automaticSince = enabled ? Date() : nil
                if !enabled { $0.statuses = $0.statuses.filter { $0.value != .queued } }
            }
        } catch {
            if enabled { message = "Couldn’t save your sharing preference." }
            else { stopAfterStorageError() }
        }
    }

    private func stopAfterStorageError() {
        // An old consent record on disk must never re-enable a failed opt-out.
        ledger.disconnect()
        UserDefaults.standard.set(true, forKey: "stravaSharingBlocked")
        try? StravaAccount.clear()
        message = "Sharing stopped after a storage error. Revoke access in Strava’s app settings."
    }

    func enqueue(_ record: Record) {
        guard ledger.shouldSend(record) else { return }
        submit(record)
    }

    func resume(_ history: [Record]) {
        guard ledger.linked else { return }
        for record in history where !record.imported {
            switch ledger.statuses[record.id] {
            case .processing, .queued: submit(record)
            default: break
            }
        }
    }

    func remove(id: UUID) {
        pending[id] = nil
        guard ledger.statuses[id] != nil else { return }
        do {
            try update { $0.remove(id: id) }
        } catch {
            message = "Couldn’t remove the Strava receipt."
        }
    }

    private func cancelPending() {
        worker?.cancel()
        worker = nil
        active = nil
        pending.removeAll()
    }

    func submit(_ record: Record) {
        guard ledger.linked, !linking, active != record.id, record.canExport else { return }
        switch ledger.statuses[record.id] {
        case nil:
            // Persist even when another run is still polling or iOS suspends immediately.
            do { try update { $0.statuses[record.id] = .queued } }
            catch {
                message = "Couldn’t queue this run. It wasn’t sent."
                return
            }
        case .queued, .processing: break
        default: return
        }
        pending[record.id] = record
        guard worker == nil else { return }
        // Serialize refreshes because each refresh can invalidate the previous token.
        worker = Task {
            while let (id, run) = pending.first {
                pending[id] = nil
                active = id
                await process(run)
                guard !Task.isCancelled else { return }
                active = nil
            }
            worker = nil
        }
    }

    private func process(_ record: Record) async {
        let id = record.id
        do {
            guard let data = record.stravaTCX else {
                try update { $0.statuses[id] = .rejected }
                return
            }
            var account = try StravaAccount.load()
            if account.tokens.expires_at <= Date().timeIntervalSince1970 + 90 {
                account.tokens = try await api.tokens(client: account.client, secret: account.secret,
                                                      grant: account.tokens.refresh_token, refresh: true)
                try Task.checkCancellation()
                try account.save()
            }
            let token = account.tokens.access_token
            if ledger.statuses[id] == .queued {
                // Commit before sending. A lost response must never trigger a second POST.
                try update { $0.statuses[id] = .uncertain }
                let status = try await api.upload(id: id, tcx: data, token: token)
                guard !Task.isCancelled, ledger.statuses[id] == .uncertain else { return }
                try update { $0.statuses[id] = status }
            }
            for _ in 0..<5 {
                guard case .processing(let upload) = ledger.statuses[id] else { return }
                try await Task.sleep(for: .seconds(2))
                guard ledger.statuses[id] == .processing(upload) else { return }
                let status = try await api.poll(id: upload, token: token)
                guard !Task.isCancelled, ledger.statuses[id] == .processing(upload) else { return }
                try update { $0.statuses[id] = status }
            }
        } catch {
            guard !Task.isCancelled, ledger.statuses[id] != .removed else { return }
            let auth = (error as? StravaAPI.Failure) == .authorization
            if ledger.statuses[id] == .uncertain && (auth || (error as? URLError)?.code == .notConnectedToInternet) {
                do { try update { $0.statuses[id] = .queued } }
                catch { message = "Check Strava before sharing again." }
            }
            if auth { message = "Strava authorization expired. Disconnect and reconnect to resume uploads." }
        }
    }
}

struct StravaSettingsSection: View {
    @Environment(\.webAuthenticationSession) private var session
    @ObservedObject private var sync = StravaSync.shared
    @State private var client = ""
    @State private var secret = ""

    var body: some View {
        Section("Strava") {
            if sync.ledger.linked {
                Toggle("Upload new runs automatically", isOn: Binding(
                    get: { sync.ledger.automaticSince != nil }, set: { sync.setAutomatic($0) }
                ))
                Button("Disconnect Strava", role: .destructive) { Task { await sync.disconnect() } }
                Text("Uploads request Strava’s Only You visibility. Files include start time, pauses, interval times, distances and recorded calories. Route and heart rate stay private.").font(.footnote)
            } else {
                DisclosureGroup("Connect to Strava") {
                    Link("Personal Strava API settings", destination: URL(string: "https://www.strava.com/settings/api")!)
                    Text("Use your own API app. Set its authorization callback domain to localhost. Credentials stay in this iPhone’s Keychain.").font(.footnote)
                    SecureField("Client ID", text: $client).keyboardType(.numberPad)
                    SecureField("Client secret", text: $secret)
                    Button("Authorize Strava") {
                        Task {
                            await sync.connect(client: client, secret: secret, session: session)
                            client = ""
                            secret = ""
                        }
                    }
                    .disabled(Int(client).map { $0 > 0 } != true || secret.isEmpty)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            if sync.linking { ProgressView() }
            if let message = sync.message { Text(message).font(.footnote) }
        }
        .disabled(sync.linking)
    }
}

struct StravaRunView: View {
    let record: Record
    @ObservedObject private var sync = StravaSync.shared

    var body: some View {
        if sync.ledger.linked && record.canExport {
            Group {
                if sync.active == record.id {
                    Label("Syncing with Strava…", systemImage: "arrow.triangle.2.circlepath")
                } else {
                    switch sync.ledger.statuses[record.id] {
                    case .uploaded:
                        Label("Uploaded to Strava", systemImage: "checkmark.circle")
                    case .uncertain:
                        Text("Upload unconfirmed. Check Strava before sharing again.")
                    case .rejected:
                        Text("Couldn’t upload to Strava. Check for an existing run.")
                    case .removed:
                        Text("Previously removed. Strava upload skipped.")
                    case .processing:
                        Button("Check Strava processing") { sync.submit(record) }
                    case .queued:
                        Button("Retry queued Strava upload") { sync.submit(record) }
                    case nil:
                        Button("Upload privately to Strava") { sync.submit(record) }
                    }
                }
            }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 44)
            .disabled(sync.linking)
        }
    }
}
