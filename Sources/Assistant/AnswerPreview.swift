import Combine
import Foundation

enum PreviewAnswerError: LocalizedError, Equatable {
    case unavailable, invalidResponse, inactive, limited, rejected(Int)
    var errorDescription: String? {
        switch self {
        case .unavailable: return "The response could not finish. Check the local connection and retry explicitly."
        case .invalidResponse: return "The local response was incomplete or invalid."
        case .inactive: return "Response stopped because the session is not active."
        case .limited: return "The local response limit was reached."
        case .rejected(let code) where code == 409: return "The session changed or this request was already processed. Check the timer before asking again."
        case .rejected(let code) where code == 429: return "The answer budget was reached."
        case .rejected: return "The local backend rejected this response request."
        }
    }
    static func serverCode(_ code: String) -> Self {
        if ["session_not_active", "answer_interrupted", "session_revoked", "unauthenticated"].contains(code) { return .inactive }
        if ["answer_timeout", "answer_output_limit", "answer_budget_exhausted", "answer_rate_limited"].contains(code) { return .limited }
        return .unavailable
    }
}

enum PreviewAnswerEvent: Equatable {
    case started(String), delta(String), completed, failed(String)
}

// Handles SSE line boundaries/comments/multiline data and enforces terminal events.
// The byte framer below preserves empty event separators across network chunks.
struct PreviewAnswerParser {
    private let expectedPurpose: PreviewAIPurpose
    private let expectedSimulated: Bool
    init(expectedPurpose: PreviewAIPurpose = .answer, expectedSimulated: Bool = true) {
        self.expectedPurpose = expectedPurpose; self.expectedSimulated = expectedSimulated
    }
    private func validPurpose(_ value: String?) -> Bool {
        value == expectedPurpose.rawValue || (value == nil && expectedPurpose == .answer)
    }
    private var name = ""
    private var lines: [String] = []
    private var frameBytes = 0
    private var outputBytes = 0
    private var chunks = 0
    private(set) var started = false
    private(set) var terminal = false

    mutating func consume(_ line: String) throws -> PreviewAnswerEvent? {
        guard !terminal else { throw PreviewAnswerError.invalidResponse }
        frameBytes += line.utf8.count
        guard frameBytes <= 65_536 else { throw PreviewAnswerError.invalidResponse }
        if !line.isEmpty {
            if line.hasPrefix(":") { return nil }
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let field = String(line[..<colon])
            var value = String(line[line.index(after: colon)...])
            if value.hasPrefix(" ") { value.removeFirst() }
            if field == "event" { name = value }
            if field == "data" { lines.append(value) }
            return nil
        }
        defer { name = ""; lines = []; frameBytes = 0 }
        guard !lines.isEmpty else { return nil }
        let data = Data(lines.joined(separator: "\n").utf8)
        switch name {
        case "started":
            struct Payload: Decodable { let request_id: String; let simulated: Bool; let purpose: String? }
            let payload: Payload = try decode(data)
            guard !started, payload.simulated == expectedSimulated, validPurpose(payload.purpose), UUID(uuidString: payload.request_id) != nil else { throw PreviewAnswerError.invalidResponse }
            started = true
            return .started(payload.request_id)
        case "delta":
            struct Payload: Decodable { let text: String }
            let payload: Payload = try decode(data)
            guard started else { throw PreviewAnswerError.invalidResponse }
            outputBytes += payload.text.utf8.count; chunks += 1
            guard outputBytes <= 32_768, chunks <= 256 else { throw PreviewAnswerError.invalidResponse }
            return .delta(payload.text)
        case "completed":
            struct Payload: Decodable { let simulated: Bool; let billing: String; let purpose: String? }
            let payload: Payload = try decode(data)
            guard started, payload.simulated == expectedSimulated, validPurpose(payload.purpose), payload.billing == "active_session_time" else { throw PreviewAnswerError.invalidResponse }
            terminal = true
            return .completed
        case "failed":
            struct Payload: Decodable { let code: String }
            let payload: Payload = try decode(data)
            guard started else { throw PreviewAnswerError.invalidResponse }
            terminal = true
            return .failed(payload.code)
        default: throw PreviewAnswerError.invalidResponse
        }
    }
    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw PreviewAnswerError.invalidResponse }
    }
}

