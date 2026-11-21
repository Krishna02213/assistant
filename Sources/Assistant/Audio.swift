import AppKit
import AVFoundation
import CoreAudio
import CoreMedia
import ScreenCaptureKit

/// Audio callbacks deliver 16 kHz mono Int16 PCM and an RMS level from 0 to 1.
typealias PCMHandler = (Data, Float) -> Void

let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

func convertToTarget(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> Data? {
    let ratio = targetFormat.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
    guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }
    var consumed = false
    var error: NSError?
    converter.convert(to: output, error: &error) { _, status in
        if consumed {
            status.pointee = .noDataNow
            return nil
        }
        consumed = true
        status.pointee = .haveData
        return buffer
    }
    guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData else { return nil }
    return Data(bytes: samples[0], count: Int(output.frameLength) * 2)
}

final class MicCapture {
    private let engine = AVAudioEngine()
    private var handler: PCMHandler?
    private var configObserver: NSObjectProtocol?
    private var active = false

    static func requestPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    func start(handler: @escaping PCMHandler) throws {
        active = true
        self.handler = handler
        do { try startEngine() } catch { stop(); throw error }
        // Fires when the input device changes, for example when AirPods connect.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard self?.active == true else { return }
            self?.engine.stop()
            self?.engine.inputNode.removeTap(onBus: 0)
            try? self?.startEngine()
        }
    }

    func stop() {
        active = false
        handler = nil
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func startEngine() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: targetFormat) else {
            throw captureError(1, "Unsupported microphone format")
        }
        converter.downmix = true
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self, let data = convertToTarget(buffer, with: converter) else { return }
            self.handler?(data, pcmLevel(data))
        }
        engine.prepare()
        try engine.start()
    }
}

/// Hears everything the Mac plays through a Core Audio tap, which includes the other people on any
/// call app. Uses the System Audio Recording permission, which macOS prompts for by itself.
/// If that permission is refused the tap still runs but delivers silence.
final class SystemAudioCapture {
    private let queue = DispatchQueue(label: "assistant.system-audio", qos: .userInitiated)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var handler: PCMHandler?
    private var onFailure: ((String) -> Void)?
    private var outputListener: AudioObjectPropertyListenerBlock?

    private static var outputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    func start(handler: @escaping PCMHandler, onFailure: @escaping (String) -> Void) throws {
        self.handler = handler
        self.onFailure = onFailure
        try startTap()
        // Plugging in headphones mid-call changes the output device the tap is attached to.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.stopTap()
            do {
                try self.startTap()
            } catch {
                self.onFailure?(error.localizedDescription)
            }
        }
        outputListener = listener
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Self.outputAddress, queue, listener)
    }

    func stop() {
        if let outputListener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Self.outputAddress, queue, outputListener)
        }
        outputListener = nil
        stopTap()
    }

    private func startTap() throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { throw captureError(Int(status), "Could not start system audio capture (\(status))") }

        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var description2 = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        status = AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &size, &description2)
        guard status == noErr, let format = AVAudioFormat(streamDescription: &description2),
              let converter = AVAudioConverter(from: format, to: targetFormat) else {
            stopTap()
            throw captureError(Int(status), "Unsupported system audio format")
        }
        converter.downmix = true

        let outputUID = try Self.defaultOutputUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Assistant Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else {
            stopTap()
            throw captureError(Int(status), "Could not set up system audio capture (\(status))")
        }

        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            guard let self,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil),
                  let data = convertToTarget(buffer, with: converter) else { return }
            self.handler?(data, pcmLevel(data))
        }
        guard status == noErr else {
            stopTap()
            throw captureError(Int(status), "Could not read system audio (\(status))")
        }
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else {
            stopTap()
            throw captureError(Int(status), "Could not start reading system audio (\(status))")
        }
    }

    private func stopTap() {
        if aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private static func defaultOutputUID() throws -> String {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &outputAddress, 0, nil, &size, &device)
        guard status == noErr else { throw captureError(Int(status), "No audio output device found") }

        var uidAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        status = AudioObjectGetPropertyData(device, &uidAddress, 0, nil, &size, &uid)
        guard status == noErr, let uid else { throw captureError(Int(status), "No audio output device found") }
        return uid.takeRetainedValue() as String
    }
}

/// One-shot capture for Read screen. Leaves out this app's own windows.
enum ScreenReader {
    static func captureJPEGBase64() async throws -> String {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
            throw captureError(3, "No display found")
        }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let config = SCStreamConfiguration()
        // Larger images get resized by the API anyway, which only adds upload time.
        let scale = min(1, 1568 / Double(max(display.width, display.height)))
        config.width = Int(Double(display.width) * scale)
        config.height = Int(Double(display.height) * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
            throw captureError(4, "Could not encode the screenshot")
        }
        return jpeg.base64EncodedString()
    }
}

private func captureError(_ code: Int, _ message: String) -> NSError {
    NSError(domain: "Assistant", code: code, userInfo: [NSLocalizedDescriptionKey: message])
}

func pcmLevel(_ data: Data) -> Float {
    data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Float in
        let samples = raw.bindMemory(to: Int16.self)
        guard !samples.isEmpty else { return 0 }
        let sum = samples.reduce(Float(0)) { $0 + pow(Float($1) / Float(Int16.max), 2) }
        return min(1, sqrt(sum / Float(samples.count)) * 6)
    }
}
