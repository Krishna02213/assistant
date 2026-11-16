import Foundation

/// `--latency-test [runs]` measures time to first text with a real-size request: resume, 40 transcript
/// lines, two earlier Short answers. One at a time, so runs don't slow each other down.
enum LatencyTest {
    private static let questions = [
        "How would you debug a pod stuck in CrashLoopBackOff?",
        "What is the difference between liveness and readiness probes?",
        "Why would you pick Argo CD over Flux?",
        "Latency doubled after a deploy but errors are flat. Where do you start?",
        "How does etcd keep quorum during a network partition?",
        "How would you reduce cloud costs that are rising faster than usage?",
    ]

    private static let transcript = (1...40).map { "Interviewer 1: Line \($0) of the conversation about our platform, deployments and on-call process." }
        .joined(separator: "\n")
    private static let earlier = [
        (question: "What is an SLO?", answer: "It's a measurable reliability target for a service, built on an SLI like latency or availability, and it's what the error budget comes from."),
        (question: "How do you use error budgets?", answer: "I use them to balance reliability and delivery speed, so when the budget's burned we slow releases and prioritise reliability work."),
    ]

    static func run(runs: Int) async {
        let client = ClaudeClient(apiKey: Keys.anthropic)
        let system = Prompts.system(profile: Store.profile, job: Store.job)
        let variants: [(name: String, model: String, thinking: [String: Any]?)] = [
            ("Opus 5.5, thinking on", "claude-opus-5-5", nil),
            ("Sonnet 5.5, thinking on", "claude-sonnet-5-5", nil),
            ("Sonnet 5.5, thinking off", "claude-sonnet-5-5", ClaudeClient.fastThinking(for: "claude-sonnet-5-5")),
            ("Haiku 5.5, thinking on", "claude-haiku-5-5", nil),
            ("Haiku 5.5, thinking off", "claude-haiku-5-5", ClaudeClient.fastThinking(for: "claude-haiku-5-5")),
        ]
        for variant in variants {
            let warmStart = Date()
            var warm = "ok"
            do {
                try await client.prewarm(model: variant.model, effort: "low", system: system, thinking: variant.thinking)
            } catch {
                warm = "failed: \(error.localizedDescription)"
            }
            let warmTime = Date().timeIntervalSince(warmStart)

            var times: [Double] = []
            let cached = CacheCounter()
            for index in 0..<runs {
                let user = Prompts.user(transcript: transcript, question: questions[index % questions.count], previous: earlier)
                let started = Date()
                do {
                    for try await _ in client.stream(model: variant.model, effort: "low", system: system, user: user,
                                                     thinking: variant.thinking, onCacheRead: { cached.set($0) }) {
                        times.append(Date().timeIntervalSince(started))
                        break
                    }
                } catch {
                    print("error: \(error.localizedDescription)")
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
            let under = times.filter { $0 < 1 }.count
            print(String(format: "%-26@ median %.2fs  p90 %.2fs  worst %.2fs  under 1s: %d/%d  cached tokens %d  prewarm %.2fs %@",
                         variant.name as NSString, Benchmark.percentile(times, 0.5), Benchmark.percentile(times, 0.9),
                         times.max() ?? 0, under, times.count, cached.value, warmTime, warm))
        }
    }
}

final class CacheCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func set(_ tokens: Int) {
        lock.lock()
        stored = tokens
        lock.unlock()
    }
}

/// `--emulate` plays an interview: chat is checked the way the app checks it, and questions get real answers.
enum Emulation {
    private static let script = [
        "Thanks for making the time today. I run the platform group here and we're a fairly small team.",
        "You have joined QuantumLoopAI and discovered that the Azure environment has grown organically with limited governance: inconsistent RBAC, no centralised monitoring, and costs rising faster than usage. Walk us through how you would prioritise and tackle this.",
        "Okay, that makes sense.",
        "A production service is experiencing intermittent latency spikes that only appear under certain load conditions. The engineering team cannot reproduce the issue locally. How would you approach diagnosing this at the infrastructure level?",
        "And what if the metrics all look normal during a spike?",
    ]

    static func run() async {
        let client = ClaudeClient(apiKey: Keys.anthropic)
        let model = ProcessInfo.processInfo.environment["ASSISTANT_MODEL"] ?? Settings.defaultModel
        let thinking = ClaudeClient.fastThinking(for: model)
        let system = Prompts.system(profile: Store.profile, job: Store.job)
        try? await client.prewarm(model: model, effort: Settings.defaultEffort, system: system, thinking: thinking)
        var transcript: [String] = []
        var earlier: [(question: String, answer: String)] = []

        for line in script {
            print("\nINTERVIEWER: \(line)")
            var answerIt = false
            switch QuestionDetector.classify(line) {
            case .question: answerIt = true
            case .statement: answerIt = false
            case .uncertain:
                let intent = (try? await client.intent(of: line, context: transcript.suffix(8).joined(separator: "\n"))) ?? .notQuestion
                answerIt = intent == .complete
            }
            transcript.append("Interviewer 1: \(line)")
            guard answerIt else {
                print("[app stays silent]")
                continue
            }
            let started = Date()
            var first: Date?
            var text = ""
            do {
                for try await chunk in client.stream(model: model, effort: Settings.defaultEffort, system: system,
                                                     user: Prompts.user(transcript: transcript.suffix(40).joined(separator: "\n"), question: line, previous: Array(earlier.suffix(2))),
                                                     thinking: thinking) {
                    if first == nil { first = Date() }
                    text += chunk
                }
            } catch {
                print("error: \(error.localizedDescription)")
            }
            let sections = AnswerParser.parse(text)
            let words = { (title: String) -> Int in
                AnswerParser.spokenLines(sections.first { $0.title == title }?.blocks ?? []).reduce(0) { $0 + $1.split(separator: " ").count }
            }
            print(String(format: "[first text %.2fs, short %d words, detailed %d words]", first?.timeIntervalSince(started) ?? 0, words("Short"), words("Detailed")))
            print(text)
            let short = AnswerParser.spokenLines(sections.first { $0.title == "Short" }?.blocks ?? []).joined(separator: " ")
            earlier.append((line, short))
            transcript.append("Me: \(short)")
        }
    }
}
