import Foundation

@MainActor
private final class TestMeterService: PreviewMeterService {
    var value: PreviewMeterSnapshot?
    var failNext = false
    var delayHeartbeat = false
    var versions: [Int?] = []
    var actions: [PreviewMeterAction] = []
    private var pending: CheckedContinuation<PreviewMeterSnapshot, Error>?
    private var observer: CheckedContinuation<Void, Never>?
    private var delayedValue: PreviewMeterSnapshot?

    func currentMeter(_ persona: PreviewPersona) async throws -> PreviewMeterSnapshot? {
        if failNext { failNext = false; throw PreviewAccountError.unavailable }
        return value
    }
    func prepareMeter(_ persona: PreviewPersona, key: String) async throws -> PreviewMeterSnapshot {
        value = MeterPreviewTests.fixture(.preparing)
        return value!
    }
    func commandMeter(_ persona: PreviewPersona, id: String, action: PreviewMeterAction,
                      key: String, version: Int?) async throws -> PreviewMeterSnapshot {
        actions.append(action); versions.append(version)
        if failNext { failNext = false; throw PreviewAccountError.unavailable }
        let state: PreviewMeterState
        switch action {
        case .activate, .resume, .heartbeat: state = .active
        case .pause: state = .paused
        case .stop: state = .stopped
        }
        let result = MeterPreviewTests.fixture(state, version: (value?.session.command_version ?? 0) + 1)
        if action == .heartbeat && delayHeartbeat {
            delayedValue = result
            return try await withCheckedThrowingContinuation { pending = $0; observer?.resume(); observer = nil }
        }
        value = result
        return result
    }
    func waitForHeartbeat() async {
        if pending != nil { return }
        await withCheckedContinuation { observer = $0 }
    }
    func finishHeartbeat() { pending?.resume(returning: delayedValue!); pending = nil }
}

@MainActor
enum MeterPreviewTests {
    static func fixture(_ state: PreviewMeterState, version: Int = 0) -> PreviewMeterSnapshot {
        let leased = state == .active || state == .preparing
        let reserved = leased ? 15 : 0
        return PreviewMeterSnapshot(session: PreviewMeterSession(id: "11111111-1111-4111-8111-111111111111",
            user_id: "alice", state: state, active_ms: state == .preparing ? 0 : 1250,
            charged_seconds: 1, reserved_seconds: reserved, last_metered_ms: state == .active ? 1_000_000 : nil,
            lease_expires_ms: leased ? 1_015_000 : nil, command_version: version),
            wallet: PreviewMeterWallet(available_seconds: 44, reserved_seconds: reserved),
            server_time_ms: 1_000_000, simulated_services: true)
    }

