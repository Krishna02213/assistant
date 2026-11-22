import AVFoundation
import Foundation

@MainActor
private final class MockCaptureSource: CaptureCheckSource {
    enum Mode { case ready, denied, failed, oneChannel, permissionGate }
    var mode: Mode = .ready
    var permissionCalls = 0, starts = 0, stops = 0
    var permission: CheckedContinuation<Void, Never>?
    var permissionObserver: CheckedContinuation<Void, Never>?
    var box: (any CapturePCMReceiver)?
    func requestPermissions() async throws {
        permissionCalls += 1
        if mode == .denied { throw CaptureCheckError.permission }
        if mode == .permissionGate {
            await withCheckedContinuation { permission = $0; permissionObserver?.resume(); permissionObserver = nil }
        }
    }
    func start(mailbox: any CapturePCMReceiver) async throws {
        starts += 1; box = mailbox
        if mode == .failed { throw NSError(domain: "private-capture-error", code: 1) }
        mailbox.append(Data(repeating: 1, count: 64_000), channel: .me)
        if mode != .oneChannel { mailbox.append(Data(repeating: 2, count: 64_000), channel: .them) }
    }
    func stop() { stops += 1 }
    func waitForPermission() async { if permission == nil { await withCheckedContinuation { permissionObserver = $0 } } }
}

@MainActor
private final class CaptureServices: PreviewMeterService, PreviewAudioService {
    var value: PreviewMeterSnapshot?
    var actions: [PreviewMeterAction] = []
    var prepares = 0, sends = 0
    var receivedSizes: [Int] = []
    var readinessAtActivation = false
    var ready: () -> Bool = { true }
    func currentMeter(_ persona: PreviewPersona) async throws -> PreviewMeterSnapshot? { value }
    func prepareMeter(_ persona: PreviewPersona, key: String) async throws -> PreviewMeterSnapshot {
        prepares += 1; value = MeterPreviewTests.fixture(.preparing); return value!
    }
    func commandMeter(_ persona: PreviewPersona, id: String, action: PreviewMeterAction, key: String, version: Int?) async throws -> PreviewMeterSnapshot {
        actions.append(action)
        if action == .activate { readinessAtActivation = ready() }
        let state: PreviewMeterState = action == .stop ? .stopped : action == .pause ? .paused : .active
        value = MeterPreviewTests.fixture(state, version: (value?.session.command_version ?? 0) + 1)
        return value!
    }
    func audioStatus(_ persona: PreviewPersona, session: PreviewMeterSession) async throws -> PreviewAudioStatus {
        PreviewAudioStatus(simulated: true, format: "pcm_s16le_16000_mono", channels:
            [.init(channel: .me, next_sequence: 0, running: false), .init(channel: .them, next_sequence: 0, running: false)])
    }
    func sendAudio(_ persona: PreviewPersona, session: PreviewMeterSession, channel: PreviewAudioChannel, sequence: Int, pcm: Data, key: String) async throws -> PreviewAudioTranscript {
        sends += 1; receivedSizes.append(pcm.count)
        return AudioPreviewTests.transcript(channel, sequence)
    }
}

