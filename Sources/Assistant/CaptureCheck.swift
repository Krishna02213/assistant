import AVFoundation
import Combine
import Foundation
import ScreenCaptureKit

enum CaptureCheckError: LocalizedError {
    case permission, unavailable, timeout, busy
    var errorDescription: String? {
        switch self {
        case .permission: return "Microphone and Screen & System Audio Recording access are required. Grant access in System Settings, then retry explicitly."
        case .unavailable: return "The capture check failed. Capture stopped and session cleanup was attempted."
        case .timeout: return "Both audio sources did not become ready in time. Play call audio and retry. No active time was started."
        case .busy: return "Stop the current session before starting a capture check."
        }
    }
}

// Audio callback threads only append into a fixed-size mailbox. No per-packet Tasks.
final class CaptureCheckMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [PreviewAudioChannel: Data] = [:]
    private var closed = false
    private var failed = false
    func append(_ data: Data, channel: PreviewAudioChannel) {
        lock.lock(); defer { lock.unlock() }
        guard !closed, !failed else { return }
        guard data.count % 2 == 0 else { failed = true; return }
        let remaining = 32_000 - (frames[channel]?.count ?? 0)
        guard remaining > 0 else { return }
        frames[channel, default: Data()].append(data.prefix(remaining))
    }
    func fail() { lock.lock(); failed = true; lock.unlock() }
    func takeIfReady() throws -> [PreviewAudioChannel: Data]? {
        lock.lock(); defer { lock.unlock() }
        guard !closed, !failed else { throw CaptureCheckError.unavailable }
        guard PreviewAudioChannel.allCases.allSatisfy({ frames[$0]?.count == 32_000 }) else { return nil }
        closed = true
        let result = frames; frames = [:]
        return result
    }
    func clear() { lock.lock(); closed = true; frames = [:]; lock.unlock() }
    var byteCount: Int { lock.lock(); defer { lock.unlock() }; return frames.values.reduce(0) { $0 + $1.count } }
}

@MainActor
protocol CaptureCheckSource: AnyObject {
    func requestPermissions() async throws
    func start(mailbox: CaptureCheckMailbox) async throws
    func finish() async throws
    func stop()
}

extension CaptureCheckSource { func finish() async throws { stop() } }

@MainActor
final class NativeCaptureCheckSource: CaptureCheckSource {
    private var mic: MicCapture?
    private var stream: SCStream?
    private var receiver: CaptureCheckOutput?
    private var generation = 0
    func requestPermissions() async throws {
        guard await MicCapture.requestPermission() else { throw CaptureCheckError.permission }
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        guard CGPreflightScreenCaptureAccess() else { throw CaptureCheckError.permission }
    }
    func start(mailbox: CaptureCheckMailbox) async throws {
        stop()
        let current = generation
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            guard current == generation, let display = content.displays.first else { throw CaptureCheckError.unavailable }
            let input = MicCapture(); mic = input
            try input.start { data, _ in mailbox.append(data, channel: .me) }
            let config = SCStreamConfiguration()
            config.capturesAudio = true; config.excludesCurrentProcessAudio = true
            config.sampleRate = 16_000; config.channelCount = 1
            config.width = 2; config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            let output = CaptureCheckOutput(mailbox: mailbox)
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let value = SCStream(filter: filter, configuration: config, delegate: output)
            try value.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
            receiver = output; stream = value
            try await value.startCapture()
            guard current == generation, !Task.isCancelled else { try? await value.stopCapture(); throw CancellationError() }
        } catch { if current == generation { stop() }; throw error }
    }
    private func release() -> (SCStream?, CaptureCheckOutput?) {
        generation += 1
        mic?.stop(); mic = nil
        let old = stream, output = receiver
        stream = nil; receiver = nil
        return (old, output)
    }
    func finish() async throws {
        let (old, output) = release()
        try await old?.stopCapture()
        withExtendedLifetime(output) {}
    }
    func stop() {
        let (old, output) = release()
        Task { try? await old?.stopCapture(); withExtendedLifetime(output) {} }
    }
}

private final class CaptureCheckOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "assistant.preview.capture-check")
    private let mailbox: CaptureCheckMailbox
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    init(mailbox: CaptureCheckMailbox) { self.mailbox = mailbox }
    func stream(_ stream: SCStream, didStopWithError error: Error) { mailbox.fail() }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        do {
            try sampleBuffer.withAudioBufferList { list, _ in
                guard let description = sampleBuffer.formatDescription?.audioStreamBasicDescription,
                      let format = AVAudioFormat(standardFormatWithSampleRate: description.mSampleRate, channels: description.mChannelsPerFrame),
                      let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer) else { mailbox.fail(); return }
                if sourceFormat != format {
                    sourceFormat = format; converter = AVAudioConverter(from: format, to: targetFormat)
                    converter?.downmix = true
                }
                guard let converter, let data = convertToTarget(buffer, with: converter) else { mailbox.fail(); return }
                mailbox.append(data, channel: .them)
            }
        } catch { mailbox.fail() }
    }
}

