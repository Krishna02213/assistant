import Combine
import Foundation

struct PreviewPersona: RawRepresentable, CaseIterable, Identifiable, Hashable {
    let rawValue: String
    private let accessToken: String
    private let project: String?
    static let alice = PreviewPersona(fixture: "alice")
    static let bob = PreviewPersona(fixture: "bob")
    static let disabled = PreviewPersona(fixture: "disabled")
    static let allCases: [PreviewPersona] = [.alice, .bob, .disabled]
    private init(fixture: String) { rawValue = fixture; accessToken = "local-" + fixture; project = nil }
    init?(rawValue: String) {
        guard let value = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = value
    }
    init(managedID: String, token: String, project: String) throws {
        guard UUID(uuidString: managedID) != nil, token.count <= 8192,
              token.range(of: #"^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
              !project.isEmpty else { throw ManagedAuthError.invalid }
        rawValue = managedID.lowercased(); accessToken = token; self.project = project
    }
    var id: String { rawValue }
    var token: String { accessToken }
    var isManaged: Bool { project != nil }
    var storageKey: String { project.map { $0 + "|" + rawValue } ?? rawValue }
    var title: String {
        if isManaged { return "Signed-in account" }
        return rawValue == "alice" ? "Alice · sample balance" : rawValue == "bob" ? "Bob · empty wallet" : "Disabled account · error check"
    }
}

struct PreviewAccount: Decodable, Equatable {
    let id: String
    let email: String
    let status: String
    let role: String
}

struct PreviewWallet: Decodable, Equatable {
    let available_seconds: Int
    let reserved_seconds: Int
    let simulated: Bool
    var formattedBalance: String { "\(available_seconds / 60)m \(available_seconds % 60)s" }
}

struct PreviewAccountSnapshot: Equatable {
    let account: PreviewAccount
    let wallet: PreviewWallet
    var meteringAvailable = false
    var managedAI = false
    var managedActions = false
    var subscriptionCheckout = false
}

enum PreviewAccountError: LocalizedError {
    case configuration, unavailable, rejected(Int), response
    var errorDescription: String? {
        switch self {
        case .configuration: return "The account preview requires a 127.0.0.1 backend URL."
        case .unavailable: return "Cannot reach the local backend. Start it using the preview setup instructions, then retry."
        case .rejected(let status) where status == 401: return "Sign-in was rejected. Sign in again."
        case .rejected(let status) where status == 403: return "This account is disabled or access was denied."
        case .rejected(let status) where status == 402: return "No minutes remain in this account."
        case .rejected(let status) where status == 409: return "The session changed. Recover its current state before trying again."
        case .rejected: return "The local backend could not complete the request. Please retry."
        case .response: return "The backend response does not match this account or service mode."
        }
    }
}

@MainActor
protocol PreviewAccountService {
    func load(_ persona: PreviewPersona) async throws -> PreviewAccountSnapshot
}

private final class PreviewRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // Never forward fixture credentials to another endpoint.
    }
}

@MainActor
final class PreviewBackendClient: PreviewAccountService, PreviewAnswerService {
    private let baseURL: URL
    private let session: URLSession
    let managedMode: Bool
    private var managedActionOwner: String?