struct PreviewAnswerByteParser {
    private var line = Data()
    private var events: PreviewAnswerParser
    init(expectedPurpose: PreviewAIPurpose = .answer, expectedSimulated: Bool = true) { events = PreviewAnswerParser(expectedPurpose: expectedPurpose, expectedSimulated: expectedSimulated) }
    var terminal: Bool { events.terminal }

    mutating func consume(_ byte: UInt8) throws -> PreviewAnswerEvent? {
        if byte != 10 {
            line.append(byte)
            guard line.count <= 65_536 else { throw PreviewAnswerError.invalidResponse }
            return nil
        }
        if line.last == 13 { line.removeLast() }
        guard let value = String(data: line, encoding: .utf8) else { throw PreviewAnswerError.invalidResponse }
        line.removeAll(keepingCapacity: true)
        return try events.consume(value)
    }
}

@MainActor
protocol PreviewAnswerService {
    func streamRequest(_ persona: PreviewPersona, session: PreviewMeterSession, input: String, key: String, purpose: PreviewAIPurpose, request: PreviewRequestContext?) -> AsyncThrowingStream<PreviewAnswerEvent,Error>
    func streamAnswer(_ persona: PreviewPersona, session: PreviewMeterSession, question: String,
                      key: String) -> AsyncThrowingStream<PreviewAnswerEvent, Error>
    func streamAction(_ persona: PreviewPersona, session: PreviewMeterSession, input: String,
                      key: String, purpose: PreviewAIPurpose) -> AsyncThrowingStream<PreviewAnswerEvent, Error>
}

extension PreviewAnswerService {
    func streamRequest(_ persona: PreviewPersona, session: PreviewMeterSession, input: String, key: String, purpose: PreviewAIPurpose, request: PreviewRequestContext?) -> AsyncThrowingStream<PreviewAnswerEvent,Error> {
        guard request == nil || request!.isEmpty else { return AsyncThrowingStream { $0.finish(throwing:PreviewAnswerError.unavailable) } }
        return streamAction(persona,session:session,input:input,key:key,purpose:purpose)
    }
    func streamAction(_ persona: PreviewPersona, session: PreviewMeterSession, input: String,
                      key: String, purpose: PreviewAIPurpose) -> AsyncThrowingStream<PreviewAnswerEvent, Error> {
        if purpose == .answer { return streamAnswer(persona, session: session, question: input, key: key) }
        return AsyncThrowingStream { $0.finish(throwing: PreviewAnswerError.unavailable) }
    }
}

@MainActor
final class PreviewAnswerModel: ObservableObject {
    struct Record: Codable {
        let question: String
        let text: String
        var purpose: PreviewAIPurpose? = nil // Missing in existing saved files means answer.
        var simulated: Bool? = nil
    }
    // Visible history is capped at 20 answers. Persistence uses explicit completion callbacks.
    @Published private(set) var history: [Record] = []
    @Published private(set) var selectedAnswer = 0
    @Published var question = ""
    @Published var purpose: PreviewAIPurpose = .answer
    @Published private(set) var submittedPurpose: PreviewAIPurpose = .answer
    @Published private(set) var submittedSimulated = true
    @Published private(set) var submittedQuestion = ""
    @Published private(set) var text = ""
    @Published private(set) var isStreaming = false
    @Published private(set) var message: String?
    private let service: (any PreviewAnswerService)?
    private var task: Task<Void, Error>?
    private var generation = 0
    var onCompleted: ((Record) -> Void)?
    var onClear: (() -> Void)?

    init(service: (any PreviewAnswerService)?) { self.service = service }

