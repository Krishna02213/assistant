import AppKit
import AuthenticationServices
import Combine
import CryptoKit
import Foundation
import Security

enum ManagedAuthError: LocalizedError {
    case configuration, invalid, cancelled, unavailable, keychain, cooldown, googleNotConfigured
    var errorDescription: String? {
        switch self {
        case .configuration: return "Configure the public Supabase project URL and publishable key to enable sign-in."
        case .invalid: return "Sign-in response or code was invalid. Retry explicitly."
        case .cancelled: return "Sign-in cancelled."
        case .unavailable: return "Sign-in could not complete. Check configuration and connection, then retry."
        case .keychain: return "Could not access saved sign-in in Keychain. Unlock it and retry."
        case .cooldown: return "Wait 60 seconds before requesting another email code."
        case .googleNotConfigured: return "Google sign-in is not enabled yet. Finish the Google client setup in Supabase, then try again."
        }
    }
}
struct ManagedAuthConfiguration {
    let project: URL
    let publishableKey: String
    static let callback = URL(string: "assistant-account-preview://auth/callback")!
    init(project: String, key: String) throws {
        guard let parts = URLComponents(string: project), parts.scheme == "https", let host = parts.host,
              host.range(of: #"^[a-z0-9]+\.supabase\.co$"#, options: .regularExpression) != nil,
              parts.port == nil, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["", "/"].contains(parts.path), let url = parts.url,
              key.count <= 2000, key.range(of: #"^sb_publishable_[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
        else { throw ManagedAuthError.configuration }
        self.project = url; publishableKey = key
    }
    static func environment(_ environment: [String:String]) throws -> Self? {
        let project = environment["ASSISTANT_AUTH_PROJECT_URL"], key = environment["ASSISTANT_AUTH_PUBLISHABLE_KEY"]
        if project == nil && key == nil { return nil }
        return try Self(project: project ?? "", key: key ?? "")
    }
    var namespace: String { project.host! }
}
struct ManagedCredential: Codable {
    let accessToken: String
    let refreshToken: String
    let userID: String
    let expiresAt: Date
    func identity(project: String) throws -> PreviewPersona {
        guard !refreshToken.isEmpty, refreshToken.count <= 8192 else { throw ManagedAuthError.invalid }
        return try PreviewPersona(managedID: userID, token: accessToken, project: project)
    }
}
struct ManagedPKCE {
    let verifier: String
    let state: String
    init() throws {
        func random() throws -> String {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw ManagedAuthError.unavailable }
            return Data(bytes).base64URLEncoded
        }
        verifier = try random(); state = try random()
    }
    static func challenge(for verifier: String) -> String { Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded }
    var challenge: String { Self.challenge(for: verifier) }
    func authorizationURL(_ configuration: ManagedAuthConfiguration) -> URL {
        var redirect = URLComponents(url: ManagedAuthConfiguration.callback, resolvingAgainstBaseURL: false)!
        redirect.queryItems = [URLQueryItem(name: "state", value: state)]
        var url = URLComponents(url: configuration.project.appendingPathComponent("auth/v1/authorize"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name:"provider",value:"google"),URLQueryItem(name:"redirect_to",value:redirect.url!.absoluteString),
                         URLQueryItem(name:"code_challenge",value:challenge),URLQueryItem(name:"code_challenge_method",value:"s256")]
        return url.url!
    }
    func code(from callback: URL) throws -> String {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false), parts.scheme == "assistant-account-preview",
              parts.host == "auth", parts.path == "/callback", parts.port == nil, parts.user == nil, parts.password == nil,
              parts.fragment == nil else { throw ManagedAuthError.invalid }
        let items = parts.queryItems ?? []
        guard items.count == 2, items.filter({$0.name == "state"}).count == 1,
              items.first(where:{$0.name == "state"})?.value == state,
              let code = items.first(where:{$0.name == "code"})?.value, !code.isEmpty, code.count <= 4096 else { throw ManagedAuthError.invalid }
        return code
    }
}
private extension Data {
    var base64URLEncoded: String { base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"") }
}
@MainActor
protocol ManagedAuthService {
    func ensureGoogleEnabled() async throws
    func sendOTP(email: String) async throws
    func verifyOTP(email: String, code: String) async throws -> ManagedCredential
    func exchange(code: String, verifier: String) async throws -> ManagedCredential
    func refresh(_ credential: ManagedCredential) async throws -> ManagedCredential
    func signOut(_ credential: ManagedCredential) async throws
}
private final class ManagedRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
@MainActor
final class SupabaseManagedAuth: ManagedAuthService {
    let configuration: ManagedAuthConfiguration
    private let session: URLSession
    init(configuration: ManagedAuthConfiguration, transport: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
        transport.urlCache = nil; transport.httpCookieStorage = nil; transport.urlCredentialStorage = nil
        transport.timeoutIntervalForRequest = 10; transport.timeoutIntervalForResource = 15
        session = URLSession(configuration: transport, delegate: ManagedRedirectBlocker(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    private func call(_ path: String, query: String? = nil, body: [String:String]? = nil, token: String? = nil, method: String = "POST") async throws -> Data {
        var url = URLComponents(url: configuration.project.appendingPathComponent("auth/v1/" + path), resolvingAgainstBaseURL: false)!
        url.percentEncodedQuery = query
        var request = URLRequest(url: url.url!)
        request.httpMethod = method
        if method == "GET" {
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        }
        request.setValue(configuration.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField:"Authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        do {
            let (data,response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, (200...204).contains(http.statusCode), data.count <= 32_768 else { throw ManagedAuthError.unavailable }
            if !data.isEmpty && http.mimeType != "application/json" { throw ManagedAuthError.invalid }
            return data
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw (error as? ManagedAuthError) ?? ManagedAuthError.unavailable
        }
    }
    private func credential(_ data: Data) throws -> ManagedCredential {
        struct Response: Decodable {
            struct User: Decodable { let id: String; let email: String?; let email_confirmed_at: String? }
            let access_token: String; let refresh_token: String; let expires_in: Int; let token_type: String; let user: User
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data), response.token_type == "bearer",
              (1...86_400).contains(response.expires_in), response.user.email != nil, response.user.email_confirmed_at != nil else { throw ManagedAuthError.invalid }
        let value = ManagedCredential(accessToken: response.access_token, refreshToken: response.refresh_token,
            userID: response.user.id.lowercased(), expiresAt: Date().addingTimeInterval(TimeInterval(response.expires_in)))
        _ = try value.identity(project: configuration.namespace)
        return value
    }
    func ensureGoogleEnabled() async throws {
        struct Settings: Decodable {
            struct Providers: Decodable { let google: Bool }
            let external: Providers
        }
        let data = try await call("settings", query: "setup_check=" + UUID().uuidString, method: "GET")
        guard let value = try? JSONDecoder().decode(Settings.self, from: data) else { throw ManagedAuthError.unavailable }
        guard value.external.google else { throw ManagedAuthError.googleNotConfigured }
    }
    func sendOTP(email: String) async throws { _ = try await call("otp",body:["email":email]) }
    func verifyOTP(email: String, code: String) async throws -> ManagedCredential { try credential(await call("verify",body:["email":email,"token":code,"type":"email"])) }
    func exchange(code: String, verifier: String) async throws -> ManagedCredential { try credential(await call("token",query:"grant_type=pkce",body:["auth_code":code,"code_verifier":verifier])) }
    func refresh(_ credential: ManagedCredential) async throws -> ManagedCredential {
        let value = try self.credential(await call("token",query:"grant_type=refresh_token",body:["refresh_token":credential.refreshToken]))
        guard value.userID == credential.userID else { throw ManagedAuthError.invalid }
        return value
    }
    func signOut(_ credential: ManagedCredential) async throws {
        _ = try credential.identity(project:configuration.namespace)
        _ = try await call("logout",query:"scope=local",token:credential.accessToken)
    }
}

@MainActor
protocol ManagedCredentialStore {
    func load() throws -> ManagedCredential?
    func save(_ credential: ManagedCredential) throws
    func delete() throws
}
@MainActor
final class ManagedKeychainStore: ManagedCredentialStore {
    private let account: String
    init(configuration: ManagedAuthConfiguration, backend: String) {
        account = SHA256.hash(data: Data((configuration.project.absoluteString + "|" + backend).utf8)).map { String(format:"%02x",$0) }.joined()
    }
    private var query: [String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"local.assistant.accountpreview.auth",kSecAttrAccount as String:account] }
    func load() throws -> ManagedCredential? {
        var query = query; query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary,&item)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = item as? Data, data.count <= 32_768,
              let credential = try? JSONDecoder().decode(ManagedCredential.self,from:data) else { throw ManagedAuthError.keychain }
        return credential
    }
    func save(_ credential: ManagedCredential) throws {
        let data = try JSONEncoder().encode(credential)
        guard data.count <= 32_768 else { throw ManagedAuthError.keychain }
        let attributes: [String:Any] = [kSecValueData as String:data,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let result = SecItemUpdate(query as CFDictionary,attributes as CFDictionary)
        if result == errSecItemNotFound {
            guard SecItemAdd(query.merging(attributes) { _,new in new } as CFDictionary,nil) == errSecSuccess else { throw ManagedAuthError.keychain }
        } else if result != errSecSuccess { throw ManagedAuthError.keychain }
    }
    func delete() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw ManagedAuthError.keychain }
    }
}
@MainActor
protocol ManagedAuthBrowser: AnyObject {
    func authenticate(_ url: URL) async throws -> URL
    func cancel()
}
@MainActor
final class SystemManagedAuthBrowser: NSObject, ManagedAuthBrowser, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL,Error>?
    private var operation: UUID?
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { NSApp.keyWindow ?? NSApp.windows.first ?? NSWindow() }
    func authenticate(_ url: URL) async throws -> URL {
        guard continuation == nil else { throw ManagedAuthError.unavailable }
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { output in
                let id = UUID(); operation = id; continuation = output
                let value = ASWebAuthenticationSession(url:url,callbackURLScheme:"assistant-account-preview") { [weak self] callback,error in
                    Task { @MainActor in
                        guard let self, self.operation == id else { return }
                        let pending = self.continuation
                        self.continuation = nil; self.operation = nil; self.session = nil
                        if let callback, error == nil { pending?.resume(returning:callback) }
                        else { pending?.resume(throwing:ManagedAuthError.cancelled) }
                    }
                }
                value.presentationContextProvider = self; value.prefersEphemeralWebBrowserSession = true
                session = value
                if !value.start() { cancel() }
            }
        },onCancel:{ [weak self] in Task { @MainActor in self?.cancel() } })
    }
    func cancel() {
        let pending = continuation
        continuation = nil; operation = nil
        session?.cancel(); session = nil
        pending?.resume(throwing:ManagedAuthError.cancelled)
    }
}

