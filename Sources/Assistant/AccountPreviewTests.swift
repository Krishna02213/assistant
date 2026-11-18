import Foundation

private final class PreviewStubProtocol: URLProtocol {
    static var handler: ((URLRequest) -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler, let url = request.url else { return }
        let (status, data) = handler(request)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
private final class PreviewGateService: PreviewAccountService {
    private var pending: CheckedContinuation<PreviewAccountSnapshot, Error>?
    private var observer: CheckedContinuation<Void, Never>?
    private var started = false

    func load(_ persona: PreviewPersona) async throws -> PreviewAccountSnapshot {
        if persona == .bob { return AccountPreviewTests.sample(.bob) }
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            started = true
            observer?.resume()
            observer = nil
        }
    }
    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { observer = $0 }
    }
    func finish() { pending?.resume(returning: AccountPreviewTests.sample(.alice)); pending = nil }
}

@MainActor
enum AccountPreviewTests {
    static func sample(_ persona: PreviewPersona) -> PreviewAccountSnapshot {
        PreviewAccountSnapshot(account: PreviewAccount(id: persona.rawValue, email: "\(persona.rawValue)@example.invalid",
                                                      status: "active", role: "customer"),
                               wallet: PreviewWallet(available_seconds: persona == .alice ? 600 : 0,
                                                     reserved_seconds: 0, simulated: true))
    }

    static func run() async -> Int32 {
        var total = 0
        var failures = 0
        func check(_ value: Bool, _ name: String) {
            total += 1
            if !value { failures += 1; print("FAIL: \(name)") }
        }
        for endpoint in ["https://example.com", "http://localhost:8787", "http://127.0.0.1:8787?x=1",
                         "http://user:pass@127.0.0.1:8787", "http://127.0.0.1:8787/path", "http://127.0.0.1:80"] {
            do { _ = try PreviewBackendClient.validate(endpoint); check(false, "reject nonpreview URL") }
            catch { check(true, "reject nonpreview URL") }
        }
        do {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [PreviewStubProtocol.self]
            let client = try PreviewBackendClient(configuration: configuration)
            let me = #"{"account":{"id":"alice","email":"alice@example.invalid","status":"active","role":"customer"},"mode":"local-fake","capabilities":{"paid_sessions":false}}"#
            let wallet = #"{"available_seconds":600,"reserved_seconds":0,"simulated":true}"#
            var requests = 0
            PreviewStubProtocol.handler = { request in
                requests += 1
                let value = request.url?.path == "/v1/me" ? me : wallet
                return (200, Data(value.utf8))
            }
            let snapshot = try await client.load(.alice)
            check(snapshot.wallet.available_seconds == 600 && requests == 2, "load account plus wallet")
            check(snapshot.wallet.formattedBalance == "10m 0s", "format simulated minutes")

            for badWallet in [wallet.replacingOccurrences(of: "600", with: "-1"), wallet.replacingOccurrences(of: "true", with: "false")] {
                PreviewStubProtocol.handler = { request in (200, Data((request.url?.path == "/v1/me" ? me : badWallet).utf8)) }
                do { _ = try await client.load(.alice); check(false, "reject invalid wallet") }
                catch { check(true, "reject invalid wallet") }
            }
            for badMe in [me.replacingOccurrences(of: "local-fake", with: "local-supabase"),
                          me.replacingOccurrences(of: "alice", with: "bob"),
                          me.replacingOccurrences(of: "false", with: "true")] {
                PreviewStubProtocol.handler = { _ in (200, Data(badMe.utf8)) }
                do { _ = try await client.load(.alice); check(false, "reject mismatched backend/account") }
                catch { check(true, "reject mismatched backend/account") }
            }
            PreviewStubProtocol.handler = { _ in (200, Data("not-json".utf8)) }
            do { _ = try await client.load(.alice); check(false, "malformed response fails") }
            catch { check(true, "malformed response fails") }

            PreviewStubProtocol.handler = { request in
                let matches = request.value(forHTTPHeaderField: "Authorization") == "Bearer local-alice"
                return (matches ? 403 : 500, Data("private-provider-detail".utf8))
            }
            let rejected = AccountPreviewModel(service: client)
            await rejected.signIn(.alice)
            check(rejected.snapshot == nil && rejected.message?.contains("disabled") == true, "rejected login clears account")
            check(rejected.message?.contains("private-provider-detail") == false, "do not expose response bodies")
            PreviewStubProtocol.handler = nil
        } catch { check(false, "client fixture setup") }

        let gate = PreviewGateService()
        let model = AccountPreviewModel(service: gate)
        let delayed = Task { await model.signIn(.alice) }
        await gate.waitUntilStarted()
        await model.logout()
        gate.finish()
        await delayed.value
        check(model.snapshot == nil && !model.isBusy && model.message == nil, "logout blocks late sign-in completion")

        let switching = PreviewGateService()
        let switched = AccountPreviewModel(service: switching)
        let oldLogin = Task { await switched.signIn(.alice) }
        await switching.waitUntilStarted()
        await switched.signIn(.bob)
        switching.finish()
        await oldLogin.value
        check(switched.snapshot?.account.id == "bob" && switched.snapshot?.wallet.available_seconds == 0,
              "older account response cannot replace current account")
        await switched.logout()
        check(switched.snapshot == nil && !switched.isBusy, "signout clears account and balance")
        print("Account preview: \(total - failures)/\(total) checks passed")
        return failures == 0 ? 0 : 1
    }

    static func smoke() async -> Int32 {
        do {
            let service = try PreviewBackendClient(endpoint: ProcessInfo.processInfo.environment["ASSISTANT_PREVIEW_BACKEND_URL"] ?? "http://127.0.0.1:8787")
            let model = AccountPreviewModel(service: service)
            await model.signIn(.alice)
            guard model.snapshot?.wallet.available_seconds == 600 else { print("FAIL: Alice loopback login"); return 1 }
            await model.refresh()
            guard model.snapshot?.account.id == "alice" else { print("FAIL: refresh"); return 1 }
            await model.signIn(.bob)
            guard model.snapshot?.wallet.available_seconds == 0, model.snapshot?.account.id == "bob" else {
                print("FAIL: account switch"); return 1
            }
            await model.logout()
            guard model.snapshot == nil else { print("FAIL: logout"); return 1 }
            await model.signIn(.disabled)
            guard model.snapshot == nil, model.message != nil else { print("FAIL: disabled account"); return 1 }
            print("Account preview loopback smoke: 5/5 checks passed; no paid services used")
            return 0
        } catch { print("FAIL: local preview configuration"); return 1 }
    }
}
