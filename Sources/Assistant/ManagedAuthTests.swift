import Foundation

private final class ManagedStubProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int,Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler=Self.handler else { throw ManagedAuthError.unavailable }
            var input=request
            if input.httpBody == nil, let stream=input.httpBodyStream {
                stream.open();defer{stream.close()}
                var data=Data(),bytes=[UInt8](repeating:0,count:1024)
                while true {
                    let count=stream.read(&bytes,maxLength:bytes.count)
                    if count <= 0 {break}
                    data.append(contentsOf:bytes.prefix(count))
                    guard data.count <= 32_768 else {throw ManagedAuthError.invalid}
                }
                input.httpBody=data
            }
            let (status,data)=try handler(input)
            let response=HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:data);client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self,didFailWithError:error) }
    }
    override func stopLoading() {}
}
@MainActor
private final class MemoryCredentialStore: ManagedCredentialStore {
    var value: ManagedCredential?
    var failSave=false
    var saves=0
    func load() throws -> ManagedCredential? { value }
    func save(_ credential: ManagedCredential) throws { if failSave {throw ManagedAuthError.keychain};value=credential;saves+=1 }
    func delete() throws { value=nil }
}
@MainActor
private final class MockManagedService: ManagedAuthService {
    var googleEnabled = true
    func ensureGoogleEnabled() async throws { if !googleEnabled { throw ManagedAuthError.googleNotConfigured } }
    var otpEmails:[String]=[],verifyEmails:[String]=[],exchanges=0,refreshes=0,signouts=0
    var gate=false
    var pending:CheckedContinuation<ManagedCredential,Error>?
    var observer:CheckedContinuation<Void,Never>?
    func sendOTP(email:String) async throws {otpEmails.append(email)}
    func verifyOTP(email:String,code:String) async throws -> ManagedCredential {
        verifyEmails.append(email)
        if gate {return try await withCheckedThrowingContinuation{pending=$0;observer?.resume();observer=nil}}
        return ManagedAuthTests.credential()
    }
    func exchange(code:String,verifier:String) async throws -> ManagedCredential {exchanges+=1;return ManagedAuthTests.credential()}
    func refresh(_ credential:ManagedCredential) async throws -> ManagedCredential {refreshes+=1;return ManagedAuthTests.credential(refresh:"rotated-refresh")}
    func signOut(_ credential:ManagedCredential) async throws {signouts+=1}
    func wait() async {if pending==nil {await withCheckedContinuation{observer=$0}}}
}
@MainActor
private final class MockManagedBrowser: ManagedAuthBrowser {
    var invalidState=false
    var last:URL?
    func authenticate(_ url:URL) async throws -> URL {
        last=url
        let parameters=URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!
        var callback=URLComponents(string:parameters.first{$0.name=="redirect_to"}!.value!)!
        if invalidState {callback.queryItems=[URLQueryItem(name:"state",value:"wrong")]}
        callback.queryItems!.append(URLQueryItem(name:"code",value:"fixture-auth-code"))
        return callback.url!
    }
    func cancel() {}
}
@MainActor
enum ManagedAuthTests {
    static let user="11111111-1111-4111-8111-111111111111"
    static func credential(refresh:String="fixture-refresh",expiry:Date=Date().addingTimeInterval(3600)) -> ManagedCredential {
        ManagedCredential(accessToken:"fixture.payload.signature",refreshToken:refresh,userID:user,expiresAt:expiry)
    }
    static func run() async -> Int32 {
        var total=0,failures=0
        func check(_ value:Bool,_ name:String){total+=1;if !value{failures+=1;print("FAIL: \(name)")}}
        let configuration:ManagedAuthConfiguration
        do{configuration=try ManagedAuthConfiguration(project:"https://fixture.supabase.co",key:"sb_publishable_fixture")}
        catch{print("FAIL: managed config fixture");return 1}
        for (url,key) in [("http://fixture.supabase.co","sb_publishable_x"),("https://evil.example","sb_publishable_x"),
            ("https://fixture.supabase.co/path","sb_publishable_x"),("https://fixture.supabase.co","sb_secret_secret"),
            ("https://fixture.supabase.co?x=1","sb_publishable_x")] {
            do{_ = try ManagedAuthConfiguration(project:url,key:key);check(false,"reject unsafe managed configuration")}
            catch{check(true,"reject unsafe managed configuration")}
        }
        do{check(try ManagedAuthConfiguration.environment([:]) == nil,"unconfigured mode remains local only")}
        catch{check(false,"unconfigured mode remains local only")}
        do{_ = try ManagedAuthConfiguration.environment(["ASSISTANT_AUTH_PROJECT_URL":"https://fixture.supabase.co"]);check(false,"partial config cannot fall back to fixtures")}
        catch{check(true,"partial config cannot fall back to fixtures")}
        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let file = directory.appendingPathComponent("connection.json")
            defer { try? FileManager.default.removeItem(at: directory) }
            check(try PreviewConnection.load(environment: [:], file: file) == nil, "absent saved connection stays in sample mode")
            let saved = PreviewConnection(projectURL: "https://fixture.supabase.co", publishableKey: "sb_publishable_fixture", backendURL: "http://127.0.0.1:8788")
            try saved.save(to: file)
            check(try PreviewConnection.load(environment: [:], file: file)?.backendURL == saved.backendURL, "double-click launch reads validated saved connection")
            let override = try PreviewConnection.load(environment: ["ASSISTANT_AUTH_PROJECT_URL": "https://other.supabase.co", "ASSISTANT_AUTH_PUBLISHABLE_KEY": "sb_publishable_other"], file: file)
            check(override?.projectURL == "https://other.supabase.co", "explicit environment pair overrides saved project")
            do {
                _ = try PreviewConnection.load(environment: ["ASSISTANT_AUTH_PUBLISHABLE_KEY": "sb_publishable_partial"], file: file)
                check(false, "partial override cannot borrow a saved project")
            } catch { check(true, "partial override cannot borrow a saved project") }
            try Data("{\"projectURL\":\"https://fixture.supabase.co\",\"publishableKey\":\"sb_secret_forbidden\",\"backendURL\":\"http://127.0.0.1:8788\"}".utf8).write(to: file)
            do { _ = try PreviewConnection.load(environment: [:], file: file); check(false, "secret key on disk cannot enable sign-in") }
            catch { check(true, "secret key on disk cannot enable sign-in") }
            try Data("invalid JSON".utf8).write(to: file)
            do { _ = try PreviewConnection.load(environment: [:], file: file); check(false, "broken saved config cannot silently enter sample mode") }
            catch { check(true, "broken saved config cannot silently enter sample mode") }
        } catch { check(false, "saved public connection fixture") }
        do {
            let pkce=try ManagedPKCE()
            check(pkce.verifier.count==43 && pkce.challenge.count==43 && pkce.state.count==43,"secure PKCE/state lengths")
            let browser=MockManagedBrowser()
            let callback=try await browser.authenticate(pkce.authorizationURL(configuration))
            check(try pkce.code(from:callback)=="fixture-auth-code","correct callback binds state and code")
            for bad in ["assistant-account-preview://auth/callback?state=wrong&code=x",
                "assistant-account-preview://evil/callback?state=\(pkce.state)&code=x",
                "assistant-account-preview://auth/callback?state=\(pkce.state)&code=x&code=y",
                "assistant-account-preview://auth/callback?state=\(pkce.state)&code=x#access_token=bad"] {
                do{_ = try pkce.code(from:URL(string:bad)!);check(false,"reject tampered OAuth callback")}
                catch{check(true,"reject tampered OAuth callback")}
            }
            let persona=try credential().identity(project:configuration.namespace)
            check(persona.isManaged && persona.rawValue==user && persona.storageKey != user,"managed identity namespaces account files")
            check(PreviewPersona.allCases.count==3 && PreviewPersona(rawValue:user)==nil,"managed credentials cannot be selected as a sample")
        }catch{check(false,"PKCE identity fixture")}
        let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[ManagedStubProtocol.self]
        let account:AccountPreviewModel
        do{account=AccountPreviewModel(service:try PreviewBackendClient(configuration:config,managed:true))}
        catch{check(false,"managed backend fixture");return 1}
        var paths:[String]=[]
        ManagedStubProtocol.handler={request in
            let path=request.url!.path;paths.append(path)
            let object:[String:Any]
            let record:[String:Any]=["id":user,"email":"user@example.invalid","status":"active","role":"customer"]
            switch path {
            case "/v1/auth/bootstrap":object=["account":record,"mode":"local-supabase"]
            case "/v1/me":object=["account":record,"mode":"local-supabase","capabilities":["paid_sessions":false]]
            case "/v1/wallet":object=["available_seconds":0,"reserved_seconds":0,"simulated":false]
            case "/v1/auth/logout":object=["signed_out":true]
            default:throw ManagedAuthError.invalid
            }
            return (200,try JSONSerialization.data(withJSONObject:object))
        }
        let service=MockManagedService(),vault=MemoryCredentialStore(),browser=MockManagedBrowser()
        let auth=ManagedAuthController(configuration:configuration,service:service,vault:vault,browser:browser,account:account)
        check(auth.resendWaitSeconds == 0 && auth.pendingEmail == nil, "OTP initially allows request without a pending email")
        auth.email="first@example.invalid";await auth.sendOTP().value
        check((1...60).contains(auth.resendWaitSeconds) && auth.pendingEmail == "first@example.invalid", "OTP UI exposes recipient and resend cooldown")
        auth.email="edited@example.invalid";auth.code="123456";await auth.verifyOTP().value
        check(service.verifyEmails==["first@example.invalid"] && auth.code.isEmpty,"OTP binds original email and clears code")
        check(account.snapshot?.account.id==user && paths.contains("/v1/auth/bootstrap") && vault.value?.userID==user,"provider sign-in must bootstrap backend before credential save")
        check(account.snapshot?.meteringAvailable==false,"managed sign-in does not enable unconfigured paid services")
        account.accountData.resume="unsaved draft"
        await auth.restore().value
        check(account.accountData.resume=="unsaved draft","same-user credential renewal preserves unsaved profile")
        await auth.logout()
        check(account.snapshot==nil && vault.value==nil && service.signouts==1 && paths.contains("/v1/auth/logout"),"logout revokes backend/provider and deletes saved credential")
        service.googleEnabled = false; browser.last = nil
        let beforeDisabled = service.exchanges
        await auth.google().value
        check(browser.last == nil && service.exchanges == beforeDisabled && account.snapshot == nil && auth.message == ManagedAuthError.googleNotConfigured.localizedDescription,
              "disabled Google stays in app with setup message and never opens browser")
        service.googleEnabled = true
        await auth.google().value
        check(account.snapshot != nil && service.exchanges==1,"Google callback exchanges PKCE then loads same account flow")
        await auth.closeApp()
        check(account.snapshot==nil && vault.value != nil,"quit clears account memory and retains restorable credential")
        vault.value=credential(expiry:Date().addingTimeInterval(-10))
        await auth.restore().value
        check(service.refreshes==1 && vault.value?.refreshToken=="rotated-refresh","restore rotates expired refresh credentials")
        await auth.logout()
        browser.invalidState=true;let oldExchanges=service.exchanges
        await auth.google().value
        check(service.exchanges==oldExchanges && vault.value==nil,"invalid OAuth state never reaches token exchange")
        browser.invalidState=false;vault.failSave=true
        await auth.google().value
        check(account.snapshot==nil && auth.message==ManagedAuthError.keychain.localizedDescription,"Keychain failure cannot leave account signed in")
        vault.failSave=false
        let delayed=MockManagedService();delayed.gate=true
        let interrupted=ManagedAuthController(configuration:configuration,service:delayed,vault:vault,browser:browser,account:account)
        interrupted.email="late@example.invalid";await interrupted.sendOTP().value
        interrupted.code="123456";let waiting=interrupted.verifyOTP();await delayed.wait()
        await interrupted.cancel()
        delayed.pending?.resume(returning:credential());delayed.pending=nil;await waiting.value
        check(account.snapshot==nil && vault.value==nil,"cancel blocks late provider credentials and backend restoration")
        let sends=delayed.otpEmails.count
        interrupted.email="late@example.invalid";await interrupted.sendOTP().value
        check(delayed.otpEmails.count==sends && interrupted.message==ManagedAuthError.cooldown.localizedDescription,"email resend cooldown prevents duplicate delivery")
        vault.value=credential(expiry:Date().addingTimeInterval(-5))
        let beforeRefresh=service.refreshes
        await auth.logout()
        check(service.refreshes==beforeRefresh+1 && vault.value==nil && account.snapshot==nil,"expired saved signout rotates only to revoke without restoring account")
        do {
            let local=try PreviewBackendClient(configuration:config)
            _ = try await local.load(credential().identity(project:configuration.namespace))
            check(false,"managed credentials cannot go through fixture mode")
        } catch {check(true,"managed credentials cannot go through fixture mode")}
        check(ManagedPKCE.challenge(for:"dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", "PKCE matches RFC 7636 S256 vector")
        var authPaths:[String]=[], authBodies:[[String:String]]=[]
        ManagedStubProtocol.handler={request in
            authPaths.append(request.url!.path + (request.url!.query.map { "?" + $0 } ?? ""))
            guard request.value(forHTTPHeaderField:"apikey")=="sb_publishable_fixture" else {throw ManagedAuthError.invalid}
            if let body=request.httpBody, let object=try? JSONSerialization.jsonObject(with:body) as? [String:String] {authBodies.append(object)}
            if request.url!.path.hasSuffix("/otp") || request.url!.path.hasSuffix("/logout") {return (200,Data("{}".utf8))}
            let object:[String:Any]=["access_token":"fixture.payload.signature","refresh_token":"transport-refresh","expires_in":3600,
                "token_type":"bearer","user":["id":user,"email":"user@example.invalid","email_confirmed_at":"2026-11-22T00:00:00Z"]]
            return (200,try JSONSerialization.data(withJSONObject:object))
        }
        let transport=SupabaseManagedAuth(configuration:configuration,transport:config)
        do {
            try await transport.sendOTP(email:"transport@example.invalid")
            let verified=try await transport.verifyOTP(email:"transport@example.invalid",code:"123456")
            _ = try await transport.exchange(code:"fixture-code",verifier:"fixture-verifier")
            _ = try await transport.refresh(verified)
            try await transport.signOut(verified)
            check(authPaths==["/auth/v1/otp","/auth/v1/verify","/auth/v1/token?grant_type=pkce","/auth/v1/token?grant_type=refresh_token","/auth/v1/logout?scope=local"],"provider REST transport uses expected endpoints and grant types")
            check(authBodies.contains(["email":"transport@example.invalid","token":"123456","type":"email"]) && authBodies.contains(["auth_code":"fixture-code","code_verifier":"fixture-verifier"]),"OTP and PKCE payloads use provider contract")
        } catch {check(false,"provider transport fixture")}
        ManagedStubProtocol.handler = { request in
            guard request.url?.path == "/auth/v1/settings", request.httpMethod == "GET", request.httpBody == nil,
                  URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "setup_check" })?.value?.isEmpty == false,
                  request.value(forHTTPHeaderField: "Cache-Control") == "no-cache, no-store",
                  request.value(forHTTPHeaderField: "Authorization") == nil,
                  request.value(forHTTPHeaderField: "apikey") == "sb_publishable_fixture" else { throw ManagedAuthError.invalid }
            return (200, Data("{\"external\":{\"google\":false}}".utf8))
        }
        do { try await transport.ensureGoogleEnabled(); check(false, "public provider check rejects disabled Google") }
        catch { check((error as? ManagedAuthError) == .googleNotConfigured, "public provider check rejects disabled Google") }
        ManagedStubProtocol.handler = { _ in (200, Data("{\"external\":{\"google\":true}}".utf8)) }
        do { try await transport.ensureGoogleEnabled(); check(true, "provider enabled after setup is accepted") }
        catch { check(false, "provider enabled after setup is accepted") }
        for response in ["{}", "{\"external\":{\"google\":\"true\"}}", "invalid JSON"] {
            ManagedStubProtocol.handler = { _ in (200, Data(response.utf8)) }
            do { try await transport.ensureGoogleEnabled(); check(false, "malformed settings never authorize browser launch") }
            catch { check(true, "malformed settings never authorize browser launch") }
        }
        ManagedStubProtocol.handler={_ in (400,Data("private-provider-secret".utf8))}
        do {try await transport.sendOTP(email:"error@example.invalid");check(false,"provider errors sanitized")}
        catch {check(!error.localizedDescription.contains("private-provider-secret"),"provider errors sanitized")}
        ManagedStubProtocol.handler=nil
        print("Managed auth: \(total-failures)/\(total) checks passed")
        return failures==0 ? 0:1
    }
}
