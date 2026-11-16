import Foundation

// Pure logic with no audio, network or UI dependencies. Covered by `--selftest`.

enum Speaker: Hashable {
    case me
    case interviewer(Int)

    var label: String {
        switch self {
        case .me: return "Me"
        case .interviewer(let n): return "Interviewer \(n + 1)"
        }
    }
}

struct TranscriptSegment: Identifiable {
    let id = UUID()
    let speaker: Speaker
    let text: String
    let date: Date
}

// MARK: - Question detection

enum Verdict { case question, statement, uncertain }

enum QuestionDetector {
    private static let logistics = [
        "can you hear me", "can you see my screen", "can you see me", "are you able to hear",
        "are you there", "is my screen", "how are you", "how's it going", "how is it going",
        "how is your day", "how's your day", "does that make sense", "is that clear", "is that okay",
        "is that ok", "sounds good", "shall we start", "should we get started", "shall we begin",
        "are you ready", "ready to start", "do you need a minute", "do you need a moment",
        "share your screen", "share my screen", "you're on mute", "you are on mute",
        "how you doing", "how was your", "how have you been",
    ]
    private static let acknowledgements: Set<String> = [
        "okay", "ok", "right", "great", "cool", "nice", "perfect", "thanks", "thank", "got", "gotcha",
        "interesting", "sure", "yes", "yeah", "yep", "no", "mm", "mhm", "hmm", "awesome", "fair", "good",
        "understood", "alright", "exactly", "correct", "wonderful", "excellent", "it", "you", "that",
        "um", "umm", "uh", "uhh", "ah", "ahh", "huh", "hm", "hmm", "mmm", "oh", "er", "erm",
        "हाँ", "हां", "ठीक", "है", "अच्छा", "ओके", "हम्म", "हम", "सही", "बात", "बढ़िया", "जी", "यार", "ना", "नहीं",
    ]
    private static let chineseFillers: Set<Character> = ["嗯", "啊", "那", "喂", "哦", "呃", "唉"]
    private static let fillerPrefixes = [
        "okay", "ok", "so", "right", "alright", "great", "cool", "and", "um", "uh", "well", "now", "yeah",
        "yes", "got it", "perfect", "nice", "thanks", "next", "then", "also", "but", "actually",
    ]
    private static let requests = [
        "tell me", "walk me through", "talk me through", "take me through", "explain", "describe",
        "design", "write a", "write me", "implement", "give me", "give us", "share", "tell us",
        "walk us through", "compare", "debug", "troubleshoot", "define", "list", "name",
    ]
    private static let interrogativePhrases = [
        "how would you", "what would you", "how do you", "how did you", "why would", "why did you",
        "what is the difference", "what's the difference", "what happens", "have you ever", "have you worked",
        "have you used", "can you explain", "can you tell", "can you walk", "can you describe",
        "could you explain", "could you tell", "could you walk", "could you describe", "would you mind explaining",
        "can you elaborate", "could you elaborate", "can you introduce", "could you introduce", "difference between",
        "what are your", "i'd like you to", "i would like you to", "i want you to", "i'd love to hear",
        "i would love to hear", "curious how you", "curious what you", "curious about how",
    ]
    private static let questionStarts: Set<String> = [
        "what", "what's", "whats", "why", "how", "how's", "when", "where", "which", "who", "whose",
        "is", "are", "was", "were", "do", "does", "did", "can", "could", "would", "should", "will",
        "have", "has", "had",
    ]
    /// "Design is a big part of our culture" uses the request verb as a noun.
    private static let nounFollowers: Set<String> = ["is", "are", "was", "team", "teams", "review", "reviews"]

