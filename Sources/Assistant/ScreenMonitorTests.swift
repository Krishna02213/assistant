import AppKit
import CoreText

/// Offline synthetic screen fixtures; never captures the user's display.
enum ScreenMonitorTests {
    static func run() -> [(Bool, String)] {
        var checks: [(Bool, String)] = []
        let prompt = "Implement a function to reverse a linked list.\nInput: 1 -> 2 -> 3\nReturn the new head."
        var detector = StableScreenQuestion()
        checks.append((detector.observe(prompt) == nil, "screen waits for stable text"))
        checks.append((detector.observe(prompt) == prompt, "screen preserves coding examples"))
        checks.append((detector.observe(prompt) == nil, "screen suppresses repeated prompt"))
        let next = "Why does this function take quadratic time?\nfor i in range(n):"
        checks.append((detector.observe(next) == nil, "screen changed prompt waits"))
        checks.append((detector.observe("Zoom\nParticipants\nMute\nShare") == nil, "screen rejects meeting controls"))
        checks.append((detector.observe(next) == nil, "screen requires consecutive stable scans"))
        checks.append((detector.observe(next) == next, "screen accepts next stable question"))
        checks.append((MeetingScreenText.question(in: "Google Meet\nParticipants\n" + prompt) == prompt,
                       "screen removes meeting header before prompt"))
        checks.append((MeetingScreenText.question(in: "How would you debug this?\n" + String(repeating: "x", count: 14000))?.count == 12000,
                       "screen bounds submitted context"))
        guard let context = CGContext(data: nil, width: 1600, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return checks + [(false, "screen OCR fixture")]
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1600, height: 400))
        context.textPosition = CGPoint(x: 40, y: 260)
        let line = NSAttributedString(string: "Implement a function to reverse a linked list.", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Menlo" as CFString, 32, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ])
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
        do {
            guard let image = context.makeImage() else { return checks + [(false, "screen OCR image")] }
            let text = try MeetingScreenMonitor.recognize(image)
            checks.append((text.lowercased().contains("reverse a linked list"), "screen local OCR reads synthetic prompt"))
            checks.append((MeetingScreenText.question(in: text) != nil, "screen OCR feeds question detection"))
        } catch { checks.append((false, "screen OCR: \(error.localizedDescription)")) }
        return checks
    }
}
