import Foundation

// MARK: - Live transcription

enum SpeechProvider: String, CaseIterable {
    case deepgram, assemblyAI

    static var selected: SpeechProvider {
        SpeechProvider(rawValue: UserDefaults.standard.string(forKey: Settings.speechProvider) ?? "") ?? .assemblyAI
    }

    var key: String {
        switch self {
        case .deepgram: return Keys.deepgram
        case .assemblyAI: return Keys.assemblyAI
        }
    }

    var name: String {
        switch self {
        case .deepgram: return "Deepgram"
        case .assemblyAI: return "AssemblyAI"
        }
    }
}

/// One live transcription socket. Reconnects with backoff and resends audio buffered during the gap.
final class TranscriptionStream {
    /// Bias Nova-3 towards vocabulary that general models commonly mishear.
    static let keyterms = [
        "Kubernetes", "kubectl", "etcd", "Istio", "Envoy", "Helm", "ArgoCD", "Terraform", "Ansible",
        "Prometheus", "Grafana", "Datadog", "PagerDuty", "OpenTelemetry", "SLO", "SLI", "SRE", "DevOps",
        "CrashLoopBackOff", "OOMKilled", "nginx", "Kafka", "Redis", "PostgreSQL", "systemd", "cgroups",
        "eBPF", "strace", "tcpdump", "CI/CD", "IAM", "VPC", "EKS", "GKE", "idempotent", "Raft", "quorum",
    ]

    private let provider: SpeechProvider
    private let apiKey: String
    private var assemblyParser = AssemblyAIParser()
    private let language: String
    private let diarize: Bool
    private let endpointingMs: Int
    private let onEvent: (DeepgramEvent) -> Void
    private let onStatus: (String?) -> Void
    private let queue = DispatchQueue(label: "assistant.deepgram")

    private var task: URLSessionWebSocketTask?
    private var keepAlive: DispatchSourceTimer?
    private var pending = Data()
    private var connected = false
    private var closed = false
    private var attempts = 0

    private let chunkBytes = 3_200          // 100 ms
    private let maxBufferedBytes = 320_000  // 10 s

    init(provider: SpeechProvider, language: String, diarize: Bool, endpointingMs: Int,
         onEvent: @escaping (DeepgramEvent) -> Void, onStatus: @escaping (String?) -> Void) {
        self.provider = provider
        self.apiKey = provider.key
        self.language = language
        self.diarize = diarize
        self.endpointingMs = endpointingMs
        self.onEvent = onEvent
        self.onStatus = onStatus
    }

    func start() { queue.async { self.connect() } }

    func send(_ pcm: Data) {
        queue.async {
            guard !self.closed else { return }
            self.pending.append(pcm)
            if self.pending.count > self.maxBufferedBytes {
                self.pending.removeFirst(self.pending.count - self.maxBufferedBytes)
            }
            self.flush()
        }
    }

    func stop() {
        queue.async {
            self.closed = true
            self.connected = false
            self.pending.removeAll()
            self.keepAlive?.cancel()
            let close = self.provider == .deepgram ? #"{"type":"CloseStream"}"# : #"{"type":"Terminate"}"#
            self.task?.send(.string(close)) { _ in }
            self.queue.asyncAfter(deadline: .now() + 1) { self.task?.cancel(with: .normalClosure, reason: nil) }
        }
    }

    private func connect() {
        guard !closed else { return }
        let task = URLSession.shared.webSocketTask(with: provider == .deepgram ? deepgramRequest() : assemblyAIRequest())
        self.task = task
        task.resume()
        connected = true
        receive(on: task)
        if provider == .deepgram { startKeepAlive() }
        flush()
    }

