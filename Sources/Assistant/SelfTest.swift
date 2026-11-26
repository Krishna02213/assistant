import Foundation

/// Runs with `--selftest`. Command Line Tools ship without a complete XCTest, so this uses plain checks.
enum SelfTest {
    static func run() -> Int32 {
        var failures = 0
        var total = 0
        func check(_ condition: Bool, _ name: String) {
            total += 1
            if !condition {
                failures += 1
                print("FAIL: \(name)")
            }
        }

        for (passed, name) in ResumeTests.run() { check(passed, name) }
        check(PersonalKeyMode.keychainService(personal: true) != PersonalKeyMode.keychainService(personal: false), "personal keys cannot overwrite original app keys")
        check(PersonalKeyMode.storageFolder(personal: true) != PersonalKeyMode.storageFolder(personal: false), "personal workspace data is separate from original app")
        check(PersonalKeyMode.isStartCommand(URL(string: "assistant-personal://start")!), "live start command accepted")
        for url in ["https://start", "assistant-personal://stop", "assistant-personal://start?key=private", "assistant-personal://start/path", "assistant-personal://start#fragment", "assistant-personal://user@start", "assistant-personal://start:80"] {
            check(!PersonalKeyMode.isStartCommand(URL(string: url)!), "unexpected live start command rejected")
        }

        for (passed, name) in ScreenMonitorTests.run() { check(passed, name) }

        let questions = [
            "How would you debug a pod stuck in CrashLoopBackOff?",
            "Okay, so walk me through your deployment pipeline",
            "Tell me about a time an outage was your fault.",
            "what is the difference between a liveness and readiness probe",
            "We run on EKS today. How do you handle node upgrades?",
            "Great. Design a rate limiter for our API",
            "I'd like you to explain how DNS resolution works",
            "Thanks for that. Can you explain how etcd handles quorum?",
        ]
        for text in questions { check(QuestionDetector.classify(text) == .question, "question: \(text)") }

        let statements = [
            "Okay, great.", "Thanks for joining", "Can you hear me okay?", "Sounds good.",
            "Can you see my screen?", "How are you doing today?", "Does that make sense?", "Mm-hmm.",
        ]
        for text in statements { check(QuestionDetector.classify(text) == .statement, "statement: \(text)") }

        let uncertain = ["We've been migrating most of our workloads to Kubernetes this year",
                         "I lead the platform team and we support about forty engineers"]
        for text in uncertain { check(QuestionDetector.classify(text) == .uncertain, "uncertain: \(text)") }

        check(QuestionDetector.isAcknowledgement("okay great"), "ack")
        check(!QuestionDetector.isAcknowledgement("and what about rollbacks"), "not ack")

        var guardState = EchoGuard()
        let now = Date()
        guardState.noteSystem("How would you scale the Kafka cluster", at: now)
        check(guardState.isEcho("how would you scale the kafka cluster", at: now), "echo detected")
        check(!guardState.isEcho("I would add brokers and rebalance partitions", at: now), "own speech kept")
        check(!guardState.isEcho("how would you scale the kafka cluster", at: now.addingTimeInterval(60)), "echo window expires")

        let results = #"""
        {"type":"Results","is_final":true,"speech_final":true,"channel":{"alternatives":[{"transcript":"hello there how are you",
        "words":[{"word":"hello","punctuated_word":"Hello","speaker":0},{"word":"there","punctuated_word":"there.","speaker":0},
        {"word":"how","punctuated_word":"How","speaker":1},{"word":"are","punctuated_word":"are","speaker":1},{"word":"you","punctuated_word":"you?","speaker":1}]}]}}
        """#
        check(DeepgramParser.parse(Data(results.utf8)) == .final(parts: [
            DeepgramPart(speaker: 0, text: "Hello there."), DeepgramPart(speaker: 1, text: "How are you?"),
        ], speechFinal: true), "diarized final")
        let interim = #"{"type":"Results","is_final":false,"channel":{"alternatives":[{"transcript":"hel"}]}}"#
        check(DeepgramParser.parse(Data(interim.utf8)) == .interim("hel"), "interim")
        check(DeepgramParser.parse(Data(#"{"type":"UtteranceEnd"}"#.utf8)) == .utteranceEnd, "utterance end")
        check(DeepgramParser.parse(Data(#"{"type":"Metadata"}"#.utf8)) == nil, "metadata ignored")

        var assembly = AssemblyAIParser()
        let partialTurn = #"{"type":"Turn","end_of_turn":false,"transcript":"","words":[{"text":"how","word_is_final":false},{"text":"would","word_is_final":false}]}"#
        check(assembly.parse(Data(partialTurn.utf8)) == .interim("how would"), "assembly partial")
        let endTurn = #"{"type":"Turn","end_of_turn":true,"speaker_label":"B","words":[{"text":"Hello.","speaker":"A"},{"text":"How","speaker":"B"},{"text":"now?","speaker":"UNKNOWN"}]}"#
        check(assembly.parse(Data(endTurn.utf8)) == .final(parts: [
            DeepgramPart(speaker: 0, text: "Hello."), DeepgramPart(speaker: 1, text: "How now?"),
        ], speechFinal: true), "assembly speakers")
        check(assembly.parse(Data(#"{"type":"Begin","id":"x"}"#.utf8)) == nil, "assembly begin ignored")

        let delta = #"data:{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hi"}}"#
        check(ClaudeStreamParser.parse(line: delta) == .text("Hi"), "text delta")
        let thinking = #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"x"}}"#
        check(ClaudeStreamParser.parse(line: thinking) == nil, "thinking ignored")
        let stop = #"data: {"type":"message_delta","delta":{"stop_reason":"refusal"},"usage":{"output_tokens":1}}"#
        check(ClaudeStreamParser.parse(line: stop) == .stop(reason: "refusal"), "stop reason")
        check(ClaudeStreamParser.parse(line: "event: ping") == nil, "event line ignored")

        let parsed = AnswerParser.parse("## Answer\nDo it.\n## Points\n- one\n## Commands\n```bash\nls -l\n```\n## Follow-ups\n- a: b")
        check(parsed.map(\.title) == ["Answer", "Points", "Commands", "Follow-ups"], "section titles")
        check(parsed[2].blocks == [.code("ls -l")], "code block")
        let partial = AnswerParser.parse("## Commands\n```bash\nkubectl get")
        check(partial[0].blocks == [.code("kubectl get")], "unterminated code while streaming")
        let grouped = AnswerParser.parse("## Short\n- **one**\n- **two**\n## Detailed\n### First\n- **a**\n- **b**\n### Second\n- **c**\n- **d**\n## Notes\n- **x**: y\n- **p**: q\n- **r**: s")
        check(grouped.map(\.title) == ["Short", "Detailed", "Notes"], "### doesn't start a section")
        check(grouped[1].blocks.first == .part("First"), "part heading")
        check(AnswerParser.spokenLines(grouped[0].blocks) == ["one", "two"], "earlier answers keep bullets")
        check(AnswerParser.spokenLines(grouped[1].blocks) == ["a", "b", "c", "d"], "part headings aren't spoken")
        check(AnswerTest.shapeIssues(short: grouped[0].blocks, detailed: grouped[1].blocks, notes: grouped[2].blocks).isEmpty, "bullet layout passes")
        check(!AnswerTest.shapeIssues(short: [.text("A paragraph.")], detailed: [.text("Another.")], notes: []).isEmpty, "paragraph layout fails")

        for scenario in TurnScenario.all {
            let result = scenario.run()
            check(result.commits == scenario.commits, "scenario '\(scenario.name)': got \(result.commits)")
            if let expected = scenario.shownAt, let shown = result.lastCommitAt {
                check(abs(shown - expected) < 0.11, "scenario '\(scenario.name)' timing: shown at \(shown), want \(expected)")
            }
            if let drafts = scenario.drafts {
                check(result.drafts == drafts, "scenario '\(scenario.name)' drafts: got \(result.drafts)")
            }
            if let retracts = scenario.retracts {
                check(result.retracts == retracts, "scenario '\(scenario.name)' retracts: got \(result.retracts)")
            }
        }

        let corpus = TurnScenario.intentCorpus
        let correct = corpus.filter { QuestionDetector.classify($0.text) == $0.verdict }
        for item in corpus where QuestionDetector.classify(item.text) != item.verdict {
            print("corpus miss: \(item.text) -> \(QuestionDetector.classify(item.text))")
        }
        check(correct.count == corpus.count, "local intent corpus")
        print("Local intent corpus: \(correct.count)/\(corpus.count)")
        print("\(total - failures)/\(total) checks passed")
        return failures == 0 ? 0 : 1
    }
}
