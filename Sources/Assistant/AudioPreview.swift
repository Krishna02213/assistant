import Combine
import Foundation

enum PreviewAudioChannel: String, Codable, CaseIterable { case me, them }
enum PreviewAudioError: LocalizedError {
    case inactive, invalid, limited, busy, unavailable
    var errorDescription: String? {
        switch self {
        case .inactive: return "Start or resume session time before sending audio."
        case .invalid: return "The local audio response was invalid."
        case .limited: return "The local audio queue or frame limit was reached."
        case .busy: return "An earlier audio chunk is still running. Recover with a new explicit test after it finishes."
        case .unavailable: return "Audio test failed. Pending frames were discarded; retry explicitly to recover sequences."
        }
    }
}
struct PreviewAudioStatus: Decodable {
    struct Channel: Decodable { let channel: PreviewAudioChannel; let next_sequence: Int; let running: Bool }
    let simulated: Bool
    let format: String
    let channels: [Channel]
    func validated(expectedSimulated: Bool = true) throws -> Self {
        guard simulated == expectedSimulated, format == "pcm_s16le_16000_mono", channels.count == 2,
              Set(channels.map(\.channel)).count == 2,
              channels.allSatisfy({ (0...9_999_999).contains($0.next_sequence) }) else { throw PreviewAudioError.invalid }
        return self
    }
}
struct PreviewAudioTranscript: Decodable, Identifiable {
    let request_id: String
    let channel: PreviewAudioChannel
    let sequence: Int
    let text: String
    let final: Bool
    let simulated: Bool
    let format: String
    let billing: String
    var id: String { request_id }
    func validated(channel: PreviewAudioChannel, sequence: Int, expectedSimulated: Bool = true) throws -> Self {
        guard self.channel == channel, self.sequence == sequence, UUID(uuidString: request_id) != nil,
              final, simulated == expectedSimulated, format == "pcm_s16le_16000_mono", billing == "active_session_time",
              text.utf8.count <= 2000 else { throw PreviewAudioError.invalid }
        return self
    }
}
struct PreviewAudioQueue {
    private var frames: [PreviewAudioChannel: [Data]] = [:]
    var count: Int { frames.values.reduce(0) { $0 + $1.count } }
    var bytes: Int { frames.values.flatMap { $0 }.reduce(0) { $0 + $1.count } }
    mutating func append(_ data: Data, channel: PreviewAudioChannel) throws {
        guard (2...32_000).contains(data.count), data.count % 2 == 0 else { throw PreviewAudioError.invalid }
        guard (frames[channel]?.count ?? 0) < 2, bytes + data.count <= 128_000 else { throw PreviewAudioError.limited }
        frames[channel, default: []].append(data)
    }
    mutating func pop(_ channel: PreviewAudioChannel) -> Data? {
        guard frames[channel]?.isEmpty == false else { return nil }
        return frames[channel]!.removeFirst()
    }
    mutating func clear() { frames = [:] }
}

@MainActor
protocol PreviewAudioService {
    func audioStatus(_ persona: PreviewPersona, session: PreviewMeterSession) async throws -> PreviewAudioStatus
    func sendAudio(_ persona: PreviewPersona, session: PreviewMeterSession, channel: PreviewAudioChannel,
                   sequence: Int, pcm: Data, key: String) async throws -> PreviewAudioTranscript
}

@MainActor
final class PreviewAudioModel: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var transcripts: [PreviewAudioTranscript] = []
    @Published private(set) var message: String?
    private let service: (any PreviewAudioService)?
    private var queue = PreviewAudioQueue()
    private var generation = 0
    private var operation: Task<Void, Never>?
    init(service: (any PreviewAudioService)?) { self.service = service }

    @discardableResult
    func sendSilencePair(context: @escaping @MainActor () -> (PreviewPersona, PreviewMeterSession)?) -> Task<Void, Never> {
        guard !isRunning else { return Task {} }
        let current = generation
        isRunning = true; message = nil
        let job = Task {
            defer { if generation == current { isRunning = false; operation = nil; queue.clear() } }
            guard generation == current else { return }
            do {
                guard let (persona, session) = context(), session.state == .active, let service else { throw PreviewAudioError.inactive }
                let status = try await service.audioStatus(persona, session: session).validated(expectedSimulated: !persona.isManaged)
                guard current == generation else { return }
                try Task.checkCancellation()
                guard status.channels.allSatisfy({ !$0.running }) else { throw PreviewAudioError.busy }
                // No device is opened: exactly 100 ms generated silence per source.
                for channel in PreviewAudioChannel.allCases { try queue.append(Data(repeating: 0, count: 3200), channel: channel) }
                let me = status.channels.first { $0.channel == .me }!.next_sequence
                let them = status.channels.first { $0.channel == .them }!.next_sequence
                async let mine = sendChannel(.me, sequence: me, persona: persona, session: session, current: current, service: service)
                async let theirs = sendChannel(.them, sequence: them, persona: persona, session: session, current: current, service: service)
                let result = try await (mine, theirs)
                guard generation == current else { return }
                transcripts.append(contentsOf: result.0 + result.1)
                transcripts = Array(transcripts.suffix(20))
                message = persona.isManaged ? "Generated silence sent to the configured transcription provider. No audio device was opened." : "Two generated-silence fixtures completed. No audio device or transcription provider was used."
            } catch {
                guard generation == current else { return }
                message = (error as? PreviewAudioError)?.localizedDescription ?? PreviewAudioError.unavailable.localizedDescription
            }
        }
        operation = job
        return job
    }

    private func sendChannel(_ channel: PreviewAudioChannel, sequence: Int, persona: PreviewPersona,
        session: PreviewMeterSession, current: Int, service: any PreviewAudioService) async throws -> [PreviewAudioTranscript] {
        var next = sequence
        var results: [PreviewAudioTranscript] = []
        while current == generation, let frame = queue.pop(channel) {
            try Task.checkCancellation()
            let result = try await service.sendAudio(persona, session: session, channel: channel, sequence: next,
                                                     pcm: frame, key: UUID().uuidString)
            guard current == generation else { throw CancellationError() }
            results.append(try result.validated(channel: channel, sequence: next, expectedSimulated: !persona.isManaged)); next += 1
        }
        try Task.checkCancellation()
        return results
    }
    func stop(clear: Bool = false) {
        let wasRunning = isRunning
        generation += 1; operation?.cancel(); operation = nil; queue.clear(); isRunning = false
        if clear { transcripts = []; message = nil }
        else if wasRunning { message = "Audio fixtures stopped. Pause/Stop controls the session timer." }
    }
}
