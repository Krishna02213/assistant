import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

enum PreviewScreenError: LocalizedError {
    case permission, invalid, changed
    var errorDescription: String? {
        switch self {
        case .permission: return "Screen capture needs Screen Recording permission. Enable it for this separate preview, reopen it and retry."
        case .invalid: return "Screenshot could not be prepared. Choose an image under 8 MB; the resized JPEG must fit 512 KB."
        case .changed: return "The account or session changed. Capture or choose the screenshot again."
        }
    }
}
struct PreviewScreenshot {
    let jpeg: Data
    static func prepare(_ data: Data) throws -> Self {
        guard data.count <= 8_388_608, let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, ["public.jpeg","public.png"].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height), width*height <= 32_000_000,
              let cg = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceThumbnailMaxPixelSize:1280,kCGImageSourceShouldCacheImmediately:true] as CFDictionary) else { throw PreviewScreenError.invalid }
        let scale = min(1,1280.0 / Double(max(cg.width,cg.height)))
        let w = max(1,Int(Double(cg.width)*scale)), h = max(1,Int(Double(cg.height)*scale))
        guard let graphics = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw PreviewScreenError.invalid }
        graphics.draw(cg,in:CGRect(x:0,y:0,width:w,height:h))
        guard let resized = graphics.makeImage() else { throw PreviewScreenError.invalid }
        // A fresh bitmap strips source metadata; captured/selected images are never saved.
        let bitmap = NSBitmapImageRep(cgImage:resized)
        for quality in [0.75,0.5,0.3] {
            if let jpeg = bitmap.representation(using:.jpeg,properties:[.compressionFactor:quality]), jpeg.count <= 524_288 {
                return Self(jpeg:jpeg)
            }
        }
        throw PreviewScreenError.invalid
    }
}
@MainActor
final class ReviewedScreenshotModel: ObservableObject {
    @Published private(set) var snapshot: PreviewScreenshot?
    @Published private(set) var isBusy = false
    @Published private(set) var message: String?
    @Published var prompt = "Explain the question or problem shown in this screenshot."
    private let meter: PreviewMeterModel
    private let answers: PreviewAnswerModel
    private let capture: @MainActor () async throws -> Data
    private var owner: String?, sessionID: String?
    private var generation = 0
    private var task: Task<Void,Never>?
    private var watchdog: Task<Void,Never>?
    init(meter: PreviewMeterModel, answers: PreviewAnswerModel, capture: (@MainActor () async throws -> Data)? = nil) {
        self.meter = meter; self.answers = answers
        self.capture = capture ?? {
            guard CGPreflightScreenCaptureAccess() else { CGRequestScreenCaptureAccess(); throw PreviewScreenError.permission }
            guard let data = Data(base64Encoded:try await ScreenReader.captureJPEGBase64()) else { throw PreviewScreenError.invalid }
            return data
        }
    }
    func clear() { generation += 1; task?.cancel(); watchdog?.cancel(); task = nil; watchdog = nil; snapshot = nil; owner = nil; sessionID = nil; isBusy = false; message = nil }
    @discardableResult func captureForReview() -> Task<Void,Never> {
        guard !isBusy, let (persona,session) = meter.activeAnswerContext else { return Task {} }
        clear(); let current = generation; isBusy = true
        let work = Task {
            defer { if current == generation { watchdog?.cancel(); watchdog = nil; isBusy = false; task = nil } }
            do {
                let value = try PreviewScreenshot.prepare(await capture())
                guard current == generation, !Task.isCancelled,
                      let (active,now) = meter.activeAnswerContext, active.storageKey == persona.storageKey, now.id == session.id else { return }
                snapshot = value; owner = persona.storageKey; sessionID = session.id
                message = "Captured locally. Review the image; only Send reviewed screenshot uploads it."
            } catch { if current == generation { message = (error as? PreviewScreenError)?.localizedDescription ?? PreviewScreenError.invalid.localizedDescription } }
        }
        task = work
        watchdog = Task { do { try await Task.sleep(for:.seconds(8)) } catch { return }; guard current == generation, isBusy else { return }; clear(); message = "Screen capture timed out. Retry explicitly." }
        return work
    }
    func chooseForReview(_ url: URL) {
        guard !isBusy, let (persona,session) = meter.activeAnswerContext else { return }
        clear()
        do {
            let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max
            guard size <= 8_388_608 else { throw PreviewScreenError.invalid }
            snapshot = try PreviewScreenshot.prepare(Data(contentsOf:url)); owner = persona.storageKey; sessionID = session.id
            message = "Prepared locally. Review before uploading."
        } catch { message = PreviewScreenError.invalid.localizedDescription }
    }
    func sendReviewed() async {
        guard !isBusy, !answers.isStreaming, let snapshot, let (persona,session) = meter.activeAnswerContext,
              persona.storageKey == owner, session.id == sessionID else { message = PreviewScreenError.changed.localizedDescription; return }
        let current = generation; isBusy = true
        answers.question = prompt
        await answers.ask(context:(persona,session),purpose:.screen,request:PreviewRequestContext(image_jpeg:snapshot.jpeg.base64EncodedString()))
        guard current == generation else { return }
        self.snapshot = nil; isBusy = false; message = answers.message == nil ? "Screenshot response completed; image cleared from this panel." : "Screenshot request failed; image cleared. Retry explicitly."
    }
}

struct ReviewedScreenshotPanel: View {
    @ObservedObject var model: ReviewedScreenshotModel
    @ObservedObject var meter: PreviewMeterModel
    var body: some View {
        DisclosureGroup("Review a screenshot") {
            VStack(alignment:.leading,spacing:7) {
                Text("Capture the main display (excluding Assistant) or choose an image. Nothing uploads until you review and send. A running session and screen-action access are required.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Capture for review") { model.captureForReview() }
                    Button("Choose screenshot…") {
                        let panel = NSOpenPanel(); panel.sharingType = .none; panel.allowedContentTypes = [.png,.jpeg]; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url { model.chooseForReview(url) }
                    }
                }.disabled(model.isBusy || meter.activeAnswerContext == nil)
                Button("Cancel / discard") { model.clear() }
                if let value = model.snapshot, let image = NSImage(data:value.jpeg) {
                    Image(nsImage:image).resizable().scaledToFit().frame(maxHeight:180).accessibilityLabel("Screenshot to review before upload")
                    TextField("Screenshot question",text:$model.prompt)
                    Button("Send reviewed screenshot") { Task { await model.sendReviewed() } }.disabled(model.isBusy || meter.activeAnswerContext == nil)
                }
                if let message = model.message { Text(message).font(.caption) }
            }.padding(.top,5)
        }
    }
}
