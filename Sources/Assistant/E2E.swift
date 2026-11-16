import Foundation

/// `--replay transcript.md` runs a saved session's transcript through the turn engine and the live
/// classifier on a simulated clock, and prints every answer it would show.
enum Replay {
    static func run(path: String) async {
        let client = ClaudeClient(apiKey: Keys.anthropic)
        let text = (try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)) ?? ""
        var engine = TurnEngine()
        var context: [String] = []
        var shown = 0, withdrawn = 0, classified = 0
        let base = Date(timeIntervalSince1970: 1_000_000)
        var clock = 0.0
        var firstTime: Double?

        func handle(_ actions: [TurnEngine.Action], at time: Double) async {
            for action in actions {
                switch action {
                case .commit(let question):
                    shown += 1
                    print("SHOW  \(stamp(time)) \(question.prefix(170))")
                case .retractAnswer:
                    withdrawn += 1
                    print("WITHDRAW \(stamp(time))")
                case .classify(let id, let question):
                    classified += 1
                    let intent = (try? await client.intent(of: question, context: context.suffix(8).joined(separator: "\n"))) ?? .notQuestion
                    await handle(engine.classified(id: id, intent: intent, at: base.addingTimeInterval(time)), at: time)
                case .speculate, .cancelSpeculation:
                    break
                }
            }
        }

        for line in text.split(separator: "\n") {
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let parts = line[line.index(after: line.startIndex)..<close].split(separator: ":").compactMap { Double($0) }
            guard parts.count == 3 else { continue }
            var time = parts[0] * 3600 + parts[1] * 60 + parts[2]
            if time < 12 * 3600 { time += 24 * 3600 } // Sessions can run past midnight.
            let first = firstTime ?? time
            firstTime = first
            time -= first

            while clock + 0.05 <= time {
                clock += 0.05
                await handle(engine.tick(at: base.addingTimeInterval(clock)), at: clock)
            }
            let rest = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard let colon = rest.firstIndex(of: ":") else { continue }
            let speaker = String(rest[..<colon])
            let spoken = rest[rest.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let now = base.addingTimeInterval(time)
            if speaker == "Me" {
                context.append("Me: \(spoken)")
                await handle(engine.meSpoke(wordCount: QuestionDetector.wordsOf(spoken).count), at: time)
            } else {
                if !QuestionDetector.isAcknowledgement(spoken) { context.append("\(speaker): \(spoken)") }
                await handle(engine.themFinal(spoken, at: now), at: time)
                await handle(engine.themEndOfSpeech(at: now), at: time)
            }
        }
        for _ in 0..<200 {
            clock += 0.05
            await handle(engine.tick(at: base.addingTimeInterval(clock)), at: clock)
        }
        print("TOTAL shown=\(shown) withdrawn=\(withdrawn) classifierCalls=\(classified)")
    }

    private static func stamp(_ time: Double) -> String {
        String(format: "%02d:%02d", Int(time) / 60, Int(time) % 60)
    }
}