@MainActor
enum CaptureCheckTests {
    static func run() async -> Int32 {
        var total = 0, failures = 0
        func check(_ value: Bool, _ name: String) { total += 1; if !value { failures += 1; print("FAIL: \(name)") } }
        let mailbox = CaptureCheckMailbox()
        mailbox.append(Data(count: 100_000), channel: .me); mailbox.append(Data(count: 100_000), channel: .them)
        check(mailbox.byteCount == 64_000, "capture mailbox retains at most one second/channel")
        do {
            let pair = try mailbox.takeIfReady()
            check(pair?[.me]?.count == 32_000 && pair?[.them]?.count == 32_000 && mailbox.byteCount == 0, "mailbox drains exactly one PCM pair")
        } catch { check(false, "mailbox drains exactly one PCM pair") }
        mailbox.append(Data(count: 320), channel: .me)
        check(mailbox.byteCount == 0, "closed mailbox discards late audio")
        let partial = CaptureCheckMailbox(); partial.append(Data(count: 32000), channel: .me)
        do { check(try partial.takeIfReady() == nil, "one channel is not dual readiness") } catch { check(false, "one channel is not dual readiness") }
        partial.clear(); check(partial.byteCount == 0, "cancellation clears raw PCM")
        for rate in [44_100.0, 48_000.0] {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
            let frames = AVAudioFrameCount(rate / 10)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
            buffer.frameLength = frames
            for channel in 0..<2 { for index in 0..<Int(frames) { buffer.floatChannelData![channel][index] = 0.1 } }
            let converter = AVAudioConverter(from: format, to: targetFormat)!
            converter.downmix = true
            // Resamplers retain filter state: the first packet is shorter. Check
            // sustained generated input rather than assuming zero priming latency.
            var bytes = 0
            for _ in 0..<5 { bytes += convertToTarget(buffer, with: converter)?.count ?? 0 }
            check((14_000...16_500).contains(bytes) && bytes % 2 == 0, "generated stereo \(Int(rate)) Hz converts to 16 kHz mono PCM")
        }
        func make(_ source: MockCaptureSource) async -> (CaptureCheckModel, CaptureServices, PreviewMeterModel) {
            let service = CaptureServices()
            let meter = PreviewMeterModel(service: service, automaticHeartbeat: false)
            await meter.attach(.alice, enabled: true)
            let model = CaptureCheckModel(meter: meter, service: service, readinessTimeout: .milliseconds(70), factory: { source })
            service.ready = { source.stops > 0 && source.box?.byteCount == 0 }
            meter.onInactive = { [weak model] in model?.meterBecameInactive() }
            return (model, service, meter)
        }
        let source = MockCaptureSource(); let (model, service, meter) = await make(source)
        await model.start().value
        check(source.permissionCalls == 1 && source.starts == 1, "explicit check requests permissions then starts sources")
        check(service.readinessAtActivation && service.actions.first == .activate, "activate only after both full samples and hardware stop")
        check(service.sends == 2 && service.receivedSizes == [32000, 32000], "relay gets exactly one second per source")
        check(model.transcripts.count == 2 && meter.snapshot?.session.state == .stopped && !model.isRunning, "successful check auto-stops session")
        check(source.stops > 0 && source.box?.byteCount == 0, "successful check releases devices and mailbox")
        model.cancel(clear: true); check(model.transcripts.isEmpty && model.message == nil, "signout clears capture result memory")
        for mode in [MockCaptureSource.Mode.denied, .failed, .oneChannel] {
            let source = MockCaptureSource(); source.mode = mode
            let (model, service, _) = await make(source)
            await model.start().value
            check(!service.actions.contains(.activate) && service.sends == 0, "permission/setup/readiness failure never activates billing or relay")
            check(source.stops > 0 && !model.isRunning && model.message != nil, "failed check closes sources")
            if mode == .denied { check(service.prepares == 0 && source.starts == 0, "permission denied before any reservation or capture") }
            if mode == .failed { check(!(model.message ?? "").contains("private-capture-error"), "capture errors sanitized") }
        }
        let gated = MockCaptureSource(); gated.mode = .permissionGate
        let (cancelled, cancelledService, _) = await make(gated)
        let waiting = cancelled.start(); await gated.waitForPermission()
        cancelled.cancel(clear: true); gated.permission?.resume(); gated.permission = nil; await waiting.value
        check(gated.starts == 0 && cancelledService.prepares == 0 && cancelled.message == nil, "logout during permission wait cannot start capture")
        let queued = cancelled.start(); cancelled.cancel(clear: true); await queued.value
        check(cancelledService.sends == 0, "queued capture invalidated before dispatch")
        print("Capture check: \(total - failures)/\(total) checks passed")
        return failures == 0 ? 0 : 1
    }
    static func smoke() async -> Int32 {
        let client: PreviewBackendClient
        do { client = try PreviewBackendClient(endpoint: ProcessInfo.processInfo.environment["ASSISTANT_PREVIEW_BACKEND_URL"] ?? "http://127.0.0.1:8787") }
        catch { print("FAIL: capture fixture local URL"); return 1 }
        let meter = PreviewMeterModel(service: client, automaticHeartbeat: false)
        var result: Int32 = 0
        do {
            guard try await client.load(.alice).meteringAvailable else { throw CaptureCheckError.unavailable }
            await meter.attach(.alice, enabled: true)
            if meter.snapshot?.session.state.isOpen == true { await meter.act(.stop) }
            let source = MockCaptureSource(); source.mode = .oneChannel
            let failure = CaptureCheckModel(meter: meter, service: client, readinessTimeout: .milliseconds(80), factory: { source })
            meter.onInactive = { [weak failure] in failure?.meterBecameInactive() }
            await failure.start().value
            guard meter.snapshot?.session.state == .stopped, meter.snapshot?.session.charged_seconds == 0,
                  failure.transcripts.isEmpty else { throw CaptureCheckError.unavailable }
            let ready = MockCaptureSource()
            let success = CaptureCheckModel(meter: meter, service: client, factory: { ready })
            meter.onInactive = { [weak success] in success?.meterBecameInactive() }
            await success.start().value
            guard success.transcripts.count == 2, meter.snapshot?.session.state == .stopped else { throw CaptureCheckError.unavailable }
            print("Capture fixture HTTP smoke passed: failed readiness charged zero, ready dual samples relayed and stopped. Mock sources only; no permissions/devices/provider calls.")
        } catch { print("FAIL: capture fixture HTTP smoke; check local meter/relay setup."); result = 1 }
        _ = await meter.detach()
        return result
    }

}
