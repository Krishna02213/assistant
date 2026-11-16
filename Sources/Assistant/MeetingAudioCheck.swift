import AppKit

/// Captures no microphone, saves no audio and makes no API calls.
@MainActor
enum MeetingAudioCheck {
    static func run(path: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let capture = MeetingAudioCapture()
            let probe = AudioProbe()
            var report: [String: Any] = [:]
            do {
                try await capture.start(handler: { _, level in probe.add(level) }, onFailure: { _ in }, onMode: { report["backend"] = $0 })
                try await Task.sleep(for: .milliseconds(500))
                let playback = Process()
                playback.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
                playback.arguments = [path]
                try playback.run()
                try await Task.sleep(for: .seconds(8))
                if playback.isRunning { playback.terminate() }
                let metrics = probe.metrics
                report["audio_callbacks"] = metrics.count
                report["peak_level"] = metrics.peak
                report["audible_audio_received"] = metrics.peak > 0.01
            } catch { report["error"] = error.localizedDescription }
            capture.stop()
            let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("assistant-meeting-audio-check.json")
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: url, options: .atomic)
            }
            exit(0)
        }
        app.run()
    }
}

private final class AudioProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var peak: Float = 0
    func add(_ level: Float) { lock.lock(); defer { lock.unlock() }; count += 1; peak = max(peak, level) }
    var metrics: (count: Int, peak: Float) { lock.lock(); defer { lock.unlock() }; return (count, peak) }
}