/// `--e2e file.wav [--deepgram] [--model id]` plays a recording through the real pipeline: live
/// transcription, the turn engine and Claude. Needs no mic, screen permission or audio output.
final class E2ERunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "assistant.e2e")
    private let client = ClaudeClient(apiKey: Keys.anthropic)
    private let system = Prompts.system(profile: Store.profile, job: Store.job)
    private let model: String
    private var engine = TurnEngine()
    private var transcript: [String] = []
    private var start = Date()
    private var draft: Task<Void, Never>?
    private var draftQuestion: String?
    private var draftStartedAt = Date()
    private var firstTokenAt: Date?
    private var shown = false

    init(model: String) {
        self.model = model
    }

    private func log(_ text: String) {
        print(String(format: "[%6.2f] ", Date().timeIntervalSince(start)) + text)
    }

    func run(path: String, provider: SpeechProvider, diarize: Bool) {
        let wav = try! Data(contentsOf: URL(fileURLWithPath: path))
        let dataStart = wav.range(of: Data("data".utf8))!.upperBound + 4
        let pcm = wav[dataStart...]
        let stream = TranscriptionStream(provider: provider, language: "en", diarize: diarize, endpointingMs: 250, onEvent: { [self] event in
            queue.async { self.handle(event) }
        }, onStatus: { [self] in log("status: \($0 ?? "ok")") })
        stream.start()
        start = Date()
        queue.async { self.tick() }

        var offset = pcm.startIndex
        var chunk = 0
        while offset < pcm.endIndex {
            let end = min(offset + 3_200, pcm.endIndex)
            let piece = Data(pcm[offset..<end])
            stream.send(piece)
            let level = pcmLevel(piece)
            queue.async { self.apply(self.engine.audio(level: level, at: Date())) }
            offset = end
            chunk += 1
            // Pacing against the start time avoids the drift that repeated short sleeps build up.
            Thread.sleep(until: start.addingTimeInterval(Double(chunk) * 0.1))
        }
        // Trailing silence lets the endpointer fire, as it would in a real pause. Without audio it never does.
        let silence = Data(count: 3_200)
        for _ in 0..<120 {
            stream.send(silence)
            queue.async { self.apply(self.engine.audio(level: 0, at: Date())) }
            chunk += 1
            Thread.sleep(until: start.addingTimeInterval(Double(chunk) * 0.1))
        }
        stream.stop()
        Thread.sleep(forTimeInterval: 1)
    }

    private func tick() {
        apply(engine.tick(at: Date()))
        queue.asyncAfter(deadline: .now() + 0.05) { self.tick() }
    }

    private func handle(_ event: DeepgramEvent) {
        let now = Date()
        switch event {
        case .interim(let text):
            log("partial: \(text)")
            apply(engine.themInterim(text, at: now))
        case .final(let parts, let speechFinal):
            for part in parts where !part.text.isEmpty {
                log("heard speaker \(part.speaker): \(part.text)")
                transcript.append("Interviewer \(part.speaker + 1): \(part.text)")
                apply(engine.themFinal(part.text, at: now))
            }
            if speechFinal { apply(engine.themEndOfSpeech(at: now)) }
        case .utteranceEnd:
            apply(engine.themEndOfSpeech(at: now))
        }
    }

    private func apply(_ actions: [TurnEngine.Action]) {
        for action in actions {
            switch action {
            case .speculate(let text):
                log("draft started")
                startDraft(text)
            case .cancelSpeculation:
                log("draft dropped, they kept talking")
                cancelDraft()
            case .retractAnswer:
                log("ANSWER WITHDRAWN, they kept talking")
                cancelDraft()
            case .classify(let id, let text):
                log("asking classifier")
                let context = transcript.suffix(8).joined(separator: "\n")
                Task {
                    let intent = (try? await self.client.intent(of: text, context: context)) ?? .notQuestion
                    self.queue.async {
                        self.log("classifier: \(intent.rawValue)")
                        self.apply(self.engine.classified(id: id, intent: intent, at: Date()))
                    }
                }
            case .commit(let text):
                log("SHOW ANSWER for: \(text)")
                if draftQuestion != text { startDraft(text) }
                shown = true
                reportVisible()
            }
        }
    }

    private func reportVisible() {
        guard shown, let firstTokenAt else { return }
        shown = false
        log(String(format: "ANSWER TEXT VISIBLE (Claude first text took %.2fs)", firstTokenAt.timeIntervalSince(draftStartedAt)))
    }

    private func startDraft(_ question: String) {
        cancelDraft()
        draftQuestion = question
        draftStartedAt = Date()
        let user = Prompts.user(transcript: transcript.suffix(40).joined(separator: "\n"), question: question)
        let stream = client.stream(model: model, effort: "low", system: system, user: user)
        draft = Task {
            do {
                for try await _ in stream {
                    guard !Task.isCancelled else { return }
                    self.queue.async {
                        if self.firstTokenAt == nil, self.draftQuestion == question {
                            self.firstTokenAt = Date()
                            self.reportVisible()
                        }
                    }
                }
            } catch {
                if !Task.isCancelled { self.log("claude error: \(error.localizedDescription)") }
            }
        }
    }

    private func cancelDraft() {
        draft?.cancel()
        draft = nil
        draftQuestion = nil
        firstTokenAt = nil
        shown = false
    }
}