    private func assemblyAIRequest() -> URLRequest {
        var components = URLComponents(string: "wss://streaming.assemblyai.com/v3/ws")!
        let terms = (try? JSONSerialization.data(withJSONObject: Self.keyterms)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        var items: [URLQueryItem] = [
            .init(name: "speech_model", value: "universal-3-6-pro"),
            .init(name: "encoding", value: "pcm_s16le"),
            .init(name: "sample_rate", value: "16000"),
            .init(name: "keyterms_prompt", value: terms),
            .init(name: "min_turn_silence", value: String(endpointingMs)),
        ]
        if diarize { items.append(.init(name: "speaker_labels", value: "true")) }
        if language == "multi" { items.append(.init(name: "language_detection", value: "true")) }
        components.queryItems = items
        // URLComponents leaves "+" alone, but the keyterm JSON contains characters the server must see encoded.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!)
        request.setValue(apiKey, forHTTPHeaderField: "Authorization")
        return request
    }

    private func deepgramRequest() -> URLRequest {
        var components = URLComponents(string: "wss://api.deepgram.com/v1/listen")!
        var items: [URLQueryItem] = [
            .init(name: "model", value: "nova-3"),
            .init(name: "language", value: language),
            .init(name: "encoding", value: "linear16"),
            .init(name: "sample_rate", value: "16000"),
            .init(name: "channels", value: "1"),
            .init(name: "smart_format", value: "true"),
            .init(name: "interim_results", value: "true"),
            .init(name: "endpointing", value: String(endpointingMs)),
            .init(name: "utterance_end_ms", value: "1200"),
            .init(name: "diarize", value: diarize ? "true" : "false"),
        ]
        items += Self.keyterms.map { .init(name: "keyterm", value: $0) }
        components.queryItems = items

        var request = URLRequest(url: components.url!)
        request.setValue("Token \(apiKey)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func flush() {
        guard connected, let task else { return }
        while pending.count >= chunkBytes {
            let chunk = pending.prefix(chunkBytes)
            pending.removeFirst(chunk.count)
            task.send(.data(Data(chunk))) { [weak self] error in
                if error != nil { self?.queue.async { self?.handleDrop(task, error) } }
            }
        }
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard !self.closed, task === self.task else { return }
                switch result {
                case .failure(let error):
                    self.handleDrop(task, error)
                case .success(let message):
                    if self.attempts > 0 {
                        self.attempts = 0
                        self.onStatus(nil)
                    }
                    var data: Data?
                    switch message {
                    case .data(let d): data = d
                    case .string(let s): data = s.data(using: .utf8)
                    @unknown default: break
                    }
                    if let data {
                        let event = self.provider == .deepgram ? DeepgramParser.parse(data) : self.assemblyParser.parse(data)
                        if let event { self.onEvent(event) }
                    }
                    self.receive(on: task)
                }
            }
        }
    }

    private func handleDrop(_ dropped: URLSessionWebSocketTask, _ error: Error?) {
        guard dropped === task, connected, !closed else { return }
        connected = false
        keepAlive?.cancel()
        attempts += 1
        var detail = error?.localizedDescription ?? "disconnected"
        if let http = dropped.response as? HTTPURLResponse, http.statusCode == 401 {
            onStatus("\(provider.name) rejected the API key")
            return
        } else if let http = dropped.response as? HTTPURLResponse, http.statusCode >= 400 {
            detail = "HTTP \(http.statusCode)"
        }
        onStatus("Transcription reconnecting (\(detail))")
        queue.asyncAfter(deadline: .now() + min(8, 0.5 * pow(2, Double(attempts - 1)))) { self.connect() }
    }

    private func startKeepAlive() {
        keepAlive?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            self?.task?.send(.string(#"{"type":"KeepAlive"}"#)) { _ in }
        }
        timer.resume()
        keepAlive = timer
    }
}

// MARK: - Claude

struct ClaudeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class ClaudeClient {
    private let apiKey: String
    private let endpoint: URL

    init(apiKey: String) {
        self.apiKey = apiKey
        let override = PersonalKeyMode.enabled ? nil : ProcessInfo.processInfo.environment["ASSISTANT_ANTHROPIC_URL"]
        endpoint = URL(string: override ?? "https://api.anthropic.com/v1/messages")!
    }

    /// Streams answer text. Server-side fallback lets another model finish if a safety classifier declines.
    /// Fastest thinking setting each model accepts. Opus 5.5 can't turn thinking off, so it stays adaptive.
    static func fastThinking(for model: String) -> [String: Any]? {
        switch model {
        case "claude-sonnet-5-5": return ["type": "between_tools"]
        case "claude-haiku-5-5": return ["type": "disabled"]
        default: return nil
        }
    }

    private static func cachedSystem(_ system: String) -> [[String: Any]] {
        // The hour-long lifetime keeps the resume cached through long gaps between questions.
        [["type": "text", "text": system, "cache_control": ["type": "ephemeral", "ttl": "1h"]]]
    }