    static func classify(_ raw: String) -> Verdict {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty, !isAcknowledgement(text) else { return .statement }
        // These rules only understand English, so other languages and mixed speech go to the classifier.
        if mostlyNonLatin(text) { return .uncertain }

        let sentences = text
            .split(whereSeparator: { ".!?".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var askedLogistics = false
        var soundsLikeQuestion = false
        let marks = sentencesEndingInQuestionMark(text)
        for (index, sentence) in sentences.enumerated() {
            if logistics.contains(where: sentence.contains) {
                askedLogistics = true
                continue
            }
            if isDirectRequest(sentence) { return .question }
            if marks.contains(index) || startsLikeQuestion(sentence) {
                // "What is etcd?" is clearly work. "Are we playing badminton?" needs a closer look.
                if technicalTerms.contains(where: sentence.contains) { return .question }
                soundsLikeQuestion = true
            }
        }
        if soundsLikeQuestion { return .uncertain }
        if askedLogistics { return .statement }

        let words = wordsOf(text)
        if words.count < 6 { return .statement }
        return .uncertain
    }

    /// True for speech with no content ("okay great", "um", "ठीक है", "嗯"). It never ends or extends a question.
    static func isAcknowledgement(_ raw: String) -> Bool {
        let words = wordsOf(raw.lowercased())
        return words.allSatisfy { word in
            acknowledgements.contains(word) || word.allSatisfy { chineseFillers.contains($0) }
        }
    }

    private static func mostlyNonLatin(_ text: String) -> Bool {
        let letters = text.filter(\.isLetter)
        guard !letters.isEmpty else { return false }
        return Double(letters.filter { !$0.isASCII }.count) / Double(letters.count) > 0.5
    }

    private static func sentencesEndingInQuestionMark(_ text: String) -> Set<Int> {
        var result = Set<Int>()
        var index = 0
        var hasContent = false
        for ch in text {
            if ".!?".contains(ch) {
                if hasContent {
                    if ch == "?" { result.insert(index) }
                    index += 1
                    hasContent = false
                }
            } else if !ch.isWhitespace {
                hasContent = true
            }
        }
        return result
    }

    private static func isDirectRequest(_ sentence: String) -> Bool {
        let core = strippingFillers(sentence)
        let words = wordsOf(core)
        let nounUse = words.count > 1 && nounFollowers.contains(words[1])
        if !nounUse, requests.contains(where: { core == $0 || core.hasPrefix($0 + " ") }) { return true }
        return interrogativePhrases.contains(where: sentence.contains)
    }

    private static func startsLikeQuestion(_ sentence: String) -> Bool {
        let words = wordsOf(strippingFillers(sentence))
        guard let first = words.first else { return false }
        return questionStarts.contains(first) && words.count >= 3
    }

    private static let technicalTerms: [String] = TranscriptionStream.keyterms.map { $0.lowercased() } + [
        "api", "cluster", "pod", "node", "container", "deploy", "pipeline", "database", "latency", "server",
        "monitoring", "alert", "incident", "outage", "linux", "bash", "python", "docker", "aws", "gcp", "azure",
        "load balancer", "dns", "tcp", "http", "scaling", "cache", "microservice",
    ]

    private static func strippingFillers(_ sentence: String) -> String {
        var core = sentence
        var changed = true
        while changed {
            changed = false
            for filler in fillerPrefixes where core == filler || core.hasPrefix(filler + " ") || core.hasPrefix(filler + ",") {
                core = String(core.dropFirst(filler.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
                changed = true
            }
        }
        return core
    }

    static func wordsOf(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
    }
}

// MARK: - Echo guard

/// On laptop speakers the mic hears the interviewer. Drops mic text that repeats recent system audio.
struct EchoGuard {
    private var recent: [(words: Set<String>, date: Date)] = []
    let window: TimeInterval = 15
    let threshold = 0.6

    mutating func noteSystem(_ text: String, at date: Date = Date()) {
        recent.removeAll { date.timeIntervalSince($0.date) > window }
        recent.append((Set(QuestionDetector.wordsOf(text.lowercased())), date))
    }

    func isEcho(_ micText: String, at date: Date = Date()) -> Bool {
        let mic = Set(QuestionDetector.wordsOf(micText.lowercased()))
        guard mic.count >= 3 else { return false }
        let heard = recent
            .filter { date.timeIntervalSince($0.date) <= window }
            .reduce(into: Set<String>()) { $0.formUnion($1.words) }
        return Double(mic.intersection(heard).count) / Double(mic.count) >= threshold
    }
}

// MARK: - Deepgram messages

enum DeepgramEvent: Equatable {
    case interim(String)
    case final(parts: [DeepgramPart], speechFinal: Bool)
    case utteranceEnd
}

struct DeepgramPart: Equatable {
    let speaker: Int
    let text: String
}

enum DeepgramParser {
    static func parse(_ data: Data) -> DeepgramEvent? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return nil }
        if type == "UtteranceEnd" { return .utteranceEnd }
        guard type == "Results",
              let channel = json["channel"] as? [String: Any],
              let alternatives = channel["alternatives"] as? [[String: Any]],
              let best = alternatives.first,
              let transcript = best["transcript"] as? String else { return nil }

        let speechFinal = json["speech_final"] as? Bool ?? false
        guard json["is_final"] as? Bool == true else {
            return transcript.isEmpty ? nil : .interim(transcript)
        }
        guard !transcript.isEmpty else { return speechFinal ? .final(parts: [], speechFinal: true) : nil }

        var parts: [DeepgramPart] = []
        for word in best["words"] as? [[String: Any]] ?? [] {
            let speaker = word["speaker"] as? Int ?? 0
            let text = (word["punctuated_word"] as? String) ?? (word["word"] as? String) ?? ""
            if let last = parts.last, last.speaker == speaker {
                parts[parts.count - 1] = DeepgramPart(speaker: speaker, text: last.text + " " + text)
            } else {
                parts.append(DeepgramPart(speaker: speaker, text: text))
            }
        }
        if parts.isEmpty { parts = [DeepgramPart(speaker: 0, text: transcript)] }
        return .final(parts: parts, speechFinal: speechFinal)
    }
}

/// Maps AssemblyAI v3 `Turn` messages onto the same events as Deepgram.
struct AssemblyAIParser {
    private var lastSpeaker = 0

    mutating func parse(_ data: Data) -> DeepgramEvent? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["type"] as? String == "Turn" else { return nil }
        let words = json["words"] as? [[String: Any]] ?? []
        guard json["end_of_turn"] as? Bool == true else {
            let text = words.compactMap { $0["text"] as? String }.joined(separator: " ")
            return text.isEmpty ? nil : .interim(text)
        }
        let turnSpeaker = json["speaker_label"] as? String
        var parts: [DeepgramPart] = []
        // Labels on the turn and its words can differ, and each word keeps its punctuation.
        for word in words {
            guard let text = word["text"] as? String else { continue }
            let speaker = speakerIndex((word["speaker"] as? String) ?? turnSpeaker)
            if let last = parts.last, last.speaker == speaker {
                parts[parts.count - 1] = DeepgramPart(speaker: speaker, text: last.text + " " + text)
            } else {
                parts.append(DeepgramPart(speaker: speaker, text: text))
            }
        }
        if parts.isEmpty, let text = (json["utterance"] as? String) ?? (json["transcript"] as? String), !text.isEmpty {
            parts = [DeepgramPart(speaker: speakerIndex(turnSpeaker), text: text)]
        }
        return .final(parts: parts, speechFinal: true)
    }

    /// "A" is 0, "B" is 1. "UNKNOWN" marks very short turns, which usually continue the same speaker.
    private mutating func speakerIndex(_ label: String?) -> Int {
        guard let label, label.count == 1, let ascii = label.uppercased().first?.asciiValue, ascii >= 65, ascii <= 90 else {
            return lastSpeaker
        }
        lastSpeaker = Int(ascii) - 65
        return lastSpeaker
    }
}

// MARK: - Claude stream events

enum ClaudeStreamEvent: Equatable {
    case text(String)
    case stop(reason: String)
    case error(String)
}

enum ClaudeStreamParser {
    /// Tokens served from Claude's cache, reported at the start of each response.
    static func cacheRead(line: String) -> Int? {
        guard line.hasPrefix("data:"),
              let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any] else { return nil }
        return usage["cache_read_input_tokens"] as? Int
    }

