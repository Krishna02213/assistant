import AppKit
import Combine
import Foundation

struct AnswerCard: Identifiable {
    let id = UUID()
    var question: String
    var text = ""
    /// Seconds from the interviewer finishing to the first visible answer text.
    var firstTokenLatency: TimeInterval?
    var error: String?
    var isStreaming = true
    var sections: [AnswerSection] { AnswerParser.parse(text) }
}

/// One Claude stream. It stays hidden until a card is attached, which lets a draft start during a pause.
@MainActor
private final class ActiveAnswer {
    let question: String
    let profile: String
    let started = Date()
    var text = ""
    var firstTokenAt: Date?
    var finished = false
    var error: String?
    var cardID: UUID?
    var speechEnd: Date?
    var reusedDraft = false
    var task: Task<Void, Never>?

    init(question: String) {
        self.question = question
        self.profile = Store.profile
    }
}

@MainActor
final class SessionController: ObservableObject {
    let screenMonitor = MeetingScreenMonitor()
    @Published private(set) var isRunning = false
    @Published private(set) var isStarting = false
    @Published private(set) var callAudioStatus = ""
    private(set) var isSummarizing = false
    @Published private(set) var segments: [TranscriptSegment] = []
    @Published private(set) var interimMe = ""
    @Published private(set) var interimThem = ""
    @Published private(set) var cards: [AnswerCard] = []
    @Published var selectedCard = 0
    @Published var autoDetect = UserDefaults.standard.object(forKey: Settings.autoAnswer) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoDetect, forKey: Settings.autoAnswer)
            apply(engine.setAutoAnswer(autoDetect))
        }
    }
    @Published private(set) var status: String?
    @Published private(set) var micLevel: Float = 0
    @Published private(set) var systemLevel: Float = 0
    @Published var scrollRequest = 0

    private let mic = MicCapture()
    private let system = MeetingAudioCapture()
    private var micStream: TranscriptionStream?
    private var systemStream: TranscriptionStream?
    private var log: SessionLog?
    private var echoGuard = EchoGuard()
    private var systemPrompt = ""
    private var engine = TurnEngine()
    private var ticker: Timer?
    private var active: ActiveAnswer?
    private var classifyTask: Task<Void, Never>?
    private var demoMode = false
    private var soloTest = false
    private var sessionStartedAt = Date()
    private var systemAudioArrived = false
    private var systemAudioAudible = false
    private var showingNoAudioWarning = false
    private var callAudioBlocked = false
    private var sessionID = UUID()
    /// Shorter sessions are tests or false starts, and aren't worth a summary.
    nonisolated static let minimumSegmentsForSummary = 8

    // MARK: Session lifecycle

    func toggle() {
        if isRunning { stop() } else { Task { await start() } }
    }

    func start() async {
        guard !isRunning, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        let provider = SpeechProvider.selected
        guard !provider.key.isEmpty, !Keys.anthropic.isEmpty else {
            status = "Add your API keys in Settings"
            return
        }
        guard await MicCapture.requestPermission() else {
            status = "Allow Microphone in System Settings"
            return
        }
        resetForNewSession()
        let sessionID = self.sessionID
        let defaults = UserDefaults.standard
        let language = defaults.string(forKey: Settings.language) ?? "en"
        let endpointing = defaults.string(forKey: Settings.transcriptionSpeed) == "standard" ? 500 : 250

        soloTest = defaults.bool(forKey: Settings.soloTest)
        let micStream = TranscriptionStream(
            provider: provider, language: language, diarize: soloTest, endpointingMs: endpointing,
            onEvent: { [weak self] event in DispatchQueue.main.async { MainActor.assumeIsolated { if self?.sessionID == sessionID { self?.handleMic(event) } } } },
            onStatus: { [weak self] text in DispatchQueue.main.async { MainActor.assumeIsolated { if self?.sessionID == sessionID { self?.status = text } } } })
        let systemStream = TranscriptionStream(
            provider: provider, language: language, diarize: true, endpointingMs: endpointing,
            onEvent: { [weak self] event in DispatchQueue.main.async { MainActor.assumeIsolated { if self?.sessionID == sessionID { self?.handleSystem(event) } } } },
            onStatus: { [weak self] text in DispatchQueue.main.async { MainActor.assumeIsolated { if self?.sessionID == sessionID { self?.status = text } } } })
        self.micStream = micStream
        self.systemStream = systemStream
        isRunning = true
        micStream.start()
        systemStream.start()

        do {
            try mic.start { [weak self] data, level in
                micStream.send(data)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.sessionID == sessionID else { return }
                        self.micLevel = level
                        if self.soloTest { self.apply(self.engine.audio(level: level, at: Date())) }
                    }
                }
            }
        } catch {
            status = "Microphone failed: \(error.localizedDescription)"
        }
        do {
            try await system.start(handler: { [weak self] data, level in
                systemStream.send(data)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.sessionID == sessionID else { return }
                        self.systemLevel = level
                        self.noteSystemAudio(level: level)
                        if !self.soloTest { self.apply(self.engine.audio(level: level, at: Date())) }
                    }
                }
            }, onFailure: { [weak self] message in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self, self.sessionID == sessionID else { return }
                    self.status = "System audio stopped: \(message)"
                    self.callAudioStatus = "Call audio stopped — restart the session"
                } }
            }, onMode: { [weak self] mode in
                guard let self, self.sessionID == sessionID else { return }
                self.callAudioStatus = "Call audio: \(mode)"
            })
        } catch {
            guard self.sessionID == sessionID else { return }
            status = "Interviewer audio is OFF: \(error.localizedDescription)"
            callAudioBlocked = true
        }
        guard self.sessionID == sessionID, isRunning else { return }
        startTicker()
    }

    private func openPrivacySettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        sessionID = UUID()
        callAudioStatus = ""
        ticker?.invalidate()
        ticker = nil
        classifyTask?.cancel()
        cancelActive()
        mic.stop()
        system.stop()
        micStream?.stop()
        systemStream?.stop()
        micStream = nil
        systemStream = nil
        micLevel = 0
        systemLevel = 0
        interimMe = ""
        interimThem = ""
        if !demoMode { summarize() }
    }

    private func resetForNewSession() {
        segments = []
        cards = []
        selectedCard = 0
        status = nil
        sessionID = UUID()
        callAudioStatus = "Connecting call audio…"
        echoGuard = EchoGuard()
        engine = TurnEngine()
        engine.autoAnswer = autoDetect
        sessionStartedAt = Date()
        systemAudioArrived = false
        systemAudioAudible = false
        showingNoAudioWarning = false
        callAudioBlocked = false
        active?.task?.cancel()
        active = nil
        log = SessionLog()
        systemPrompt = Prompts.system(profile: Store.profile, job: Store.job)
        prewarmClaude()
    }

    private func startTicker() {
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.apply(self.engine.tick(at: Date()))
                self.warnIfNoCallAudio()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func noteSystemAudio(level: Float) {
        systemAudioArrived = true
        guard level >= 0.005 else { return }
        systemAudioAudible = true
        if showingNoAudioWarning {
            showingNoAudioWarning = false
            status = nil
        }
    }

    /// Without this, a session with no call audio looks like it's working but never answers.
    private func warnIfNoCallAudio() {
        guard !demoMode, !soloTest, !callAudioBlocked, !systemAudioAudible, !showingNoAudioWarning, status == nil,
              Date().timeIntervalSince(sessionStartedAt) >= 20 else { return }
        showingNoAudioWarning = true
        // A refused permission looks exactly like silence, so this has to cover both.
        status = "No meeting audio heard. Check the meeting's speaker/output device and Assistant's Screen & System Audio Recording permission, then restart the session."
    }

    // MARK: Transcript events

    private func handleMic(_ event: DeepgramEvent) {
        if soloTest {
            handleSystem(event)
            return
        }
        switch event {
        case .interim(let text):
            interimMe = echoGuard.isEcho(text) ? "" : text
        case .final(let parts, _):
            interimMe = ""
            let text = parts.map(\.text).joined(separator: " ")
            guard !text.isEmpty, !echoGuard.isEcho(text) else { return }
            addSegment(TranscriptSegment(speaker: .me, text: text, date: Date()))
            apply(engine.meSpoke(wordCount: QuestionDetector.wordsOf(text).count))
        case .utteranceEnd:
            interimMe = ""
        }
    }

    private func handleSystem(_ event: DeepgramEvent) {
        let now = Date()
        switch event {
        case .interim(let text):
            interimThem = text
            apply(engine.themInterim(text, at: now))
        case .final(let parts, let speechFinal):
            interimThem = ""
            for part in parts where !part.text.isEmpty && !QuestionDetector.isAcknowledgement(part.text) {
                addSegment(TranscriptSegment(speaker: .interviewer(part.speaker), text: part.text, date: now))
                echoGuard.noteSystem(part.text)
                apply(engine.themFinal(part.text, at: now))
            }
            if speechFinal { endOfSpeech(at: now) }
        case .utteranceEnd:
            interimThem = ""
            endOfSpeech(at: now)
        }
    }

    private func endOfSpeech(at now: Date) {
        let raw = UserDefaults.standard.string(forKey: Settings.triggerSensitivity) ?? ""
        engine.sensitivity = TriggerSensitivity(rawValue: raw) ?? .balanced
        apply(engine.themEndOfSpeech(at: now))
    }

    private func addSegment(_ segment: TranscriptSegment) {
        segments.append(segment)
        log?.append(segment: segment)
    }

    private func apply(_ actions: [TurnEngine.Action]) {
        for action in actions {
            switch action {
            case .speculate(let text):
                startStream(question: text)
            case .cancelSpeculation:
                if active?.cardID == nil { cancelActive() }
            case .commit(let text):
                show(question: text, speechEnd: engine.lastSpeechEnd ?? Date())
            case .classify(let id, let text):
                classify(id: id, text: text)
            case .retractAnswer:
                retract()
            }
        }
    }

    // MARK: Classifier

    private func classify(id: Int, text: String) {
        classifyTask?.cancel()
        if demoMode {
            apply(engine.classified(id: id, intent: .notQuestion, at: Date()))
            return
        }
        let client = ClaudeClient(apiKey: Keys.anthropic)
        let context = recentTranscript(limit: 8)
        classifyTask = Task { [weak self] in
            do {
                let intent = try await client.intent(of: text, context: context)
                guard let self, !Task.isCancelled else { return }
                self.apply(self.engine.classified(id: id, intent: intent, at: Date()))
            } catch {
                // URLSession reports cancellation as URLError, so check the task instead of the error type.
                if Task.isCancelled { return }
                // Stays silent rather than answering a statement. The hotkey still works.
                self?.status = "Question check failed, use ⌘⌥↩: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Manual triggers

    func answerScreenQuestion() {
        let question = screenMonitor.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        guard !Keys.anthropic.isEmpty else {
            status = "Add your Anthropic key under Keys & resume"
            return
        }
        screenMonitor.dismissQuestion()
        ask(question)
    }

    func answerNow() {
        if !screenMonitor.question.isEmpty { answerScreenQuestion(); return }
        let fallback = segments.last(where: { $0.speaker != .me })?.text
        guard let question = engine.manualCommit(interim: interimThem, fallback: fallback, at: Date()) else {
            status = "Nothing heard from the other side yet"
            return
        }
        show(question: question, speechEnd: Date())
    }

    func ask(_ typed: String) {
        guard !Keys.anthropic.isEmpty else { status = "Add your Anthropic key under Keys & resume"; return }
        let question = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !question.isEmpty { show(question: question, speechEnd: Date()) }
    }

    func readScreen() {
        guard !Keys.anthropic.isEmpty else {
            status = "Add your Anthropic key under Keys & resume"
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            openPrivacySettings("Privacy_ScreenCapture")
            status = "To read your screen, turn on Assistant under Screen Recording, then quit and reopen it."
            return
        }
        Task {
            do {
                let image = try await ScreenReader.captureJPEGBase64()
                if systemPrompt.isEmpty {
                    systemPrompt = Prompts.system(profile: Store.profile, job: Store.job)
                }
                show(question: "Reading your screen", speechEnd: Date(), image: image)
            } catch {
                status = "Allow Screen Recording in System Settings, then reopen Assistant"
            }
        }
    }

    // MARK: Answering

    private func startStream(question: String, image: String? = nil) {
        cancelActive()
        let answer = ActiveAnswer(question: question)
        active = answer
        let stream = demoMode ? DemoScript.answerStream() : makeStream(question: question, image: image)
        answer.task = Task { [weak self, weak answer] in
            do {
                for try await chunk in stream {
                    guard let self, let answer, !Task.isCancelled else { return }
                    if answer.firstTokenAt == nil { answer.firstTokenAt = Date() }
                    answer.text += chunk
                    self.sync(answer)
                }
                guard let self, let answer, !Task.isCancelled else { return }
                answer.finished = true
                self.sync(answer)
                if answer.cardID != nil { self.log?.append(question: question, answer: answer.text) }
            } catch {
                guard let self, let answer, !Task.isCancelled else { return }
                answer.finished = true
                answer.error = error.localizedDescription
                self.sync(answer)
            }
        }
    }

    /// Makes an answer visible, reusing the hidden draft when it was for exactly this question.
    private func show(question: String, speechEnd: Date, image: String? = nil) {
        let reused = image == nil && active?.question == question && active?.cardID == nil && active?.error == nil
            && active?.profile == Store.profile
        if !reused { startStream(question: question, image: image) }
        guard let answer = active else { return }

        let card = AnswerCard(question: question)
        answer.cardID = card.id
        answer.speechEnd = speechEnd
        cards.append(card)
        selectedCard = cards.count - 1
        answer.reusedDraft = reused
        sync(answer)
        // A draft that had already finished never logs from its stream task.
        if answer.finished, answer.error == nil { log?.append(question: question, answer: answer.text) }
    }

    private func sync(_ answer: ActiveAnswer) {
        guard let id = answer.cardID, let index = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[index].text = answer.text
        cards[index].isStreaming = !answer.finished
        cards[index].error = answer.error
        if cards[index].firstTokenLatency == nil, answer.firstTokenAt != nil, let speechEnd = answer.speechEnd {
            let latency = Date().timeIntervalSince(speechEnd)
            cards[index].firstTokenLatency = latency
            log?.appendMetric(heardToShown: latency, reusedDraft: answer.reusedDraft,
                              draftFirstToken: answer.firstTokenAt?.timeIntervalSince(answer.started))
        }
    }

    private func retract() {
        guard let answer = active else { return }
        if let id = answer.cardID {
            cards.removeAll { $0.id == id }
            selectedCard = max(0, cards.count - 1)
        }
        cancelActive()
    }

    private func cancelActive() {
        active?.task?.cancel()
        active = nil
    }

    private func makeStream(question: String, image: String?) -> AsyncThrowingStream<String, Error> {
        systemPrompt = Prompts.system(profile: Store.profile, job: Store.job)
        let defaults = UserDefaults.standard
        let question = image == nil ? question : Prompts.readScreen
        let model = defaults.string(forKey: Settings.model) ?? Settings.defaultModel
        return ClaudeClient(apiKey: Keys.anthropic).stream(
            model: model,
            effort: defaults.string(forKey: Settings.effort) ?? Settings.defaultEffort,
            system: systemPrompt,
            user: Prompts.user(transcript: recentTranscript(limit: 40), question: question, previous: earlierAnswers(),
                               style: Prompts.style(format: defaults.string(forKey: Settings.answerFormat),
                                                    length: defaults.string(forKey: Settings.answerLength),
                                                    tone: defaults.string(forKey: Settings.tone))),
            imageJPEGBase64: image, thinking: ClaudeClient.fastThinking(for: model))
    }

    /// The last two answers, so a follow-up can build on what was suggested and not only on what was said.
    /// Only the Short version: enough to link a follow-up, without sending the long form back each time.
    private func earlierAnswers() -> [(question: String, answer: String)] {
        cards.filter { !$0.text.isEmpty }.suffix(2).map { card in
            let blocks = card.sections.first { $0.title == "Short" }?.blocks ?? []
            return (card.question, AnswerParser.spokenLines(blocks).joined(separator: " "))
        }
    }

    private func prewarmClaude() {
        let defaults = UserDefaults.standard
        let model = defaults.string(forKey: Settings.model) ?? Settings.defaultModel
        let effort = defaults.string(forKey: Settings.effort) ?? Settings.defaultEffort
        let client = ClaudeClient(apiKey: Keys.anthropic)
        let system = systemPrompt
        Task { try? await client.prewarm(model: model, effort: effort, system: system, thinking: ClaudeClient.fastThinking(for: model)) }
    }

    private func recentTranscript(limit: Int) -> String {
        segments.suffix(limit).map { "\($0.speaker.label): \($0.text)" }.joined(separator: "\n")
    }

    private func summarize() {
        guard let log, !segments.isEmpty else { return }
        guard !soloTest, segments.count >= Self.minimumSegmentsForSummary else {
            status = "Transcript saved. Too short for a summary."
            return
        }
        let transcript = segments.map { "\($0.speaker.label): \($0.text)" }.joined(separator: "\n")
        let client = ClaudeClient(apiKey: Keys.anthropic)
        let model = UserDefaults.standard.string(forKey: Settings.model) ?? Settings.defaultModel
        status = "Saving summary…"
        isSummarizing = true
        Task { [weak self] in
            defer { self?.isSummarizing = false }
            do {
                var summary = ""
                for try await chunk in client.stream(model: model, effort: "medium", system: Prompts.summary, user: transcript) {
                    summary += chunk
                }
                log.write(summary: summary)
                self?.status = "Session saved with summary"
            } catch {
                self?.status = "Transcript saved. Summary failed: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Navigation

    func showPrevious() { if selectedCard > 0 { selectedCard -= 1 } }
    func showNext() { if selectedCard < cards.count - 1 { selectedCard += 1 } }

    // MARK: Demo, for trying the overlay without keys or audio

    func runDemo() {
        demoMode = true
        isRunning = true
        engine.autoAnswer = true
        startTicker()
        Task {
            for line in DemoScript.lines {
                try? await Task.sleep(for: .milliseconds(line.delayMs))
                let part = DeepgramPart(speaker: line.speaker, text: line.text)
                if line.isMe {
                    handleMic(.final(parts: [part], speechFinal: true))
                } else {
                    handleSystem(.final(parts: [part], speechFinal: true))
                }
            }
        }
    }
}

enum DemoScript {
    static let lines: [(delayMs: Int, isMe: Bool, speaker: Int, text: String)] = [
        (300, false, 0, "Thanks for joining. I lead the platform team here."),
        (300, true, 0, "Great to meet you, thanks for having me today."),
        (300, false, 1, "And I'm on the reliability side, focused on our Kubernetes fleet."),
        (300, false, 1, "Okay, so how would you"),
        (1500, false, 1, "debug a pod stuck in CrashLoopBackOff in production?"),
    ]

    static func answerStream() -> AsyncThrowingStream<String, Error> {
        let reply = """
        ## Short
        - I'd **roll back** first if a recent deploy is hurting users.
        - Then I'd read the **previous container's logs** and **exit code**.
        ## Detailed
        ### Protect users
        - The container keeps exiting and restarts are in **backoff**.
        - If a deploy just went out, I'd **roll back** first.
        ### Find the cause
        - I'd check **pod events** and previous container logs.
        - Exit code 137 usually points to an **OOM kill**.
        - Exit code 1 points to the **application** itself.
        ### Check the setup
        - I'd compare **probes** against real startup time.
        - Then I'd verify **config, secrets** and dependencies.
        ## Notes
        - **CrashLoopBackOff**: a pod status meaning its container keeps exiting, so the kubelet waits longer between restarts.
        - **Kubelet**: the agent on each node that starts containers, runs probes and reports status to the API server.
        - **OOM kill**: the Linux kernel ends a process that exceeds its memory limit, which shows as exit code 137.
        """
        return AsyncThrowingStream { continuation in
            Task {
                for word in reply.split(separator: " ", omittingEmptySubsequences: false) {
                    try? await Task.sleep(for: .milliseconds(12))
                    continuation.yield(String(word) + " ")
                }
                continuation.finish()
            }
        }
    }
}
