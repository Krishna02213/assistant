import AppKit
import PDFKit
import SwiftUI
import Vision

struct ParsedResume {
    let text: String
    let pages: Int
    let scannedPages: Int
}

enum ResumePDF {
    static func extract(_ url: URL) throws -> ParsedResume {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 25_000_000 else { throw failure("Choose a PDF smaller than 25 MB.") }
        guard let pdf = PDFDocument(url: url) else { throw failure("This file could not be read as a PDF.") }
        guard !pdf.isLocked else { throw failure("This PDF is password protected. Save an unlocked copy and try again.") }
        guard (1...30).contains(pdf.pageCount) else { throw failure("Choose a resume with 1–30 pages.") }
        var pages: [String] = []
        var scanned = 0
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else { throw failure("Could not read page \(index + 1).") }
            var text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.filter({ $0.isLetter || $0.isNumber }).count < 40 {
                let recognized = try recognize(page)
                if recognized.count > text.count { text = recognized; scanned += 1 }
            }
            guard !text.isEmpty else { throw failure("No readable text on page \(index + 1). Try a clearer PDF or remove blank pages.") }
            pages.append(text)
        }
        let text = pages.joined(separator: "\n\n")
        guard text.count <= 80_000 else { throw failure("This PDF contains too much text. Choose a shorter resume.") }
        return ParsedResume(text: text, pages: pdf.pageCount, scannedPages: scanned)
    }

    private static func recognize(_ page: PDFPage) throws -> String {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { throw failure("A PDF page has invalid dimensions.") }
        let scale = min(3, 2400 / max(bounds.width, bounds.height))
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw failure("Could not prepare the scanned page for text recognition.")
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        page.draw(with: .mediaBox, to: context)
        guard let image = context.makeImage() else { throw failure("Could not read the scanned page.") }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Assistant.Resume", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

extension Notification.Name {
    static let assistantResumeChanged = Notification.Name("AssistantResumeChanged")
}

/// Inline importer: the only dialog is the native PDF file chooser.
struct ResumeUploadButton: View {
    @State private var uploaded = !Store.profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    @State private var isParsing = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if isParsing {
                    ProgressView().controlSize(.mini)
                    Text("Reading PDF…").font(.caption)
                } else if uploaded {
                    Label("Uploaded", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                    Button("Change", action: clearResume)
                        .help("Clear the current resume, then use Upload PDF to choose a replacement")
                    Button("Remove", action: clearResume)
                        .help("Remove the saved resume and return to Upload PDF")
                } else {
                    Button(action: choosePDF) {
                        Label("Upload PDF", systemImage: "doc.badge.arrow.up")
                    }
                    .help("Choose a resume PDF. Parsed and saved locally, with no API call.")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .assistantResumeChanged)) { _ in
            uploaded = !Store.profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func clearResume() {
        do {
            try Store.saveProfile("")
            uploaded = false
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func choosePDF() {
        let picker = NSOpenPanel()
        picker.sharingType = WindowCapturePolicy.sharingType
        picker.title = "Upload PDF"
        picker.allowedContentTypes = [.pdf]
        picker.allowsMultipleSelection = false
        picker.canChooseDirectories = false
        guard picker.runModal() == .OK, let url = picker.url else { return }
        isParsing = true
        error = nil
        Task {
            do {
                let parsed = try await Task.detached(priority: .userInitiated) { try ResumePDF.extract(url) }.value
                try Store.saveProfile(parsed.text)
                uploaded = true
            } catch { self.error = error.localizedDescription }
            isParsing = false
        }
    }
}
