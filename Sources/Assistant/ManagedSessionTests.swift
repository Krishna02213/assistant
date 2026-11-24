import Foundation

// Intercepts every backend request. Never opens devices, Keychain or provider APIs.
private final class ManagedSessionProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw PreviewAccountError.unavailable }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type":"application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@MainActor
enum ManagedSessionTests {
    static func run() async -> Int32 {
        var total = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            total += 1
            if !value { failures += 1; print("FAIL: \(name)") }
        }
        defer { ManagedSessionProtocol.handler = nil }
        do {
            let persona = try PreviewPersona(managedID: "11111111-1111-4111-8111-111111111111",
                                            token: "fixture.payload.signature", project: "fixture.supabase.co")
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ManagedSessionProtocol.self]
            let service = try PreviewBackendClient(configuration: configuration, managed: true)
            let id = "33333333-3333-4333-8333-333333333333"
            var enabled = true, invalidCapabilities = false, simulated = false, wrongOwner = false, paths: [String] = []
            var state: String? = nil, version = 0
            let now = 1_000_000
            func snapshot() -> [String:Any] {
                let open = state == "active" || state == "preparing"
                let reserved = state == "stopped" ? 0 : 60
                return ["session":["id":id,"user_id":wrongOwner ? "other" : persona.rawValue,
                    "state":(state ?? "stopped") as String,"active_ms":0,"charged_seconds":0,"reserved_seconds":reserved,
                    "last_metered_ms":open ? now as Any : NSNull(),"lease_expires_ms":open ? (now + 15_000) as Any : NSNull(),
                    "command_version":version],"wallet":["available_seconds":reserved == 0 ? 60 : 0,"reserved_seconds":reserved],
                    "server_time_ms":now,"simulated_services":simulated]
            }
            ManagedSessionProtocol.handler = { request in
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture.payload.signature" else {
                    throw PreviewAccountError.response
                }
                let path = request.url!.path; paths.append(path)
                let account: [String:Any] = ["id":persona.rawValue,"email":"fixture@example.invalid","status":"active","role":"customer"]
                let object: [String:Any]
                switch path {
                case "/v1/auth/bootstrap": object = ["account":account,"mode":"local-supabase"]
                case "/v1/me": object = ["account":account,"mode":"local-supabase",
                    "capabilities":["paid_sessions":false,"managed_ai":enabled,"metered_sessions":enabled && !invalidCapabilities]]
                case "/v1/wallet": object = ["available_seconds":60,"reserved_seconds":0,"simulated":false]
                case "/v1/sessions/current": object = ["current":state == nil ? NSNull() : snapshot() as Any]
                case "/v1/sessions": state = "preparing"; version = 0; object = snapshot()
                case "/v1/sessions/\(id)/audio": object = ["simulated":simulated,"format":"pcm_s16le_16000_mono",
                    "channels":[["channel":"me","next_sequence":0,"running":false],["channel":"them","next_sequence":0,"running":false]]]
                case "/v1/sessions/\(id)/audio/me": object = ["request_id":UUID().uuidString,"channel":"me","sequence":0,"text":"",
                    "final":true,"simulated":simulated,"format":"pcm_s16le_16000_mono","billing":"active_session_time"]
                default:
                    guard request.httpMethod == "POST", request.value(forHTTPHeaderField:"Idempotency-Key") != nil,
                          let action = path.split(separator:"/").last, ["activate","pause","resume","stop"].contains(String(action))
                    else { throw PreviewAccountError.response }
                    if action != "stop" {
                        guard request.value(forHTTPHeaderField:"X-Session-Version") == String(version) else { throw PreviewAccountError.response }
                    }
                    version += 1
                    state = action == "stop" ? "stopped" : action == "pause" ? "paused" : "active"
                    object = snapshot()
                }
                return (200, try JSONSerialization.data(withJSONObject:object))
            }
            let loaded = try await service.load(persona)
            check(loaded.managedAI && loaded.meteringAvailable, "explicit managed capabilities enable the native session flow")
            enabled = false
            check(try await !service.load(persona).meteringAvailable, "disabled backend capabilities leave managed controls unavailable")
            enabled = true
            invalidCapabilities = true
            do { _ = try await service.load(persona); check(false,"inconsistent managed capabilities fail closed") }
            catch { check(true,"inconsistent managed capabilities fail closed") }
            invalidCapabilities = false
            let meter = PreviewMeterModel(service:service, automaticHeartbeat:false)
            await meter.attach(persona, enabled:true)
            await meter.start()
            check(meter.snapshot?.session.state == .active && meter.activeAnswerContext?.0 == persona, "managed preparation and activation retain signed identity")
            await meter.act(.pause)
            check(meter.snapshot?.session.state == .paused && meter.activeAnswerContext == nil, "managed pause closes the answer gate")
            await meter.act(.resume)
            check(meter.snapshot?.session.state == .active && meter.snapshot?.session.command_version == 3, "managed resume uses the latest command version")
            let active = meter.snapshot!.session
            let status = try await service.audioStatus(persona, session:active)
            check(!status.simulated && status.channels.count == 2, "managed status accepts only real provenance")
            let transcript = try await service.sendAudio(persona, session:active, channel:.me, sequence:0, pcm:Data(count:320), key:UUID().uuidString)
            check(!transcript.simulated && transcript.text.isEmpty, "managed transport accepts silence without fabricating speech")
            simulated = true
            do { _ = try await service.currentMeter(persona); check(false,"managed meter rejects simulated provenance") }
            catch { check(true,"managed meter rejects simulated provenance") }
            do { _ = try await service.audioStatus(persona, session:active); check(false,"managed audio rejects simulated status") }
            catch { check(true,"managed audio rejects simulated status") }
            do { _ = try await service.sendAudio(persona, session:active, channel:.me, sequence:0, pcm:Data(count:320), key:UUID().uuidString); check(false,"managed audio rejects simulated transcript") }
            catch { check(true,"managed audio rejects simulated transcript") }
            simulated = false; wrongOwner = true
            do { _ = try await service.currentMeter(persona); check(false,"managed meter rejects another account") }
            catch { check(true,"managed meter rejects another account") }
            wrongOwner = false
            let before = paths.count
            do {
                for try await _ in service.streamAction(persona, session:active, input:"fixture", key:UUID().uuidString, purpose:.draft) {}
                check(false,"unimplemented managed actions rejected")
            } catch { check(paths.count == before,"unimplemented managed actions rejected before transport") }
            do { _ = try await service.load(.alice); check(false,"sample identity cannot enter managed transport") }
            catch { check(paths.count == before,"sample identity cannot enter managed transport") }
            let detached = await meter.detach()
            check(detached && state == "stopped" && !meter.isEnabled, "managed detach stops owned time and removes controls")
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("assistant-managed-fixture-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:root) }
            let account = AccountPreviewModel(service:service, files:PreviewAccountFiles(root:root))
            await account.signIn(persona)
            await account.meter.start()
            check(account.meter.activeAnswerContext != nil, "managed account exposes its configured meter")
            enabled = false
            await account.refresh()
            check(!account.meter.isEnabled && state == "stopped", "capability removal stops active time and closes controls")
            enabled = true
            await account.adoptManagedIdentity(persona)
            check(account.meter.isEnabled && account.snapshot?.managedAI == true, "credential renewal can adopt newly configured capabilities")
            _ = await account.logout(revoke:false)

            func parse(_ wire: String, expected: Bool) throws -> [PreviewAnswerEvent] {
                var parser = PreviewAnswerByteParser(expectedSimulated:expected), result:[PreviewAnswerEvent] = []
                for byte in wire.utf8 { if let event = try parser.consume(byte) { result.append(event) } }
                guard parser.terminal else { throw PreviewAnswerError.invalidResponse }
                return result
            }
            func wire(_ started: Bool, _ completed: Bool) -> String {
                "event: started\ndata: {\"request_id\":\"\(id)\",\"simulated\":\(started)}\n\nevent: delta\ndata: {\"text\":\"Fixture answer\"}\n\nevent: completed\ndata: {\"simulated\":\(completed),\"billing\":\"active_session_time\"}\n\n"
            }
            check(try parse(wire(false,false),expected:false).last == .completed, "managed SSE completes with matching real provenance")
            for (start,end,expected) in [(true,true,false),(false,true,false),(false,false,true),(true,false,true)] {
                do { _ = try parse(wire(start,end),expected:expected); check(false,"SSE rejects mixed or wrong service provenance") }
                catch { check(true,"SSE rejects mixed or wrong service provenance") }
            }
        } catch { check(false,"managed session fixture journey") }
        print("Managed sessions: \(total - failures)/\(total) checks passed")
        return failures == 0 ? 0 : 1
    }

    static func smoke() async -> Int32 {
        // This entry point requires the database test harness's generated identity.
        let env = ProcessInfo.processInfo.environment
        guard env["ASSISTANT_MANAGED_FIXTURE"] == "true",
              let jwt = env["ASSISTANT_MANAGED_FIXTURE_TOKEN"],
              let endpoint = env["ASSISTANT_PREVIEW_BACKEND_URL"] else { return 1 }
        let meter: PreviewMeterModel
        do {
            let persona = try PreviewPersona(managedID:"11111111-1111-4111-8111-111111111111",
                                            token:jwt, project:"assistantfixture.supabase.co")
            let client = try PreviewBackendClient(endpoint:endpoint, managed:true)
            meter = PreviewMeterModel(service:client, automaticHeartbeat:false)
            do {
                let loaded = try await client.load(persona)
                guard loaded.managedAI && loaded.meteringAvailable else { throw PreviewAccountError.response }
                await meter.attach(persona, enabled:true)
                await meter.start()
                guard let active = meter.activeAnswerContext?.1 else { throw PreviewAnswerError.inactive }
                let status = try await client.audioStatus(persona, session:active)
                guard !status.simulated, status.channels.allSatisfy({!$0.running}) else { throw PreviewAudioError.invalid }
                let audio = try await client.sendAudio(persona, session:active, channel:.me, sequence:0,
                                                      pcm:Data(count:320), key:UUID().uuidString)
                guard audio.text.isEmpty && !audio.simulated else { throw PreviewAudioError.invalid }
                var text = "", completed = false
                for try await event in client.streamAnswer(persona, session:active, question:"offline fixture", key:UUID().uuidString) {
                    switch event {
                    case .delta(let chunk): text += chunk
                    case .completed: completed = true
                    case .failed: throw PreviewAnswerError.invalidResponse
                    default: break
                    }
                }
                guard completed && text == "Fixture answer" else { throw PreviewAnswerError.invalidResponse }
                guard loaded.managedActions else { throw PreviewAnswerError.invalidResponse }
                let actions = PreviewAnswerModel(service:client)
                for purpose in PreviewAIPurpose.allCases where purpose != .answer {
                    actions.question = "Explicit managed action fixture"
                    await actions.ask(context:meter.activeAnswerContext,purpose:purpose)
                    guard actions.message == nil, !actions.text.isEmpty else { throw PreviewAnswerError.invalidResponse }
                }
                actions.clear(notify:false)
                await meter.act(.pause)
                guard meter.snapshot?.session.state == .paused && meter.activeAnswerContext == nil else { throw PreviewAnswerError.inactive }
                await meter.act(.resume)
                guard meter.activeAnswerContext != nil else { throw PreviewAnswerError.inactive }
                await meter.act(.stop)
                guard meter.snapshot?.session.state == .stopped else { throw PreviewAnswerError.inactive }
                let detached = await meter.detach()
                guard detached else { throw PreviewAccountError.response }
                print("Managed native HTTP smoke passed: signed bootstrap, capabilities, metered session, silence, real-marked SSE, pause/resume and stop; injected providers only.")
                return 0
            } catch {
                _ = await meter.detach()
                print("FAIL: managed native HTTP fixture journey")
                return 1
            }
        } catch { print("FAIL: managed native HTTP fixture setup"); return 1 }
    }
}