@MainActor
final class ManagedAuthController: ObservableObject {
    @Published var email = ""
    @Published var code = ""
    @Published private(set) var isBusy = false
    @Published private(set) var message: String?
    let configuration: ManagedAuthConfiguration
    private let service: any ManagedAuthService
    private let vault: any ManagedCredentialStore
    private let browser: any ManagedAuthBrowser
    private let account: AccountPreviewModel
    private var credential: ManagedCredential?
    @Published private(set) var pendingEmail: String?
    private var lastSent = -Double.infinity
    var resendWaitSeconds: Int {
        let elapsed = ProcessInfo.processInfo.systemUptime - lastSent
        return elapsed >= 60 ? 0 : max(0, Int(ceil(60 - elapsed)))
    }
    private var generation = 0
    private var operation: Task<Void,Never>?
    private var refreshTask: Task<Void,Never>?
    private var pendingLogout: ManagedCredential?
    init(configuration: ManagedAuthConfiguration, service: any ManagedAuthService, vault: any ManagedCredentialStore,
         browser: (any ManagedAuthBrowser)? = nil, account: AccountPreviewModel) {
        self.configuration = configuration; self.service = service; self.vault = vault
        self.browser = browser ?? SystemManagedAuthBrowser(); self.account = account
    }
    @discardableResult
    private func run(_ work: @escaping @MainActor (Int) async throws -> Void) -> Task<Void,Never> {
        guard !isBusy else { return Task {} }
        generation += 1; let current = generation
        isBusy = true; message = nil
        let job = Task {
            defer { if current == generation { isBusy = false; operation = nil } }
            do { try Task.checkCancellation(); try await work(current) }
            catch { if current == generation { message = (error as? ManagedAuthError)?.localizedDescription ?? ManagedAuthError.unavailable.localizedDescription } }
        }
        operation = job; return job
    }
    private func accept(_ value: ManagedCredential, current: Int) async throws {
        guard current == generation, value.expiresAt > Date() else { try? await service.signOut(value); throw ManagedAuthError.cancelled }
        let identity = try value.identity(project: configuration.namespace)
        await account.adoptManagedIdentity(identity)
        guard current == generation else { return }
        guard account.snapshot?.account.id == value.userID else {
            try? await service.signOut(value); try? vault.delete(); credential = nil; throw ManagedAuthError.unavailable
        }
        do { try vault.save(value) }
        catch { _ = await account.logout(); try? await service.signOut(value); throw ManagedAuthError.keychain }
        credential = value; pendingEmail = nil; code = ""; email = ""
        pendingLogout = nil
        message = "Signed in. Backend services remain in development mode."
        refreshTask?.cancel()
        let delay = max(5,value.expiresAt.timeIntervalSinceNow-60), subject = value.userID
        refreshTask = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
            guard let self, self.credential?.userID == subject, self.account.snapshot != nil else { return }
            while self.isBusy { do { try await Task.sleep(for:.milliseconds(100)) } catch { return } }
            await self.restore().value
        }
    }
    @discardableResult
    func sendOTP() -> Task<Void,Never> {
        run { current in
            let input = self.email.trimmingCharacters(in:.whitespacesAndNewlines)
            guard input.count <= 254, input.range(of:#"^[^\s@]+@[^\s@]+\.[^\s@]+$"#,options:.regularExpression) != nil else { throw ManagedAuthError.invalid }
            guard ProcessInfo.processInfo.systemUptime-self.lastSent >= 60 else { throw ManagedAuthError.cooldown }
            self.lastSent = ProcessInfo.processInfo.systemUptime
            try await self.service.sendOTP(email:input)
            guard current == self.generation else { return }
            self.pendingEmail = input; self.code = ""; self.message = "If eligible, an email code was sent. Enter it below."
        }
    }
    @discardableResult
    func verifyOTP() -> Task<Void,Never> {
        let token = code; code = ""
        return run { current in
            guard let email = self.pendingEmail, token.range(of:#"^[0-9]{6,8}$"#,options:.regularExpression) != nil else { throw ManagedAuthError.invalid }
            let value = try await self.service.verifyOTP(email:email,code:token)
            try await self.accept(value,current:current)
        }
    }
    @discardableResult
    func google() -> Task<Void,Never> {
        run { current in
            // A public settings check catches unfinished setup before a browser opens.
            // Check on every attempt so enabling the provider needs no app restart.
            try await self.service.ensureGoogleEnabled()
            try Task.checkCancellation()
            guard current == self.generation else { return }
            let pkce = try ManagedPKCE()
            let callback = try await self.browser.authenticate(pkce.authorizationURL(self.configuration))
            guard current == self.generation else { return }
            let code = try pkce.code(from:callback)
            let value = try await self.service.exchange(code:code,verifier:pkce.verifier)
            try await self.accept(value,current:current)
        }
    }
    @discardableResult
    func restore() -> Task<Void,Never> {
        run { current in
            do {
            guard var value = try self.vault.load() else { self.message = "No saved sign-in on this Mac."; return }
            _ = try value.identity(project:self.configuration.namespace)
            if value.expiresAt.timeIntervalSinceNow <= 60 {
                value = try await self.service.refresh(value)
                guard current == self.generation else { return }
                // Save rotation before any subsequent backend call can fail.
                try self.vault.save(value)
            }
            try await self.accept(value,current:current)
            } catch {
                if current == self.generation { self.credential = nil; _ = await self.account.logout(revoke:false) }
                throw error
            }
        }
    }
    private func cancelOperation() {
        generation += 1; operation?.cancel(); operation = nil; browser.cancel(); isBusy = false
        refreshTask?.cancel(); refreshTask = nil
        code = ""; pendingEmail = nil; message = "Sign-in cancelled."
    }
    func cancel() async {
        cancelOperation(); isBusy = true
        _ = await account.logout(revoke:false)
        isBusy = false
    }
    func logout() async {
        var old = credential ?? pendingLogout ?? (try? vault.load())
        cancelOperation(); isBusy = true; credential = nil; email = ""; code = ""
        let backendConfirmed = await account.logout()
        var confirmed = backendConfirmed
        if let saved = old, saved.expiresAt <= Date() {
            do {
                let rotated = try await service.refresh(saved)
                old = rotated
                confirmed = await account.revokeManagedIdentity(try rotated.identity(project: configuration.namespace))
            } catch { confirmed = false }
        }
        if let old { do { try await service.signOut(old) } catch { confirmed = false } }
        do { try vault.delete() } catch { confirmed = false }
        pendingLogout = confirmed ? nil : old
        isBusy = false
        message = confirmed ? "Signed out." : "Signed out locally. Credential removal or remote signout was not confirmed; retry signout."
    }
    func closeApp() async {
        cancelOperation(); credential = nil; pendingLogout = nil; email = ""; code = ""
        _ = await account.logout(revoke:false) // Retain saved refresh credential for explicit restoration.
    }
}