@MainActor
final class CaptureCheckModel: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var message: String?
    @Published private(set) var transcripts: [PreviewAudioTranscript] = []
    private let meter: PreviewMeterModel
    private let service: (any PreviewAudioService)?
    private let factory: @MainActor () -> any CaptureCheckSource
    private var source: (any CaptureCheckSource)?
    private var mailbox: CaptureCheckMailbox?
    private var operation: Task<Void, Never>?
    private var generation = 0
    private var ownedSession: String?
    private var finishing = false
    private var preparing = false
    private let readinessTimeout: Duration
    init(meter: PreviewMeterModel, service: (any PreviewAudioService)?, readinessTimeout: Duration = .seconds(5),
         factory: (@MainActor () -> any CaptureCheckSource)? = nil) {
        self.meter = meter; self.service = service; self.factory = factory ?? { NativeCaptureCheckSource() }; self.readinessTimeout = readinessTimeout
    }
    @discardableResult
    func start() -> Task<Void, Never> {
        guard !isRunning else { return Task {} }
        generation += 1; let current = generation
        isRunning = true; message = "Waiting for audio permissions…"; transcripts = []
        let job = Task {
            var pair: [PreviewAudioChannel: Data] = [:]
            defer {
                pair = [:]
                if generation == current {
                    source?.stop(); source = nil; mailbox?.clear(); mailbox = nil
                    operation = nil; ownedSession = nil; isRunning = false; finishing = false; preparing = false
                }
            }
            guard current == generation else { return }
            do {
                guard let service, meter.isEnabled, !meter.isBusy, !meter.needsRecovery,
                      meter.snapshot?.session.state.isOpen != true else { throw CaptureCheckError.busy }
                let capture = factory(); source = capture
                try await capture.requestPermissions()
                guard generation == current else { return }
                try Task.checkCancellation()
                guard !meter.isBusy, meter.snapshot?.session.state.isOpen != true else { throw CaptureCheckError.busy }
                let box = CaptureCheckMailbox(); mailbox = box
                message = "Preparing both audio sources; active billing has not started…"
                // Preparation is free. Both full source samples must exist before activation.
                var preparationFailure: Error?
                preparing = true
                await meter.start(whenReady: {
                    guard current == self.generation else { throw CancellationError() }
                    self.ownedSession = self.meter.snapshot?.session.id
                    let deadline = ContinuousClock.now.advanced(by: self.readinessTimeout)
                    let watchdog = Task {
                        do { try await Task.sleep(for: self.readinessTimeout) } catch { return }
                        box.fail(); capture.stop()
                    }
                    defer { watchdog.cancel() }
                    do {
                    try await capture.start(mailbox: box)
                    while true {
                        try Task.checkCancellation()
                        guard current == self.generation else { throw CancellationError() }
                        guard ContinuousClock.now < deadline else { throw CaptureCheckError.timeout }
                        if let value = try box.takeIfReady() { pair = value; break }
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    try await capture.finish()
                    guard ContinuousClock.now < deadline else { throw CaptureCheckError.timeout }
                    } catch { preparationFailure = error; throw error }
                })
                preparing = false
                guard current == generation else { return }
                guard let (persona, session) = meter.activeAnswerContext, session.id == ownedSession,
                      let me = pair[.me], let them = pair[.them] else { throw (preparationFailure as? CaptureCheckError) ?? CaptureCheckError.unavailable }
                message = "Sending one-second samples to the local simulated relay…"
                let status = try await service.audioStatus(persona, session: session).validated()
                guard status.channels.allSatisfy({ !$0.running }), current == generation else { throw CaptureCheckError.unavailable }
                let mineSequence = status.channels.first { $0.channel == .me }!.next_sequence
                let theirsSequence = status.channels.first { $0.channel == .them }!.next_sequence
                async let mine = service.sendAudio(persona, session: session, channel: .me, sequence: mineSequence, pcm: me, key: UUID().uuidString)
                async let theirs = service.sendAudio(persona, session: session, channel: .them, sequence: theirsSequence, pcm: them, key: UUID().uuidString)
                let results = try await (mine, theirs)
                guard current == generation else { return }
                let validated = [try results.0.validated(channel: .me, sequence: mineSequence), try results.1.validated(channel: .them, sequence: theirsSequence)]
                finishing = true
                await meter.act(.stop)
                guard generation == current else { return }
                transcripts = validated
                message = meter.snapshot?.session.state == .stopped ? "Capture check complete. Devices stopped; simulated transcription only." : "Capture ended. Session stop is unconfirmed; recover the meter."
            } catch {
                guard generation == current else { return }
                source?.stop(); mailbox?.clear(); finishing = true
                if let ownedSession, meter.snapshot?.session.id == ownedSession, meter.snapshot?.session.state.isOpen == true { await meter.act(.stop) }
                guard generation == current else { return }
                message = (error as? CaptureCheckError)?.localizedDescription ?? CaptureCheckError.unavailable.localizedDescription
            }
        }
        operation = job; return job
    }
    func meterBecameInactive() { if isRunning && !finishing && !(preparing && meter.needsRecovery) { cancel() } }
    func cancel(clear: Bool = false) {
        let active = isRunning
        generation += 1; operation?.cancel(); operation = nil
        source?.stop(); source = nil; mailbox?.clear(); mailbox = nil; isRunning = false; finishing = false; preparing = false
        let old = ownedSession; ownedSession = nil
        if clear { transcripts = []; message = nil }
        else if active { message = "Capture cancelled. Devices stopped and session cleanup requested." }
        if let old { Task { if meter.snapshot?.session.id == old { await meter.act(.stop) } } }
    }
}