    nonisolated static func validate(_ value: String) throws -> URL {
        guard let parts = URLComponents(string: value), parts.scheme == "http", parts.host == "127.0.0.1",
              let port = parts.port, (1024...65535).contains(port), parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path),
              let url = parts.url else { throw PreviewAccountError.configuration }
        return url
    }

    init(endpoint: String = "http://127.0.0.1:8787", configuration: URLSessionConfiguration = .ephemeral, managed: Bool = false) throws {
        baseURL = try Self.validate(endpoint)
        managedMode = managed
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        session = URLSession(configuration: configuration, delegate: PreviewRedirectBlocker(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func request<T: Decodable>(_ path: String, persona: PreviewPersona, method: String = "GET", key: String? = nil, version: Int? = nil) async throws -> T {
        guard persona.isManaged == managedMode else { throw PreviewAccountError.response }
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("Bearer \(persona.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key { request.setValue(key, forHTTPHeaderField: "Idempotency-Key") }
        if let version { request.setValue(String(version), forHTTPHeaderField: "X-Session-Version") }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch {
            if Task.isCancelled { throw CancellationError() }
            throw PreviewAccountError.unavailable
        }
        guard let http = response as? HTTPURLResponse else { throw PreviewAccountError.response }
        guard http.statusCode == 200 else { throw PreviewAccountError.rejected(http.statusCode) }
        guard data.count <= 16_384, http.mimeType == "application/json" else { throw PreviewAccountError.response }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw PreviewAccountError.response }
    }

    func load(_ persona: PreviewPersona) async throws -> PreviewAccountSnapshot {
        struct Me: Decodable {
            struct Capabilities: Decodable { let paid_sessions: Bool; let managed_ai: Bool?; let managed_actions: Bool?; let metered_sessions: Bool?; let subscription_checkout: String? }
            let account: PreviewAccount
            let mode: String
            let capabilities: Capabilities
        }
        guard persona.isManaged == managedMode else { throw PreviewAccountError.response }
        if managedMode {
            struct Bootstrap: Decodable { let account: PreviewAccount; let mode: String }
            let value: Bootstrap = try await request("v1/auth/bootstrap", persona: persona, method: "POST")
            guard value.mode == "local-supabase", value.account.id == persona.rawValue else { throw PreviewAccountError.response }
        }
        let me: Me = try await request("v1/me", persona: persona)
        guard (managedMode ? me.mode == "local-supabase" : ["local-fake", "local-ledger"].contains(me.mode)), !me.capabilities.paid_sessions,
              me.account.id == persona.rawValue, me.account.status == "active",
              ["customer", "admin"].contains(me.account.role) else { throw PreviewAccountError.response }
        try Task.checkCancellation()
        let wallet: PreviewWallet = try await request("v1/wallet", persona: persona)
        guard wallet.simulated == !managedMode, wallet.available_seconds >= 0, wallet.reserved_seconds >= 0 else {
            throw PreviewAccountError.response
        }
        let managedAI = managedMode && me.capabilities.managed_ai == true && me.capabilities.metered_sessions == true
        guard !managedMode || me.capabilities.managed_ai != true || managedAI else { throw PreviewAccountError.response }
        managedActionOwner = managedAI && me.capabilities.managed_actions == true ? persona.storageKey : nil
        return PreviewAccountSnapshot(account: me.account, wallet: wallet, meteringAvailable: me.mode == "local-ledger" || managedAI, managedAI: managedAI, managedActions: managedActionOwner != nil,
                                      subscriptionCheckout: managedMode && me.capabilities.subscription_checkout == "razorpay_test")
    }

    func streamAnswer(_ persona: PreviewPersona, session meter: PreviewMeterSession, question: String,
                      key: String) -> AsyncThrowingStream<PreviewAnswerEvent, Error> {
        streamAction(persona, session: meter, input: question, key: key, purpose: .answer)
    }

    func streamAction(_ persona: PreviewPersona, session meter: PreviewMeterSession, input: String,
                      key: String, purpose: PreviewAIPurpose) -> AsyncThrowingStream<PreviewAnswerEvent, Error> {
        streamRequest(persona,session:meter,input:input,key:key,purpose:purpose,request:nil)
    }
    func streamRequest(_ persona: PreviewPersona, session meter: PreviewMeterSession, input: String,
                      key: String, purpose: PreviewAIPurpose, request context: PreviewRequestContext?) -> AsyncThrowingStream<PreviewAnswerEvent, Error> {
        AsyncThrowingStream { continuation in
            let operation = Task { @MainActor in
                do {
                    try Task.checkCancellation()
                    guard UUID(uuidString: meter.id) != nil, meter.user_id == persona.rawValue,
                          meter.state == .active, persona.isManaged == self.managedMode,
                          !self.managedMode || purpose == .answer || self.managedActionOwner == persona.storageKey else { throw PreviewAnswerError.inactive }
                    var request = URLRequest(url: baseURL.appendingPathComponent(purpose.path(sessionID: meter.id)))
                    request.httpMethod = "POST"
                    request.setValue("Bearer \(persona.token)", forHTTPHeaderField: "Authorization")
                    request.setValue(key, forHTTPHeaderField: "Idempotency-Key")
                    request.setValue(String(meter.command_version), forHTTPHeaderField: "X-Session-Version")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    var body: [String:Any] = [purpose.inputField:input]
                    if let context, !context.isEmpty {
                        let validated = try context.validated(purpose:purpose)
                        body["context"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(validated))
                    }
                    request.httpBody = try JSONSerialization.data(withJSONObject:body)
                    let (bytes, response) = try await self.session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else { throw PreviewAnswerError.invalidResponse }
                    guard http.statusCode == 200 else { throw PreviewAnswerError.rejected(http.statusCode) }
                    guard http.mimeType == "text/event-stream" else { throw PreviewAnswerError.invalidResponse }
                    var parser = PreviewAnswerByteParser(expectedPurpose: purpose, expectedSimulated: !self.managedMode)
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        if let event = try parser.consume(byte) {
                            continuation.yield(event)
                            if parser.terminal { continuation.finish(); return }
                        }
                    }
                    throw PreviewAnswerError.invalidResponse // Missing terminal event is not success.
                } catch {
                    continuation.finish(throwing: error is PreviewAnswerError || Task.isCancelled ? error : PreviewAnswerError.unavailable)
                }
            }
            continuation.onTermination = { _ in operation.cancel() }
        }
    }
}

extension PreviewBackendClient: PreviewAudioService {
    func audioStatus(_ persona: PreviewPersona, session meter: PreviewMeterSession) async throws -> PreviewAudioStatus {
        guard UUID(uuidString: meter.id) != nil, meter.user_id == persona.rawValue, meter.state == .active, persona.isManaged == managedMode else { throw PreviewAudioError.inactive }
        let value: PreviewAudioStatus = try await request("v1/sessions/\(meter.id)/audio", persona: persona)
        return try value.validated(expectedSimulated: !managedMode)
    }

    func sendAudio(_ persona: PreviewPersona, session meter: PreviewMeterSession, channel: PreviewAudioChannel,
                   sequence: Int, pcm: Data, key: String) async throws -> PreviewAudioTranscript {
        guard UUID(uuidString: meter.id) != nil, meter.user_id == persona.rawValue, meter.state == .active, persona.isManaged == managedMode else { throw PreviewAudioError.inactive }
        guard (0...9_999_999).contains(sequence), (2...32_000).contains(pcm.count), pcm.count % 2 == 0 else { throw PreviewAudioError.invalid }
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/sessions/\(meter.id)/audio/\(channel.rawValue)"))
        request.httpMethod = "POST"; request.httpBody = pcm
        request.setValue("Bearer \(persona.token)", forHTTPHeaderField: "Authorization")
        request.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        request.setValue(String(meter.command_version), forHTTPHeaderField: "X-Session-Version")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("pcm_s16le_16000_mono", forHTTPHeaderField: "X-Audio-Format")
        request.setValue(String(sequence), forHTTPHeaderField: "X-Audio-Sequence")
        do {
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.mimeType == "application/json", data.count <= 16_384 else { throw PreviewAudioError.unavailable }
            return try JSONDecoder().decode(PreviewAudioTranscript.self, from: data).validated(channel: channel, sequence: sequence, expectedSimulated: !managedMode)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw (error as? PreviewAudioError) ?? PreviewAudioError.unavailable
        }
    }
}

@MainActor
final class AccountPreviewModel: ObservableObject {
    @Published private(set) var snapshot: PreviewAccountSnapshot?
    @Published private(set) var isBusy = false
    @Published private(set) var message: String?
    let meter: PreviewMeterModel
    let answers: PreviewAnswerModel
    let accountData: PreviewAccountDataModel
    let audio: PreviewAudioModel
    let captureCheck: CaptureCheckModel
    let subscription: PreviewSubscriptionModel
    let automatic: AutomaticAnswerModel
    let screenshot: ReviewedScreenshotModel
    private let service: any PreviewAccountService
    private var persona: PreviewPersona?
    private var generation = 0
    private var request: Task<PreviewAccountSnapshot, Error>?

    init(service: any PreviewAccountService, files: PreviewAccountFiles? = nil) {
        self.service = service
        subscription = PreviewSubscriptionModel(service: service as? any PreviewSubscriptionService)
        meter = PreviewMeterModel(service: service as? any PreviewMeterService)
        let data = PreviewAccountDataModel(files: files)
        accountData = data
        let responseService = (service as? any PreviewAnswerService).map { ContextualPreviewService(base:$0,data:data) }
        let responseModel = PreviewAnswerModel(service: responseService)
        answers = responseModel
        let auto = AutomaticAnswerModel(meter:meter,answers:responseModel)
        automatic = auto
        let screen = ReviewedScreenshotModel(meter:meter,answers:responseModel)
        screenshot = screen
        let audioModel = PreviewAudioModel(service: service as? any PreviewAudioService)
        audio = audioModel
        let capture = CaptureCheckModel(meter: meter, service: service as? any PreviewAudioService)
        captureCheck = capture
        capture.onTranscript = { [weak auto] value,persona,session in auto?.receive(value,persona:persona,session:session) }
        capture.onCaptureEnded = { [weak auto] in auto?.stop() }
        responseModel.onCompleted = { [weak data] in data?.completed($0) }
        responseModel.onClear = { [weak data] in data?.clearHistory() }
        meter.onInactive = { [weak responseModel, weak audioModel, weak capture, weak auto, weak screen] in
            auto?.stop(); screen?.clear()
            responseModel?.cancel(); audioModel?.stop(); capture?.meterBecameInactive()
        }
    }

    func signIn(_ selected: PreviewPersona) async {
        generation += 1
        let current = generation
        request?.cancel()
        snapshot = nil
        subscription.detach()
        persona = nil
        message = nil
        isBusy = true
        answers.clear(notify: false)
        automatic.stop(); screenshot.clear()
        audio.stop(clear: true)
        captureCheck.cancel(clear: true)
        accountData.detach()
        _ = await meter.detach()
        guard generation == current else { return }
        let operation = Task { try await service.load(selected) }
        request = operation
        defer {
            if generation == current { isBusy = false; request = nil }
        }
        do {
            let value = try await operation.value
            guard generation == current else { return }
            snapshot = value
            persona = selected
            answers.restore(accountData.attach(selected.storageKey))
            await meter.attach(selected, enabled: value.meteringAvailable)
            guard generation == current else { return }
            await subscription.attach(selected, enabled:value.subscriptionCheckout)
        } catch {
            guard generation == current else { return }
            // Present only our known errors, never raw transport/provider text.
            message = (error as? PreviewAccountError)?.localizedDescription ?? PreviewAccountError.unavailable.localizedDescription
        }
    }

    func refresh() async {
        guard let persona, !isBusy else { return }
        let current = generation
        isBusy = true
        defer { if current == generation { isBusy = false } }
        do {
            let value = try await service.load(persona)
            guard current == generation else { return }
            snapshot = value; message = nil
            if meter.isEnabled != value.meteringAvailable { await meter.attach(persona, enabled: value.meteringAvailable) }
            else if value.meteringAvailable { await meter.recover(pauseActive: meter.needsRecovery) }
            guard current == generation else { return }
            await subscription.attach(persona, enabled:value.subscriptionCheckout)
        } catch {
            guard current == generation else { return }
            message = (error as? PreviewAccountError)?.localizedDescription ?? PreviewAccountError.unavailable.localizedDescription
        }
    }

    func adoptManagedIdentity(_ selected: PreviewPersona) async {
        guard selected.isManaged, persona?.storageKey == selected.storageKey, snapshot != nil else {
            await signIn(selected); return
        }
        let current = generation
        isBusy = true
        defer { if current == generation { isBusy = false } }
        do {
            let value = try await service.load(selected)
            guard current == generation else { return }
            guard value.account.id == selected.rawValue else { throw PreviewAccountError.response }
            persona = selected; snapshot = value; message = nil
            meter.renewIdentity(selected)
            if meter.isEnabled != value.meteringAvailable { await meter.attach(selected, enabled: value.meteringAvailable) }
            guard current == generation else { return }
            await subscription.attach(selected, enabled:value.subscriptionCheckout)
        } catch {
            guard current == generation else { return }
            // Failure must not leave an old credential appearing refreshed.
            _ = await logout(revoke:false)
        }
    }

    @discardableResult
    func logout(revoke: Bool = true) async -> Bool {
        automatic.stop(); screenshot.clear()
        subscription.detach()
        let previous = persona
        answers.clear(notify: false)
        audio.stop(clear: true)
        captureCheck.cancel(clear: true)
        accountData.detach()
        generation += 1
        request?.cancel()
        request = nil
        snapshot = nil
        persona = nil
        message = nil
        isBusy = false
        let current = generation
        var confirmed = await meter.detach()
        if revoke, let previous, previous.isManaged {
            let revoked = await revokeManagedIdentity(previous)
            confirmed = confirmed && revoked
        }
        if generation == current && !confirmed {
            message = "Signed out locally. Session stop was not confirmed. Recover it on your next sign-in."
        }
        // Opted-in files remain scoped on disk; identity and display memory are cleared.
        return confirmed
    }

    func revokeManagedIdentity(_ identity: PreviewPersona) async -> Bool {
        guard identity.isManaged, let client = service as? PreviewBackendClient else { return false }
        do {
            struct SignedOut: Decodable { let signed_out: Bool }
            let result: SignedOut = try await client.request("v1/auth/logout", persona:identity,method:"POST")
            return result.signed_out
        } catch { return false }
    }
}