    /// Parses one SSE line. Thinking and other block types are ignored; only answer text is shown.
    static func parse(line: String) -> ClaudeStreamEvent? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return nil }
        switch type {
        case "content_block_delta":
            guard let delta = json["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String else { return nil }
            return .text(text)
        case "message_delta":
            guard let delta = json["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String else { return nil }
            return .stop(reason: reason)
        case "error":
            let message = (json["error"] as? [String: Any])?["message"] as? String
            return .error(message ?? "Stream error")
        default:
            return nil
        }
    }
}

// MARK: - Answer sections

struct AnswerSection: Identifiable, Equatable {
    var id: Int
    var title: String
    var blocks: [AnswerBlock]
}

enum AnswerBlock: Equatable {
    case text(String)
    case part(String)
    case bullet(String)
    case code(String)
}

enum AnswerParser {
    /// The spoken lines, without part headings, code or highlight markers.
    static func spokenLines(_ blocks: [AnswerBlock]) -> [String] {
        blocks.compactMap { block in
            switch block {
            case .text(let line), .bullet(let line): return line.replacingOccurrences(of: "**", with: "")
            case .part, .code: return nil
            }
        }
    }

    /// Tolerates partial text, so it can run on every streamed chunk.
    static func parse(_ text: String) -> [AnswerSection] {
        var sections: [AnswerSection] = []
        var code: [String]? = nil

        func add(_ block: AnswerBlock) {
            if sections.isEmpty { sections.append(AnswerSection(id: 0, title: "", blocks: [])) }
            sections[sections.count - 1].blocks.append(block)
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let open = code {
                    add(.code(open.joined(separator: "\n")))
                    code = nil
                } else {
                    code = []
                }
            } else if code != nil {
                code?.append(line)
            } else if trimmed.hasPrefix("### ") {
                add(.part(String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                sections.append(AnswerSection(id: sections.count, title: String(trimmed.dropFirst(3)), blocks: []))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                add(.bullet(String(trimmed.dropFirst(2))))
            } else if !trimmed.isEmpty {
                add(.text(trimmed))
            }
        }
        if let open = code, !open.isEmpty { add(.code(open.joined(separator: "\n"))) }
        return sections
    }
}
