import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit

/// Prefer ScreenCaptureKit's app-independent audio stream; retain process taps for Macs
/// with audio-only permission. No screen frames are registered, read or stored.
@MainActor
final class MeetingAudioCapture {
    private var stream: SCStream?
    private var output: MeetingAudioOutput?
    private var tap: SystemAudioCapture?
    private var generation = UUID()

    func start(handler: @escaping PCMHandler, onFailure: @escaping (String) -> Void,
               onMode: @escaping (String) -> Void) async throws {
        stop()
        let token = generation
        if CGPreflightScreenCaptureAccess() {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard generation == token else { throw CancellationError() }
                guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
                    throw NSError(domain: "Assistant.Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display available for meeting audio"])
                }
                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 16_000
                config.channelCount = 1
                config.width = 2
                config.height = 2
                config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                let receiver = MeetingAudioOutput(handler: handler) { [weak self] message in
                    Task { @MainActor in
                        guard let self, self.generation == token, self.stream != nil else { return }
                        self.stream = nil
                        self.output = nil
                        do { try self.startTap(handler: handler, onFailure: onFailure); onMode("Core Audio fallback") }
                        catch { onFailure("\(message); fallback: \(error.localizedDescription)") }
                    }
                }
                let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
                let stream = SCStream(filter: filter, configuration: config, delegate: receiver)
                try stream.addStreamOutput(receiver, type: .audio, sampleHandlerQueue: receiver.queue)
                self.stream = stream
                self.output = receiver
                try await stream.startCapture()
                guard generation == token else { try? await stream.stopCapture(); throw CancellationError() }
                onMode("ScreenCaptureKit")
                return
            } catch {
                guard generation == token else { throw CancellationError() }
                let old = stream
                stream = nil
                output = nil
                try? await old?.stopCapture()
                guard generation == token else { throw CancellationError() }
            }
        }
        try startTap(handler: handler, onFailure: onFailure)
        onMode("Core Audio")
    }

    private func startTap(handler: @escaping PCMHandler, onFailure: @escaping (String) -> Void) throws {
        tap?.stop()
        tap = nil
        let capture = SystemAudioCapture()
        try capture.start(handler: handler, onFailure: onFailure)
        tap = capture
    }

    func stop() {
        generation = UUID()
        tap?.stop()
        tap = nil
        let old = stream
        let receiver = output
        stream = nil
        output = nil
        Task { try? await old?.stopCapture(); withExtendedLifetime(receiver) {} }
    }
}

private final class MeetingAudioOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "assistant.meeting-audio", qos: .userInitiated)
    private let handler: PCMHandler
    private let onFailure: (String) -> Void
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    init(handler: @escaping PCMHandler, onFailure: @escaping (String) -> Void) {
        self.handler = handler
        self.onFailure = onFailure
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { onFailure(error.localizedDescription) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let description = sampleBuffer.formatDescription?.audioStreamBasicDescription,
                  let format = AVAudioFormat(standardFormatWithSampleRate: description.mSampleRate, channels: description.mChannelsPerFrame),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer) else { return }
            if sourceFormat != format {
                sourceFormat = format
                converter = AVAudioConverter(from: format, to: targetFormat)
                converter?.downmix = true
            }
            guard let converter, let data = convertToTarget(buffer, with: converter) else { return }
            handler(data, pcmLevel(data))
        }
    }
}
