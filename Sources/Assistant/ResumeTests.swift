import AppKit
import CoreText
import Foundation

/// Synthetic fixtures only: never reads or replaces the user's saved resume.
enum ResumeTests {
    static func run() -> [(Bool, String)] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("assistant-resume-test-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = folder.appendingPathComponent("resume.pdf")
            var bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
            guard let context = CGContext(url as CFURL, mediaBox: &bounds, nil) else { return [(false, "resume PDF fixture")] }
            context.beginPDFPage(nil)
            draw("Alex Example - Platform Engineer", at: CGPoint(x: 40, y: 720), in: context)
            draw("Example Company 2021-2025 Kubernetes Terraform", at: CGPoint(x: 40, y: 680), in: context)
            context.endPDFPage()
            guard let bitmap = CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                return [(false, "resume scan fixture")]
            }
            bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
            bitmap.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
            bitmap.scaleBy(x: 2, y: 2)
            draw("Education and Certifications", at: CGPoint(x: 40, y: 720), in: bitmap)
            draw("Computer Science 2020", at: CGPoint(x: 40, y: 680), in: bitmap)
            guard let image = bitmap.makeImage() else { return [(false, "resume scan image")] }
            context.beginPDFPage(nil)
            context.draw(image, in: bounds)
            context.endPDFPage()
            context.closePDF()
            let parsed = try ResumePDF.extract(url)
            let ordered = parsed.text.components(separatedBy: "Computer Science").first?.contains("Alex Example") == true
            var checks = [
                (parsed.pages == 2, "resume reads every page"),
                (parsed.text.contains("Alex Example") && parsed.text.contains("2021-2025"), "resume preserves native text and dates"),
                (parsed.scannedPages == 1 && parsed.text.contains("Computer Science 2020"), "resume OCR reads scanned page"),
                (ordered && parsed.text.contains("Computer Science"), "resume preserves page order"),
                (Prompts.system(profile: parsed.text, job: "").contains(parsed.text), "resume included in answer context"),
            ]
            let invalid = folder.appendingPathComponent("invalid.pdf")
            try Data("This is not a PDF".utf8).write(to: invalid)
            do { _ = try ResumePDF.extract(invalid); checks.append((false, "resume rejects invalid PDF")) }
            catch { checks.append((true, "resume rejects invalid PDF")) }
            return checks
        } catch { return [(false, "resume extraction: \(error.localizedDescription)")] }
    }

    private static func draw(_ text: String, at point: CGPoint, in context: CGContext) {
        context.textPosition = point
        let string = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.black])
        CTLineDraw(CTLineCreateWithAttributedString(string), context)
    }
}
