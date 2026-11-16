import AppKit
import Combine
import ScreenCaptureKit
import Vision

/// Local screen text only. No network client or image persistence is used here.
enum MeetingScreenText {
    static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func question(in text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
        let cues = ["write ", "implement ", "given ", "find ", "design ", "explain ", "describe ",
                    "how ", "what ", "why ", "when ", "where ", "which ", "can you ", "could you ",
                    "tell me ", "walk me ", "return ", "calculate ", "solve ", "create "]
        guard let start = lines.firstIndex(where: { line in
            let value = normalized(line).trimmingCharacters(in: .punctuationCharacters)
            return value.count >= 12 && (value.contains("?") || cues.contains(where: value.hasPrefix))
        }) else { return nil }
        // Keep code, examples and constraints after the prompt; don't collapse their line breaks.
        return String(lines[start...].joined(separator: "\n").prefix(12000))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct StableScreenQuestion {
    private var previous = ""
    private var count = 0
    private var presented = ""

    mutating func observe(_ text: String) -> String? {
        guard let question = MeetingScreenText.question(in: text) else {
            previous = ""; count = 0
            return nil
        }
        let key = MeetingScreenText.normalized(question)
        if key == previous { count += 1 } else { previous = key; count = 1 }
        guard count >= 2, key != presented else { return nil }
        presented = key
        return question
    }
}

@MainActor
final class MeetingScreenMonitor: ObservableObject {
    @Published private(set) var windows: [SCWindow] = []
    @Published var selectedWindow: CGWindowID = 0 {
        didSet { if selectedWindow != oldValue { stop(); question = "" } }
    }
    @Published private(set) var isMonitoring = false
    @Published private(set) var isLoading = false
    @Published private(set) var message = "Choose your meeting window. Screen text stays on this Mac until you answer."
    @Published var question = ""
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var detector = StableScreenQuestion()

    func refreshWindows() {
        guard !isLoading else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            message = "Enable Assistant in System Settings → Privacy & Security → Screen Recording, then reopen Assistant."
            return
        }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                windows = content.windows.filter {
                    $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier &&
                    $0.windowLayer == 0 && $0.frame.width > 200 && $0.frame.height > 120 &&
                    !($0.title ?? "").isEmpty
                }.sorted { Self.label($0).localizedCaseInsensitiveCompare(Self.label($1)) == .orderedAscending }
                if !windows.contains(where: { $0.windowID == selectedWindow }) { selectedWindow = 0 }
                message = windows.isEmpty ? "No meeting windows found. Open the meeting and refresh." : "Choose the window showing the shared question, then click Monitor."
            } catch { message = "Couldn't list windows: \(error.localizedDescription)" }
        }
    }

    static func label(_ window: SCWindow) -> String {
        "\(window.owningApplication?.applicationName ?? "App") — \(window.title ?? "Window")"
    }

    func start() {
        guard let window = windows.first(where: { $0.windowID == selectedWindow }) else {
            message = "Choose a meeting window first."
            return
        }
        stop()
        detector = StableScreenQuestion()
        question = ""
        isMonitoring = true
        message = "Monitoring locally. Waiting for a stable question…"
        let token = UUID()
        generation = token
        // Window-only capture works for browser meetings, native calls and shared editor windows.
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = min(2.0, 3200.0 / max(window.frame.width, window.frame.height))
        config.width = max(1, Int(window.frame.width * scale))
        config.height = max(1, Int(window.frame.height * scale))
        config.showsCursor = false
        task = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    let text = try await Task.detached(priority: .utility) { try Self.recognize(image) }.value
                    guard let self, !Task.isCancelled, self.generation == token else { return }
                    if self.question.isEmpty, let candidate = self.detector.observe(text) {
                        // Preserve an unsubmitted question while someone edits it.
                        if self.question.isEmpty {
                            self.question = candidate
                            self.message = "Question ready. Review it, then press Enter in Assistant to answer."
                        }
                    }
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    guard let self, !Task.isCancelled, self.generation == token else { return }
                    self.isMonitoring = false
                    self.message = "Monitoring stopped: \(error.localizedDescription). Refresh and select the window again."
                    return
                }
            }
        }
    }

    func stop() {
        generation = UUID()
        task?.cancel()
        task = nil
        isMonitoring = false
        message = "Screen monitoring paused."
    }

    func dismissQuestion() {
        question = ""
        message = isMonitoring ? "Monitoring locally. Waiting for the next question…" : "Screen monitoring paused."
    }

    nonisolated static func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false // Preserve identifiers and code punctuation.
        try VNImageRequestHandler(cgImage: image).perform([request])
        let observations = (request.results ?? []).sorted {
            if abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.015 {
                return $0.boundingBox.midY > $1.boundingBox.midY
            }
            return $0.boundingBox.minX < $1.boundingBox.minX
        }
        return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
