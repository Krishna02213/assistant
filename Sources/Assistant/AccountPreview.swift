import Combine
import Foundation

enum PreviewPersona: String, CaseIterable, Identifiable {
    case alice, bob, disabled
    var id: String { rawValue }
    var token: String { "local-\(rawValue)" }
    var title: String {
        switch self {
        case .alice: return "Alice · sample balance"
        case .bob: return "Bob · empty wallet"
        case .disabled: return "Disabled account · error check"
        }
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
}

enum PreviewAccountError: LocalizedError {
    case configuration, unavailable, rejected(Int), response
    var errorDescription: String? {
        switch self {
        case .configuration: return "The account preview requires a 127.0.0.1 backend URL."
        case .unavailable: return "Cannot reach the local backend. Start it using the preview setup instructions, then retry."
        case .rejected(let status) where status == 401: return "This test sign-in was rejected. Choose a sample account and try again."
        case .rejected(let status) where status == 403: return "This account is disabled or access was denied."
        case .rejected: return "The local backend could not complete the request. Please retry."
        case .response: return "The backend response is not a valid local account preview."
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
final class PreviewBackendClient: PreviewAccountService {
    private let baseURL: URL
    private let session: URLSession

    static func validate(_ value: String) throws -> URL {
        guard let parts = URLComponents(string: value), parts.scheme == "http", parts.host == "127.0.0.1",
              let port = parts.port, (1024...65535).contains(port), parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path),
              let url = parts.url else { throw PreviewAccountError.configuration }
        return url
    }

    init(endpoint: String = "http://127.0.0.1:8787", configuration: URLSessionConfiguration = .ephemeral) throws {
        baseURL = try Self.validate(endpoint)
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        session = URLSession(configuration: configuration, delegate: PreviewRedirectBlocker(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    private func get<T: Decodable>(_ path: String, persona: PreviewPersona) async throws -> T {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.setValue("Bearer \(persona.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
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
            struct Capabilities: Decodable { let paid_sessions: Bool }
            let account: PreviewAccount
            let mode: String
            let capabilities: Capabilities
        }
        let me: Me = try await get("v1/me", persona: persona)
        guard me.mode == "local-fake", !me.capabilities.paid_sessions,
              me.account.id == persona.rawValue, me.account.status == "active",
              ["customer", "admin"].contains(me.account.role) else { throw PreviewAccountError.response }
        try Task.checkCancellation()
        let wallet: PreviewWallet = try await get("v1/wallet", persona: persona)
        guard wallet.simulated, wallet.available_seconds >= 0, wallet.reserved_seconds >= 0 else {
            throw PreviewAccountError.response
        }
        return PreviewAccountSnapshot(account: me.account, wallet: wallet)
    }
}

@MainActor
final class AccountPreviewModel: ObservableObject {
    @Published private(set) var snapshot: PreviewAccountSnapshot?
    @Published private(set) var isBusy = false
    @Published private(set) var message: String?
    private let service: any PreviewAccountService
    private var persona: PreviewPersona?
    private var generation = 0
    private var request: Task<PreviewAccountSnapshot, Error>?

    init(service: any PreviewAccountService) { self.service = service }

    func signIn(_ selected: PreviewPersona) async {
        generation += 1
        let current = generation
        request?.cancel()
        snapshot = nil
        persona = nil
        message = nil
        isBusy = true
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
        } catch {
            guard generation == current else { return }
            // Present only our known errors, never raw transport/provider text.
            message = (error as? PreviewAccountError)?.localizedDescription ?? PreviewAccountError.unavailable.localizedDescription
        }
    }

    func refresh() async {
        guard let persona else { return }
        await signIn(persona)
    }

    func logout() {
        generation += 1
        request?.cancel()
        request = nil
        snapshot = nil
        persona = nil
        message = nil
        isBusy = false
        // Fixture tokens are constants; no credential or personal file is persisted.
    }
}
