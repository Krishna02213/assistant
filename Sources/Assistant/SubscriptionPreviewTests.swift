import Foundation

@MainActor
private final class SubscriptionFixtureService: PreviewSubscriptionService {
    var value = SubscriptionPreviewTests.fixture()
    var keys: [String] = []
    var actions: [String] = []
    var fail = false, gate = false
    var pending: CheckedContinuation<PreviewSubscription,Error>?
    var observer: CheckedContinuation<Void,Never>?
    func subscription(_ persona: PreviewPersona) async throws -> PreviewSubscription { value }
    func createSubscription(_ persona: PreviewPersona, key: String) async throws -> PreviewSubscription {
        keys.append(key)
        if gate { return try await withCheckedThrowingContinuation { pending = $0; observer?.resume(); observer = nil } }
        if fail { throw NSError(domain:"private-provider-secret",code:1) }
        value = SubscriptionPreviewTests.fixture(state:"checkout_open")
        return value
    }
    func wait() async { if pending == nil { await withCheckedContinuation { observer = $0 } } }
    func manageSubscription(_ persona: PreviewPersona, action: String) async throws -> PreviewSubscription {
        actions.append(action)
        value.management = .init(available:true,refund_available:true,provider_status:"cancelled",cancel_state:"confirmed",invoices:[])
        return value
    }
}
@MainActor
enum SubscriptionPreviewTests {
    static func fixture(state: String? = nil, test: Bool = true, url: String = "https://rzp.io/rzp/fixture") -> PreviewSubscription {
        PreviewSubscription(test_mode:test,plan:.init(plan_id:"plan_fixture",amount:12345,currency:"INR",included_seconds:600,
            total_count:12,interval:"monthly",rollover:"accumulate"),checkout:state.map{.init(id:"11111111-1111-4111-8111-111111111111",state:$0,url:url)})
    }
    static func run() async -> Int32 {
        var total = 0, failures = 0
        func check(_ value: Bool, _ name: String) { total += 1; if !value { failures += 1; print("FAIL: \(name)") } }
        do {
            let persona = try PreviewPersona(managedID:"11111111-1111-4111-8111-111111111111",token:"fixture.payload.signature",project:"fixture.supabase.co")
            let service = SubscriptionFixtureService(), model = PreviewSubscriptionModel(service:nil)
            await model.attach(persona,enabled:true)
            check(model.snapshot == nil, "missing subscription service cannot expose checkout")
            let connected = PreviewSubscriptionModel(service:service)
            await connected.attach(.alice,enabled:true)
            check(connected.snapshot == nil, "sample identities cannot attach purchase controls")
            await connected.attach(persona,enabled:false)
            check(connected.snapshot == nil, "backend capability is required for purchase controls")
            await connected.attach(persona,enabled:true)
            check(connected.snapshot?.plan.included_seconds == 600, "single configured plan loads before checkout")
            check(connected.snapshot?.plan.formattedPrice.contains("123.45") == true, "test price displays the correct minor-unit amount")
            service.fail = true
            check(await connected.checkout() == nil && connected.message?.contains("private-provider-secret") == false, "uncertain checkout failures show safe recovery guidance")
            service.fail = false
            let url = await connected.checkout()
            check(url?.host == "rzp.io" && service.keys.count == 2 && service.keys[0] == service.keys[1], "explicit retry retains its checkout key")
            _ = await connected.checkout()
            check(service.keys.count == 2, "existing checkout reuses its validated link without creating another subscription")
            service.value = fixture(state:"credited")
            await connected.refresh()
            check(await connected.checkout() == nil && service.keys.count == 2, "credited checkout does not start a second subscription")
            service.value = fixture(state:"creating")
            await connected.refresh()
            check(await connected.checkout() == nil && connected.message != nil && service.keys.count == 2, "uncertain creation requires recovery instead of another purchase")
            service.value = fixture(state:"checkout_open")
            service.value.management = .init(available:true,refund_available:true,provider_status:"active",cancel_state:"none",invoices:[])
            await connected.refresh()
            await connected.manage("cancel")
            check(service.actions == ["cancel"] && connected.snapshot?.management?.cancel_state == "confirmed", "explicit cancellation updates the native payment state")
            check(await connected.checkout() == nil, "cancelled subscription cannot reopen checkout")
            connected.detach()
            service.value = fixture(); service.gate = true
            await connected.attach(persona,enabled:true)
            let late = Task { await connected.checkout() }; await service.wait()
            connected.detach()
            service.pending?.resume(returning:fixture(state:"checkout_open")); service.pending = nil
            check(await late.value == nil && connected.snapshot == nil && !connected.isBusy, "logout suppresses a late checkout link")
            for value in [fixture(test:false),fixture(state:"unexpected"),fixture(state:"checkout_open",url:"https://evil.example/rzp/fixture")] {
                do { _ = try value.validated(); check(false,"invalid subscription mode/state/link rejected") }
                catch { check(true,"invalid subscription mode/state/link rejected") }
            }
            for value in ["http://rzp.io/rzp/x","https://rzp.io.evil/rzp/x","https://u:p@rzp.io/rzp/x","https://rzp.io/rzp/x?redirect=evil"] {
                do { _ = try PreviewSubscription.url(value); check(false,"untrusted checkout destination rejected") }
                catch { check(true,"untrusted checkout destination rejected") }
            }
        } catch { check(false,"subscription model fixtures") }
        print("Native subscriptions: \(total - failures)/\(total) checks passed")
        return failures == 0 ? 0 : 1
    }
    static func smoke() async -> Int32 {
        let env = ProcessInfo.processInfo.environment
        guard env["ASSISTANT_MANAGED_FIXTURE"] == "true", let token = env["ASSISTANT_MANAGED_FIXTURE_TOKEN"],
              let endpoint = env["ASSISTANT_PREVIEW_BACKEND_URL"] else { return 1 }
        do {
            let persona = try PreviewPersona(managedID:"11111111-1111-4111-8111-111111111111",token:token,project:"assistantfixture.supabase.co")
            let client = try PreviewBackendClient(endpoint:endpoint,managed:true)
            let account = try await client.load(persona)
            guard account.subscriptionCheckout && !account.managedAI else { throw PreviewSubscriptionError.invalid }
            let model = PreviewSubscriptionModel(service:client)
            await model.attach(persona,enabled:account.subscriptionCheckout)
            guard let url = await model.checkout(), url.host == "rzp.io" else { throw PreviewSubscriptionError.invalid }
            let same = try await client.createSubscription(persona,key:"subscription-checkout")
            guard same.checkout?.url == url.absoluteString, same.plan.included_seconds == 600 else { throw PreviewSubscriptionError.invalid }
            let balance = try await client.load(persona)
            guard balance.wallet.available_seconds == 0 else { throw PreviewSubscriptionError.invalid }
            await model.manage("recover")
            guard model.snapshot?.management?.provider_status == "active" else { throw PreviewSubscriptionError.invalid }
            await model.manage("cancel")
            guard model.snapshot?.management?.cancel_state == "confirmed", await model.checkout() == nil else { throw PreviewSubscriptionError.invalid }
            model.detach()
            print("Native subscription HTTP smoke passed: signed capability, configured price, validated checkout URL, stable creation, recovery and cancellation; no browser, provider or charge.")
            return 0
        } catch { print("FAIL: native subscription HTTP fixture journey"); return 1 }
    }
}
