import Combine
import Foundation
import SwiftUI

@MainActor
final class AutomaticAnswerModel: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var message: String?
    @Published private(set) var reviewText = ""
    @Published private(set) var answered = 0
    private let meter: PreviewMeterModel
    private let answers: PreviewAnswerModel
    private let silenceDelay: Duration
    private let cooldown: Duration
    private var owner: String?, sessionID: String?
    private var buffer = "", pending: String?
    private var seen = Set<String>()
    private var generation = 0
    private var timer: Task<Void,Never>?, worker: Task<Void,Never>?
    private var lastAnswer: ContinuousClock.Instant?
    private var ownsAnswer = false
    private var lastSequence = -1
    init(meter: PreviewMeterModel, answers: PreviewAnswerModel, silenceDelay: Duration = .milliseconds(1300), cooldown: Duration = .seconds(6)) {
        self.meter = meter; self.answers = answers; self.silenceDelay = silenceDelay; self.cooldown = cooldown
    }
    func setEnabled(_ value: Bool) {
        stop()
        guard value, let (persona,session) = meter.activeAnswerContext else { return }
        enabled = true; owner = persona.storageKey; sessionID = session.id
        message = "Listening for clear questions on Them. Up to six automatic answers per enable; uncertain speech needs review."
    }
    func receive(_ transcript: PreviewAudioTranscript, persona: PreviewPersona, session: PreviewMeterSession) {
        guard enabled, persona.storageKey == owner, session.id == sessionID, transcript.channel == .them,
              transcript.sequence > lastSequence,
              (try? transcript.validated(channel:.them,sequence:transcript.sequence,expectedSimulated:!persona.isManaged)) != nil else { return }
        // Sample STT is intentionally never treated as actual speech.
        guard !transcript.simulated else { message = "Sample transcription does not trigger automatic answers."; return }
        lastSequence = transcript.sequence
        let part = transcript.text.trimmingCharacters(in:.whitespacesAndNewlines)
        if !part.isEmpty {
            buffer += (buffer.isEmpty ? "" : " ") + part
            guard buffer.utf16.count <= 4000 else { buffer = ""; pending = nil; timer?.cancel(); message = "Speech input limit reached; type or review a shorter question."; return }
        }
        timer?.cancel()
        let current = generation
        timer = Task { [weak self] in
            guard let self else { return }
            if !part.isEmpty { do { try await Task.sleep(for:self.silenceDelay) } catch { return } }
            guard current == self.generation, self.enabled else { return }
            self.flush()
        }
    }
    private func flush() {
        let candidate = buffer.trimmingCharacters(in:.whitespacesAndNewlines); buffer = ""
        guard !candidate.isEmpty else { return }
        switch QuestionDetector.classify(candidate) {
        case .statement: message = "Non-question speech ignored."; return
        case .uncertain: reviewText = candidate; message = "Uncertain question. Review it manually; no classifier call was made."; return
        case .question: break
        }
        let key = MeetingScreenText.normalized(candidate)
        guard !seen.contains(key) else { message = "Repeated question ignored."; return }
        pending = candidate // Latest-only queue; never grows with capture duration.
        guard worker == nil else { return }
        let current = generation
        worker = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == current { self.worker = nil } }
            while self.generation == current, self.enabled, self.pending != nil {
                let deadline = ContinuousClock.now.advanced(by:.seconds(9))
                while self.answers.isStreaming || self.meter.isBusy || (self.lastAnswer.map { ContinuousClock.now - $0 < self.cooldown } ?? false) {
                    guard !Task.isCancelled, self.generation == current, self.enabled,
                          ContinuousClock.now < deadline, !self.meter.needsRecovery else { return }
                    do { try await Task.sleep(for:.milliseconds(50)) } catch { return }
                }
                guard !Task.isCancelled, self.generation == current, self.enabled,
                      let (persona,session) = self.meter.activeAnswerContext,
                      persona.storageKey == self.owner, session.id == self.sessionID,
                      let question = self.pending else { self.stop(); return }
                self.pending = nil
                let key = MeetingScreenText.normalized(question)
                if self.seen.contains(key) { continue }
                guard self.answered < 6 else { self.stop(); self.message = "Automatic answer cap reached. Re-enable explicitly if needed."; return }
                self.seen.insert(key); self.answered += 1; self.lastAnswer = .now
                self.answers.question = question
                self.ownsAnswer = true
                await self.answers.ask(context:(persona,session))
                guard self.generation == current else { return }
                self.ownsAnswer = false
                if self.answers.message != nil { self.stop(); self.message = "Automatic answer stopped after an error. Recover the session and re-enable explicitly."; return }
                self.message = "Automatic answer completed."
            }
        }
    }
    func stop() {
        if ownsAnswer { answers.cancel() }; ownsAnswer = false
        generation += 1; enabled = false; timer?.cancel(); worker?.cancel(); timer = nil; worker = nil
        buffer = ""; pending = nil; seen = []; owner = nil; sessionID = nil; lastAnswer = nil
        reviewText = ""; answered = 0; message = nil
        lastSequence = -1
    }
}

struct AutomaticAnswerPanel: View {
    @ObservedObject var model: AutomaticAnswerModel
    @ObservedObject var meter: PreviewMeterModel
    let review: (String) -> Void
    var body: some View {
        DisclosureGroup("Automatic spoken questions") {
            VStack(alignment:.leading,spacing:6) {
                Toggle("Answer clear questions from Them",isOn:Binding(get:{model.enabled},set:model.setEnabled))
                    .disabled(!model.enabled && meter.activeAnswerContext == nil)
                Text("Off by default. Enable after capture starts. Uses local question detection, a latest-only queue, a six-second cooldown and six answers per enable. Pause, stop, capture end or account change turns it off. Uncertain speech stays for review.").font(.caption).foregroundStyle(.secondary)
                if let message = model.message { Text(message).font(.caption) }
                if !model.reviewText.isEmpty { Button("Review uncertain speech") { review(model.reviewText) } }
            }.padding(.top,5)
        }
    }
}