    static func run() async -> Int32 {
        var total = 0
        var failures = 0
        func check(_ value: Bool, _ name: String) {
            total += 1
            if !value { failures += 1; print("FAIL: \(name)") }
        }
        let service = TestMeterService()
        let model = PreviewMeterModel(service: service, automaticHeartbeat: false)
        await model.attach(.alice, enabled: true)
        check(model.isEnabled && model.snapshot == nil, "empty meter recovery")
        await model.start()
        check(model.snapshot?.session.state == .active, "start prepares then activates")
        check(service.versions.last! == 0, "activation sends expected version")
        check(model.estimatedActiveMilliseconds(uptime: .greatestFiniteMagnitude) <= 16_250,
              "display elapsed is capped at lease deadline")
        check(model.remainingSeconds(uptime: .greatestFiniteMagnitude)! >= 0, "display balance never negative")
        check(model.remainingSeconds(uptime: .greatestFiniteMagnitude) == 44, "display preserves fractional remaining second")
        await model.act(.pause)
        check(model.snapshot?.session.state == .paused, "pause state")
        check(service.versions.last! == 1, "pause sends latest version")
        await model.act(.resume)
        check(model.snapshot?.session.state == .active, "resume state")
        service.failNext = true
        await model.act(.heartbeat)
        check(model.needsRecovery && model.message != nil, "uncertain network outcome requires recovery")
        let calls = service.actions.count
        await model.act(.resume)
        check(service.actions.count == calls, "uncertain session does not resume blindly")
        await model.recover()
        check(model.snapshot?.session.state == .paused && !model.needsRecovery, "recovery pauses a running session")
        await model.act(.stop)
        check(model.snapshot?.session.state == .stopped && service.versions.last! == nil, "safety stop is unversioned")
        _ = await model.detach()
        check(model.snapshot == nil && !model.isEnabled, "detach clears local session")

        let startup = TestMeterService(); startup.value = fixture(.preparing)
        let startupModel = PreviewMeterModel(service: startup, automaticHeartbeat: false)
        await startupModel.attach(.alice, enabled: true)
        check(startupModel.snapshot?.session.state == .stopped, "orphaned preparation is cancelled on recovery")
        _ = await startupModel.detach()

        let delayed = TestMeterService()
        let delayedModel = PreviewMeterModel(service: delayed, automaticHeartbeat: false)
        await delayedModel.attach(.alice, enabled: true)
        await delayedModel.start()
        delayed.delayHeartbeat = true
        let old = Task { await delayedModel.act(.heartbeat) }
        await delayed.waitForHeartbeat()
        _ = await delayedModel.detach()
        delayed.finishHeartbeat()
        await old.value
        check(delayedModel.snapshot == nil && !delayedModel.isEnabled, "late heartbeat cannot restore a signed-out meter")

        let hidden = TestMeterService()
        let hiddenModel = PreviewMeterModel(service: hidden, automaticHeartbeat: false)
        await hiddenModel.attach(.alice, enabled: true)
        await hiddenModel.start()
        hidden.delayHeartbeat = true
        let renewal = Task { await hiddenModel.act(.heartbeat) }
        await hidden.waitForHeartbeat()
        await hiddenModel.suspend()
        check(hiddenModel.snapshot?.session.state == .paused && !hiddenModel.isBusy, "hide interrupts pending renewal and pauses")
        hidden.finishHeartbeat()
        await renewal.value
        check(hiddenModel.snapshot?.session.state == .paused, "late renewal cannot undo hide pause")
        await hiddenModel.act(.resume)
        hidden.failNext = true
        await hiddenModel.suspend()
        check(hiddenModel.needsRecovery && hiddenModel.activeAnswerContext == nil,
              "failed hide pause blocks work until recovery")
        _ = await hiddenModel.detach()

        do { _ = try fixture(.active).validated(for: .bob); check(false, "reject other account meter") }
        catch { check(true, "reject other account meter") }
        do { _ = try fixture(.active).validated(for: .alice); check(true, "accept bounded local meter") }
        catch { check(false, "accept bounded local meter") }
        print("Meter preview: \(total - failures)/\(total) checks passed")
        return failures == 0 ? 0 : 1
    }

    static func smoke() async -> Int32 {
        let client: PreviewBackendClient
        do { client = try PreviewBackendClient(endpoint: ProcessInfo.processInfo.environment["ASSISTANT_PREVIEW_BACKEND_URL"] ?? "http://127.0.0.1:8787") }
        catch { print("FAIL: local meter URL"); return 1 }
        let model = PreviewMeterModel(service: client)
        let recovered = PreviewMeterModel(service: client, automaticHeartbeat: false)
        var code: Int32 = 0
        do {
            let account = try await client.load(.alice)
            guard account.meteringAvailable else { throw PreviewAccountError.response }
            await model.attach(.alice, enabled: true)
            if model.snapshot?.session.state.isOpen == true { await model.act(.stop) }
            await model.start()
            guard model.snapshot?.session.state == .active else { throw PreviewAccountError.response }
            try await Task.sleep(for: .seconds(5))
            guard (model.snapshot?.session.command_version ?? 0) >= 2 else { throw PreviewAccountError.response }
            await model.act(.pause)
            guard model.snapshot?.session.state == .paused else { throw PreviewAccountError.response }
            await recovered.attach(.alice, enabled: true)
            guard recovered.snapshot?.session.state == .paused else { throw PreviewAccountError.response }
            await recovered.act(.resume)
            try await Task.sleep(for: .milliseconds(100))
            await recovered.act(.stop)
            guard let value = recovered.snapshot, value.session.state == .stopped,
                  value.wallet.reserved_seconds == 0, value.session.charged_seconds > 0 else { throw PreviewAccountError.response }
            print("Native meter smoke passed: start, heartbeat, pause, recover, resume, stop; \(value.session.charged_seconds)s of test time.")
        } catch { print("FAIL: native meter smoke; run migrated/seeded local-ledger mode"); code = 1 }
        _ = await model.detach()
        _ = await recovered.detach()
        return code
    }
}
