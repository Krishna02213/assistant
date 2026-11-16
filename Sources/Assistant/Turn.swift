import Foundation

/// How long to wait after the interviewer stops talking before treating the turn as finished.
enum TriggerSensitivity: String, CaseIterable {
    case snappy, balanced, cautious

    var completeHold: TimeInterval {
        switch self {
        case .snappy: return 0.35
        case .balanced: return 0.8
        case .cautious: return 1.4
        }
    }

    /// Used when the sentence sounds unfinished ("so how would you...").
    var incompleteHold: TimeInterval {
        switch self {
        case .snappy: return 2.5
        case .balanced: return 4
        case .cautious: return 6
        }
    }
}

enum TurnIntent: String {
    case complete, incomplete, notQuestion = "not_question"
}

/// Decides when the interviewer has finished asking. Pure and clock-injected, so pauses are testable.
///
/// A pause starts a hidden draft (`speculate`) so the answer is ready the moment the hold ends. If they
/// resume, the draft is dropped unseen. Only `commit` shows anything to the user.
struct TurnEngine {
    enum Action: Equatable {
        case speculate(String)
        case cancelSpeculation
        case commit(String)
        case classify(id: Int, text: String)
        case retractAnswer
    }

    var sensitivity = TriggerSensitivity.balanced
    var autoAnswer = true
    private(set) var turn = ""
    private(set) var lastSpeechEnd: Date?
    private var deadline: Date?
    private var speculating = false
    private var answeredAt: Date?
    private var classifyID = 0
    private var evaluatedTurn: String?
    private var turnIsContextOnly = false
    private var audioActiveSince: Date?
    private var lastAudioAt: Date?
    private var speaking = false
    private let audioThreshold: Float = 0.06
    private let audioMinimumSpeech: TimeInterval = 0.2
    /// Long enough for the transcript of what they just said to arrive first.
    private let audioQuietDelay: TimeInterval = 1.2
    /// After showing an answer, further speech within this window means the question wasn't finished.
    private let extendWindow: TimeInterval = 3

    /// Audio level from the call. It reacts well before any transcript text, so it catches them resuming mid-pause.
    mutating func audio(level: Float, at now: Date) -> [Action] {
        guard level >= audioThreshold else {
            audioActiveSince = nil
            guard speaking, let last = lastAudioAt, now.timeIntervalSince(last) >= audioQuietDelay else { return [] }
            speaking = false
            return themEndOfSpeech(at: now)
        }
        let since = audioActiveSince ?? now
        audioActiveSince = since
        guard now.timeIntervalSince(since) >= audioMinimumSpeech else { return [] }
        lastAudioAt = now
        speaking = true
        return deadline != nil ? interrupted() : []
    }

    mutating func themInterim(_ text: String, at now: Date) -> [Action] {
        if QuestionDetector.isAcknowledgement(text) || QuestionDetector.wordsOf(text).count < 2 { return [] }
        // A visible answer only changes on final text: partial words are too unreliable to withdraw it.
        return interrupted()
    }

    mutating func themFinal(_ text: String, at now: Date) -> [Action] {
        guard !text.isEmpty, !QuestionDetector.isAcknowledgement(text) else { return [] }
        var actions: [Action] = []
        if let answeredAt {
            if now.timeIntervalSince(answeredAt) < extendWindow, QuestionDetector.wordsOf(text).count >= 3 {
                actions.append(.retractAnswer)
            } else {
                turn = ""
            }
            self.answeredAt = nil
        }
        actions += interrupted()
        // Narration stays in the transcript for context but isn't part of the next question.
        if turnIsContextOnly {
            turn = ""
            turnIsContextOnly = false
        }
        turn += (turn.isEmpty ? "" : " ") + text
        return actions
    }

