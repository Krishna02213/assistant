import Foundation

@MainActor
private final class TestAudioService: PreviewAudioService {
    var statusCalls = 0
    var calls: [(PreviewAudioChannel, Int, Int)] = []
    var next: [PreviewAudioChannel: Int] = [.me: 7, .them: 9]
    var busy = false, fail = false, gate = false
    var pending: [PreviewAudioChannel: CheckedContinuation<PreviewAudioTranscript, Error>] = [:]
    var observer: CheckedContinuation<Void, Never>?
    func audioStatus(_ persona: PreviewPersona, session: PreviewMeterSession) async throws -> PreviewAudioStatus {
        statusCalls += 1
        return PreviewAudioStatus(simulated: true, format: "pcm_s16le_16000_mono", channels:
            PreviewAudioChannel.allCases.map { .init(channel: $0, next_sequence: next[$0]!, running: busy) })
    }
    func sendAudio(_ persona: PreviewPersona, session: PreviewMeterSession, channel: PreviewAudioChannel,
                   sequence: Int, pcm: Data, key: String) async throws -> PreviewAudioTranscript {
        calls.append((channel, sequence, pcm.count)); next[channel] = sequence + 1
        if fail { throw NSError(domain: "private-provider-secret", code: 1) }
        if gate {
            return try await withCheckedThrowingContinuation { value in
                pending[channel] = value
                if pending.count == 2 { observer?.resume(); observer = nil }
            }
        }
        return AudioPreviewTests.transcript(channel, sequence)
    }
    func waitForPair() async { if pending.count < 2 { await withCheckedContinuation { observer = $0 } } }
    func finishPair() {
        for (channel, continuation) in pending { continuation.resume(returning: AudioPreviewTests.transcript(channel, next[channel]! - 1)) }
        pending = [:]
    }
}

@MainActor
enum AudioPreviewTests {
    static func transcript(_ channel: PreviewAudioChannel, _ sequence: Int, text: String = "Simulated transcript") -> PreviewAudioTranscript {
        PreviewAudioTranscript(request_id: UUID().uuidString, channel: channel, sequence: sequence, text: text,
            final: true, simulated: true, format: "pcm_s16le_16000_mono", billing: "active_session_time")
    }
    static func run() async -> Int32 {
        var total = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            total += 1; if !value { failures += 1; print("FAIL: \(name)") }
        }
        var queue = PreviewAudioQueue()
        do {
            for channel in PreviewAudioChannel.allCases {
                try queue.append(Data(repeating: 1, count: 32_000), channel: channel)
                try queue.append(Data(repeating: 2, count: 32_000), channel: channel)
            }
            check(queue.count == 4 && queue.bytes == 128_000, "queue bounds both channels to four frames/128 KB")
            do { try queue.append(Data(count: 2), channel: .me); check(false, "full queue rejects more input") }
            catch { check(true, "full queue rejects more input") }
            check(queue.pop(.me)?.first == 1 && queue.pop(.me)?.first == 2, "channel frames preserve FIFO order")
            queue.clear(); check(queue.bytes == 0 && queue.count == 0, "queue clear discards pending PCM")
            for size in [0, 3, 32_002] {
                do { try queue.append(Data(count: size), channel: .them); check(false, "invalid frame rejected") }
                catch { check(true, "invalid frame rejected") }
            }
        } catch { check(false, "bounded queue fixture") }
        let service = TestAudioService(), model = PreviewAudioModel(service: nil)
        let context = (PreviewPersona.alice, MeterPreviewTests.fixture(.active).session)
        await model.sendSilencePair { context }.value
        check(model.message != nil && model.transcripts.isEmpty, "unavailable service does not send")
        let audio = PreviewAudioModel(service: service)
        await audio.sendSilencePair { nil }.value
        check(service.statusCalls == 0 && service.calls.isEmpty, "inactive gate precedes recovery and PCM")
        await audio.sendSilencePair { context }.value
        check(service.calls.count == 2 && Set(service.calls.map { $0.0 }) == Set(PreviewAudioChannel.allCases), "both channels sent")
        check(service.calls.allSatisfy { $0.2 == 3200 } && audio.transcripts.count == 2, "exact 100 ms silence frames and normalized transcript pair")
        check(service.calls.contains { $0.0 == .me && $0.1 == 7 } && service.calls.contains { $0.0 == .them && $0.1 == 9 }, "recovered sequence counters drive send")
        await audio.sendSilencePair { context }.value
        check(service.statusCalls == 2 && audio.transcripts.count == 4, "each explicit pair recovers instead of blind retry")
        service.busy = true
        let beforeBusy = service.calls.count
        await audio.sendSilencePair { context }.value
        check(service.calls.count == beforeBusy && audio.message == PreviewAudioError.busy.localizedDescription, "busy channel blocks both new frames")
        service.busy = false; service.fail = true
        await audio.sendSilencePair { context }.value
        check(audio.transcripts.count == 4 && !(audio.message ?? "").contains("private-provider-secret"), "failed pair leaves no partial output or secret")
        service.fail = false
        for _ in 0..<10 { await audio.sendSilencePair { context }.value }
        check(audio.transcripts.count == 20, "memory transcript history capped at twenty")