    var answerCount: Int { history.count + (submittedQuestion.isEmpty ? 0 : 1) }
    var displayedCard: AnswerCard? {
        if history.indices.contains(selectedAnswer) {
            let record = history[selectedAnswer]
            let kind = record.purpose ?? .answer
            return AnswerCard(question: kind == .answer ? record.question : "\(kind.title) · \(record.question)",
                              text: kind.display(record.text, streaming: false, simulated: record.simulated ?? true), isStreaming: false)
        }
        guard !submittedQuestion.isEmpty else { return nil }
        return AnswerCard(question: submittedPurpose == .answer ? submittedQuestion : "\(submittedPurpose.title) · \(submittedQuestion)",
                          text: submittedPurpose.display(text, streaming: isStreaming, simulated: submittedSimulated), isStreaming: isStreaming)
    }
    func previous() { selectedAnswer = max(0, selectedAnswer - 1) }
    func next() { selectedAnswer = min(max(0, answerCount - 1), selectedAnswer + 1) }

    @discardableResult
    func submit(context: @escaping @MainActor () -> (PreviewPersona, PreviewMeterSession)?) -> Task<Void, Never> {
        let current = generation
        let selected = purpose
        return Task {
            guard current == generation else { return }
            await ask(context: context(), purpose: selected)
        }
    }

    func restore(_ records: [Record]) {
        clear(notify: false)
        let bounded = Array(records.suffix(20))
        guard let latest = bounded.last else { return }
        history = Array(bounded.dropLast()); submittedQuestion = latest.question; text = latest.text
        submittedPurpose = latest.purpose ?? .answer; submittedSimulated = latest.simulated ?? true
        selectedAnswer = history.count
    }

    func ask(context: (PreviewPersona, PreviewMeterSession)?, purpose: PreviewAIPurpose = .answer, request: PreviewRequestContext? = nil) async {
        guard !isStreaming else { return }
        guard let (persona, session) = context, session.state == .active, let service else {
            message = "Start or resume a session before asking."
            return
        }
        let input = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.utf16.count <= 4000 else { message = "Enter up to 4,000 UTF-16 text units."; return }
        if !submittedQuestion.isEmpty {
            history.append(Record(question: submittedQuestion, text: text, purpose: submittedPurpose, simulated: submittedSimulated))
            if history.count > 19 { history.removeFirst(history.count - 19) }
        }
        selectedAnswer = history.count
        generation += 1
        let current = generation
        text = ""; submittedQuestion = input; message = nil; isStreaming = true
        submittedPurpose = purpose; submittedSimulated = !persona.isManaged
        let work = Task {
            var began = false
            var completed = false
            for try await event in service.streamRequest(persona, session: session, input: input, key: UUID().uuidString, purpose: purpose,request:request) {
                guard current == self.generation else { return }
                try Task.checkCancellation()
                switch event {
                case .started:
                    guard !began else { throw PreviewAnswerError.invalidResponse }
                    began = true
                case .delta(let chunk):
                    guard began, !completed, self.text.utf8.count + chunk.utf8.count <= 32_768 else { throw PreviewAnswerError.invalidResponse }
                    self.text += chunk
                case .completed:
                    guard began, !completed else { throw PreviewAnswerError.invalidResponse }
                    completed = true
                case .failed(let code): throw PreviewAnswerError.serverCode(code)
                }
            }
            guard completed else { throw PreviewAnswerError.invalidResponse }
            do { try purpose.validateOutput(self.text, simulated: !persona.isManaged) } catch { throw PreviewAnswerError.invalidResponse }
        }
        task = work
        defer { if generation == current { isStreaming = false; task = nil } }
        do {
            try await work.value
            if generation == current && purpose.savesResponse { onCompleted?(Record(question: input, text: text, purpose: purpose, simulated: !persona.isManaged)) }
        }
        catch {
            guard generation == current else { return }
            message = (error as? PreviewAnswerError)?.localizedDescription ?? PreviewAnswerError.unavailable.localizedDescription
        }
    }

    func cancel() {
        guard isStreaming else { return }
        generation += 1; task?.cancel(); task = nil; isStreaming = false
        message = "Response stopped."
    }

    func clear(notify: Bool = true) {
        generation += 1; task?.cancel(); task = nil; isStreaming = false
        question = ""; submittedQuestion = ""; text = ""; message = nil
        history = []; selectedAnswer = 0
        purpose = .answer; submittedPurpose = .answer; submittedSimulated = true
        if notify { onClear?() }
    }
}
