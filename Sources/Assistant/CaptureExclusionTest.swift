import AppKit
import ScreenCaptureKit

/// Uses only an artificial color marker. No screenshots or desktop content are saved or transmitted.
@MainActor
enum CaptureExclusionTest {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            var report: [String: Any] = ["test": "ScreenCaptureKit full display; synthetic marker only"]
            guard CGPreflightScreenCaptureAccess() else {
                report["result"] = "Not tested: Assistant needs Screen Recording permission"
                finish(report)
            }
            guard let screen = NSScreen.main else { report["result"] = "No display"; finish(report) }
            let frame = NSRect(x: screen.frame.midX - 150, y: screen.frame.midY - 60, width: 300, height: 120)
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.level = .floating
            window.isOpaque = true
            window.contentView = MarkerView(frame: NSRect(origin: .zero, size: frame.size))
            window.sharingType = .readOnly
            window.orderFrontRegardless()
            do {
                try await Task.sleep(for: .milliseconds(500))
                let baseline = try await markerVisible(windowID: window.windowNumber)
                report["baseline_marker_visible"] = baseline
                let previewPolicy = ProcessInfo.processInfo.arguments.contains("--preview-capture-policy")
                let visibleInShare = previewPolicy ? false : UserDefaults.standard.bool(forKey: Settings.visibleInShare)
                report["policy"] = previewPolicy ? "preview: always request legacy exclusion" : "original: user preference"
                report["visible_in_share"] = visibleInShare
                window.sharingType = previewPolicy ? .none : WindowCapturePolicy.sharingType
                try await Task.sleep(for: .milliseconds(500))
                let first = try await markerVisible(windowID: window.windowNumber)
                try await Task.sleep(for: .milliseconds(500))
                let second = try await markerVisible(windowID: window.windowNumber)
                report["configured_marker_visible_first_capture"] = first
                report["configured_marker_visible_refreshed_capture"] = second
                report["result"] = !baseline ? "Inconclusive: baseline marker not detected" : (first == visibleInShare && second == visibleInShare) ? "Selected visibility mode honored locally; Meet and Teams remain unverified" : "Selected visibility mode not honored by capture"
            } catch { report["result"] = "Test failed: \(error.localizedDescription)" }
            window.orderOut(nil)
            finish(report)
        }
        app.run()
    }

    private static func markerVisible(windowID: Int) async throws -> Bool {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        // Locate the display from the main screen. Do not filter out Assistant or its windows.
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }),
              let window = content.windows.first(where: { $0.windowID == CGWindowID(windowID) }) else { return false }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = display.width
        config.height = display.height
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let sx = Double(image.width) / display.frame.width
        let sy = Double(image.height) / display.frame.height
        for column in 0..<3 {
            let x = (window.frame.minX + window.frame.width * (Double(column) + 0.5) / 3 - display.frame.minX) * sx
            let y = (window.frame.midY - display.frame.minY) * sy
            guard let sample = image.cropping(to: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)) else { return false }
            let matched = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4) { pixels -> Bool in
                guard let context = CGContext(data: pixels.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return (0..<3).allSatisfy { channel in channel == column ? pixels[channel] > 190 : pixels[channel] < 65 }
            }
            if !matched { return false }
        }
        return true
    }

    private static func finish(_ report: [String: Any]) -> Never {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("assistant-capture-exclusion-test.json")
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
        exit(0)
    }
}

private final class MarkerView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        for (index, color) in [NSColor.red, .green, .blue].enumerated() {
            color.setFill()
            NSRect(x: bounds.width * Double(index) / 3, y: 0, width: bounds.width / 3, height: bounds.height).fill()
        }
    }
}
