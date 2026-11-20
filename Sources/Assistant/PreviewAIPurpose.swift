import Foundation

enum PreviewAIPurpose: String, CaseIterable, Codable, Identifiable {
    case answer, classify, draft, prewarm, summary, screen
    var id: String { rawValue }
    var title: String {
        switch self {
        case .answer: return "Answer"
        case .classify: return "Classify"
        case .draft: return "Draft"
        case .prewarm: return "Prewarm"
        case .summary: return "Summary"
        case .screen: return "Screen text"
        }
    }
    var savesResponse: Bool { self != .classify && self != .prewarm }
    func path(sessionID: String) -> String {
        "v1/sessions/\(sessionID)/" + (self == .answer ? "answers" : "actions/\(rawValue)")
    }
    var inputField: String { self == .answer ? "question" : "input" }
    func validateOutput(_ text: String) throws {
        if self == .classify {
            struct Result: Decodable { let verdict: String; let simulated: Bool }
            let result = try JSONDecoder().decode(Result.self, from: Data(text.utf8))
            guard result.simulated, result.verdict == "uncertain" else { throw PreviewAnswerError.invalidResponse }
        } else if self == .prewarm {
            struct Result: Decodable { let status: String; let provider_ready: Bool }
            let result = try JSONDecoder().decode(Result.self, from: Data(text.utf8))
            guard result.status == "simulated_only", !result.provider_ready else { throw PreviewAnswerError.invalidResponse }
        }
    }
    func display(_ text: String, streaming: Bool) -> String {
        guard !savesResponse else { return text }
        if streaming { return "Receiving simulated \(title.lowercased()) result…" }
        guard (try? validateOutput(text)) != nil else { return "Simulated result not verified." }
        return self == .classify ? "Simulated classification: uncertain. No automatic answer was triggered." :
            "Simulated prewarm completed. A real AI provider is not ready or connected."
    }
}