        let delayed = TestAudioService(); delayed.gate = true
        let interrupted = PreviewAudioModel(service: delayed)
        let pending = interrupted.sendSilencePair { context }
        await delayed.waitForPair()
        await interrupted.sendSilencePair { context }.value
        check(delayed.calls.count == 2, "running pair prevents overlapping queue producers")
        interrupted.stop(clear: true)
        delayed.finishPair(); await pending.value
        check(interrupted.transcripts.isEmpty && interrupted.message == nil && !interrupted.isRunning,
              "logout blocks late transcripts and clears state")
        let queuedCount = delayed.statusCalls
        let queued = interrupted.sendSilencePair { context }
        interrupted.stop(clear: true); await queued.value
        check(delayed.statusCalls == queuedCount, "logout invalidates queued fixture before dispatch")

        do { _ = try transcript(.me, 0, text: "").validated(channel: .me, sequence: 0); check(true, "silence accepts an empty transcript") }
        catch { check(false, "silence accepts an empty transcript") }
        do { _ = try transcript(.me, 0).validated(channel: .them, sequence: 0); check(false, "wrong-channel response rejected") }
        catch { check(true, "wrong-channel response rejected") }
        do { _ = try transcript(.me, 0).validated(channel: .me, sequence: 1); check(false, "wrong sequence rejected") }
        catch { check(true, "wrong sequence rejected") }
        do { _ = try transcript(.me, 0, text: String(repeating: "x", count: 2001)).validated(channel: .me, sequence: 0); check(false, "oversized transcript rejected") }
        catch { check(true, "oversized transcript rejected") }
        let invalid = PreviewAudioStatus(simulated: true, format: "pcm_s16le_16000_mono", channels:
            [.init(channel: .me, next_sequence: 0, running: false), .init(channel: .me, next_sequence: 1, running: false)])
        do { _ = try invalid.validated(); check(false, "duplicate status channels rejected") }
        catch { check(true, "duplicate status channels rejected") }
        print("Native audio: \(total - failures)/\(total) checks passed")
        return failures == 0 ? 0 : 1
    }

    static func smoke() async -> Int32 {
        let client: PreviewBackendClient
        do { client = try PreviewBackendClient(endpoint: ProcessInfo.processInfo.environment["ASSISTANT_PREVIEW_BACKEND_URL"] ?? "http://127.0.0.1:8787") }
        catch { print("FAIL: native audio local URL"); return 1 }
        let model = AccountPreviewModel(service: client)
        var result: Int32 = 0
        do {
            await model.signIn(.alice)
            guard model.snapshot?.meteringAvailable == true else { throw PreviewAudioError.inactive }
            if model.meter.snapshot?.session.state.isOpen == true { await model.meter.act(.stop) }
            await model.meter.start()
            for _ in 0..<2 { await model.audio.sendSilencePair { model.meter.activeAnswerContext }.value }
            guard model.audio.transcripts.count == 4 else { throw PreviewAudioError.invalid }
            await model.meter.act(.pause)
            await model.audio.sendSilencePair { model.meter.activeAnswerContext }.value
            guard model.audio.transcripts.count == 4 else { throw PreviewAudioError.invalid }
            await model.meter.act(.resume)
            await model.audio.sendSilencePair { model.meter.activeAnswerContext }.value
            guard model.audio.transcripts.count == 6 else { throw PreviewAudioError.invalid }
            await model.meter.act(.stop)
            await model.logout()
            guard model.audio.transcripts.isEmpty else { throw PreviewAudioError.invalid }
            print("Native audio smoke passed: dual silence frames, recovered sequences, pause gate, resume and logout; no capture/provider calls.")
        } catch { print("FAIL: native audio smoke: \(model.audio.message ?? model.meter.message ?? "invalid fixture result")"); result = 1 }
        await model.logout()
        return result
    }
}