    /// The speech recogniser detected silence.
    mutating func themEndOfSpeech(at now: Date) -> [Action] {
        guard !turn.isEmpty, answeredAt == nil, deadline == nil else { return [] }
        // Still audibly talking: `audio` re-evaluates once they stop.
        if let last = lastAudioAt, now.timeIntervalSince(last) < 0.15 { return [] }
        lastSpeechEnd = recentAudioEnd(at: now)
        // The recogniser can signal silence twice for one utterance.
        guard autoAnswer, turn != evaluatedTurn else { return [] }
        evaluatedTurn = turn
        switch QuestionDetector.classify(turn) {
        case .question:
            return arm(TurnEngine.looksIncomplete(turn) ? .incomplete : .complete, at: now)
        case .statement:
            turnIsContextOnly = true
            return []
        case .uncertain:
            classifyID += 1
            return [.classify(id: classifyID, text: turn)]
        }
    }

    mutating func classified(id: Int, intent: TurnIntent, at now: Date) -> [Action] {
        guard id == classifyID, answeredAt == nil, autoAnswer else { return [] }
        // A setup with no question yet stays in the turn for the question that may follow. There's nothing to answer until then.
        if intent == .incomplete { return [] }
        return arm(intent, at: now)
    }

    /// The candidate has started replying, so they no longer need an answer to appear.
    mutating func meSpoke(wordCount: Int) -> [Action] {
        guard wordCount >= 4 else { return [] }
        let actions = interrupted()
        turn = ""
        turnIsContextOnly = false
        answeredAt = nil
        lastSpeechEnd = nil
        return actions
    }

    mutating func tick(at now: Date) -> [Action] {
        guard let deadline, now >= deadline else { return [] }
        self.deadline = nil
        speculating = false
        answeredAt = now
        return [.commit(turn)]
    }

    /// Manual trigger. Returns the text to answer, or nil when nothing has been heard.
    mutating func manualCommit(interim: String, fallback: String?, at now: Date) -> String? {
        var text = [turn, interim].filter { !$0.isEmpty }.joined(separator: " ")
        if text.isEmpty { text = fallback ?? "" }
        guard !text.isEmpty else { return nil }
        deadline = nil
        speculating = false
        classifyID += 1
        turn = text
        answeredAt = now
        lastSpeechEnd = lastSpeechEnd ?? now
        return text
    }

    mutating func setAutoAnswer(_ enabled: Bool) -> [Action] {
        autoAnswer = enabled
        return enabled ? [] : interrupted()
    }

    private mutating func arm(_ intent: TurnIntent, at now: Date) -> [Action] {
        switch intent {
        case .notQuestion:
            turnIsContextOnly = true
            return []
        case .incomplete:
            deadline = recentAudioEnd(at: now).addingTimeInterval(sensitivity.incompleteHold)
            return []
        case .complete:
            // The pause began when their audio stopped, which is before the transcript arrived.
            deadline = recentAudioEnd(at: now).addingTimeInterval(sensitivity.completeHold)
            speculating = true
            return [.speculate(turn)]
        }
    }

    private func recentAudioEnd(at now: Date) -> Date {
        guard let last = lastAudioAt, now.timeIntervalSince(last) < 2.5 else { return now }
        return last
    }

    private mutating func interrupted() -> [Action] {
        deadline = nil
        evaluatedTurn = nil
        classifyID += 1
        guard speculating else { return [] }
        speculating = false
        return [.cancelSpeculation]
    }

    private static let danglingWords: Set<String> = [
        "and", "or", "but", "so", "the", "a", "an", "um", "uh", "like", "because", "if", "to", "of", "with",
        "for", "that", "your", "you", "how", "what", "which", "when", "then", "in", "on", "at", "is", "are",
        "would", "could", "can", "do", "does", "we", "our", "my", "about", "from", "as", "by", "let's", "say",
    ]

    private static let unfinishedEvenWithQuestionMark: Set<String> = [
        "you", "would", "could", "can", "do", "does", "how", "what", "which", "when", "the", "a", "an", "and", "or", "so", "if",
    ]

    static func looksIncomplete(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = QuestionDetector.wordsOf(trimmed.lowercased()).last else { return true }
        // Recognisers add "?" at a pause, so "how would you?" is still unfinished, but "what is it for?" isn't.
        if trimmed.hasSuffix("?") { return unfinishedEvenWithQuestionMark.contains(last) }
        return danglingWords.contains(last)
    }
}