    /// Writes the resume and instructions to Claude's cache and opens the connection, so the first real
    /// question doesn't pay for either. It generates nothing and has no answer to read.
    func prewarm(model: String, effort: String, system: String, thinking: [String: Any]?) async throws {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 0,
            "output_config": ["effort": effort],
            "system": Self.cachedSystem(system),
            "messages": [["role": "user", "content": "Ready."]],
        ]
        if let thinking { body["thinking"] = thinking }
        let (data, response) = try await URLSession.shared.data(for: makeRequest(body: body, beta: nil, timeout: 10))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ClaudeError(message: Self.describe(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data))
        }
    }

    func stream(model: String, effort: String, system: String, user: String,
                imageJPEGBase64: String? = nil, thinking: [String: Any]? = nil,
                onCacheRead: (@Sendable (Int) -> Void)? = nil) -> AsyncThrowingStream<String, Error> {
        var content: Any = user
        if let imageJPEGBase64 {
            content = [
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": imageJPEGBase64]],
                ["type": "text", "text": user],
            ] as [[String: Any]]
        }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 8000,
            "stream": true,
            "output_config": ["effort": effort],
            "system": Self.cachedSystem(system),
            "messages": [["role": "user", "content": content]],
        ]
        if let thinking { body["thinking"] = thinking }
        var beta: String?
        if model != "claude-haiku-5-5" {
            body["fallbacks"] = "default"
            beta = "server-side-fallback-2026-07-01"
        }
        let request = makeRequest(body: body, beta: beta, timeout: 60)

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var data = Data()
                        for try await byte in bytes { data.append(byte) }
                        throw ClaudeError(message: Self.describe(status: http.statusCode, body: data))
                    }
                    for try await line in bytes.lines {
                        if let onCacheRead, line.contains("message_start"), let tokens = ClaudeStreamParser.cacheRead(line: line) {
                            onCacheRead(tokens)
                        }
                        switch ClaudeStreamParser.parse(line: line) {
                        case .text(let text): continuation.yield(text)
                        case .stop(let reason) where reason == "refusal":
                            throw ClaudeError(message: "The model declined this one")
                        case .error(let message): throw ClaudeError(message: message)
                        default: break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Fast check for utterances the local heuristics can't decide.
    func intent(of utterance: String, context: String) async throws -> TurnIntent {
        let body: [String: Any] = [
            "model": "claude-haiku-5-5",
            "max_tokens": 256,
            "thinking": ["type": "disabled"],
            "output_config": [
                "effort": "low",
                "format": [
                    "type": "json_schema",
                    "schema": [
                        "type": "object",
                        "properties": ["intent": ["type": "string", "enum": ["complete", "incomplete", "not_question"]]],
                        "required": ["intent"],
                        "additionalProperties": false,
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
            "system": """
            You read live speech from a technical interviewer, in English, Hindi or a mix, and decide if the \
            candidate needs help answering. Use "complete" when the latest utterance asks an interview question \
            or sets a task and is finished: technical topics, the candidate's experience, background or education, \
            including indirect prompts such as "I'm curious how you handled scaling". Use "incomplete" when it is \
            building towards such a question that hasn't been asked yet, such as a scenario setup ("Suppose you \
            have 100 nodes and the API server gets slow") or a sentence that trails off. Use "not_question" for \
            everything else: narration, company background, acknowledgements, reactions, logistics, and casual \
            personal chat, even when phrased as a question ("are we playing badminton tomorrow?", "how was your \
            day?", "बढ़िया है ना?"), and talk about the call itself or instructions to try something ("अब बताओ", \
            "try one more question", "should I ask first?"). A fragment that names no topic isn't "complete", except \
            a short follow-up right after a technical question or answer ("why?", "and if that fails?", "how so?"), \
            which is "complete". \
            Speech recognition can garble words. When unsure, use "not_question".
            """,
            "messages": [["role": "user", "content": "Recent conversation:\n\(context)\n\nLatest utterance:\n\(utterance)"]],
        ]
        let (data, response) = try await URLSession.shared.data(for: makeRequest(body: body, beta: nil, timeout: 4))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ClaudeError(message: Self.describe(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["stop_reason"] as? String != "refusal",
              let blocks = json["content"] as? [[String: Any]],
              let text = blocks.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let parsed = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let raw = parsed["intent"] as? String, let intent = TurnIntent(rawValue: raw) else {
            throw ClaudeError(message: "Unexpected classifier response")
        }
        return intent
    }

    private func makeRequest(body: [String: Any], beta: String?, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if let beta { request.setValue(beta, forHTTPHeaderField: "anthropic-beta") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func describe(status: Int, body: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
           let error = json["error"] as? [String: Any], let message = error["message"] as? String {
            return "Claude \(status): \(message)"
        }
        return "Claude HTTP \(status)"
    }
}
