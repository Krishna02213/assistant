import AppKit
import Foundation

struct PreviewRequestContext: Codable {
    var resume: String? = nil
    var job: String? = nil
    var image_jpeg: String? = nil
    var isEmpty: Bool { resume == nil && job == nil && image_jpeg == nil }
    func validated(purpose: PreviewAIPurpose) throws -> Self {
        guard [PreviewAIPurpose.answer,.draft,.screen].contains(purpose),
              (resume?.utf16.count ?? 0) <= 2000, (job?.utf16.count ?? 0) <= 2000 else { throw PreviewAnswerError.invalidResponse }
        if let encoded = image_jpeg {
            guard purpose == .screen, encoded.utf8.count <= 699_052, let data = Data(base64Encoded:encoded),
                  data.count <= 524_288, data.base64EncodedString() == encoded,
                  let image = NSBitmapImageRep(data:data), (1...1568).contains(image.pixelsWide),
                  (1...1568).contains(image.pixelsHigh), data.starts(with:[0xff,0xd8,0xff]) else { throw PreviewAnswerError.invalidResponse }
        }
        return self
    }
}

// Snapshots only explicitly opted-in data for this identity. Context never enters
// the displayed/saved question and cannot be borrowed from another account.
@MainActor
final class ContextualPreviewService: PreviewAnswerService {
    let base: any PreviewAnswerService
    let data: PreviewAccountDataModel
    init(base: any PreviewAnswerService, data: PreviewAccountDataModel) { self.base = base; self.data = data }
    func streamAnswer(_ persona: PreviewPersona, session: PreviewMeterSession, question: String, key: String) -> AsyncThrowingStream<PreviewAnswerEvent,Error> {
        streamAction(persona,session:session,input:question,key:key,purpose:.answer)
    }
    func streamAction(_ persona: PreviewPersona, session: PreviewMeterSession, input: String, key: String, purpose: PreviewAIPurpose) -> AsyncThrowingStream<PreviewAnswerEvent,Error> {
        streamRequest(persona,session:session,input:input,key:key,purpose:purpose,request:nil)
    }
    func streamRequest(_ persona: PreviewPersona, session: PreviewMeterSession, input: String, key: String, purpose: PreviewAIPurpose, request: PreviewRequestContext?) -> AsyncThrowingStream<PreviewAnswerEvent,Error> {
        do {
            var combined = request ?? PreviewRequestContext()
            if data.includeInAnswers, data.ownerKey == persona.storageKey, [.answer,.draft,.screen].contains(purpose) {
                guard data.resume.utf16.count <= 2000, data.job.utf16.count <= 2000 else { throw PreviewAnswerError.limited }
                combined.resume = data.resume.isEmpty ? nil : data.resume
                combined.job = data.job.isEmpty ? nil : data.job
            }
            let context = combined.isEmpty ? nil : try combined.validated(purpose:purpose)
            return base.streamRequest(persona,session:session,input:input,key:key,purpose:purpose,request:context)
        } catch { return AsyncThrowingStream { $0.finish(throwing:error) } }
    }
}
