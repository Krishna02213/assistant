import Foundation

/// Runs a scripted interview through the real prompt, carrying earlier answers forward as the app does.
enum AnswerTest {
    private static let script = [
        "What is a Kubernetes liveness probe and how is it different from a readiness probe?",
        "And what happens if the liveness probe is configured too aggressively?",
        "Why?",
        "How does Prometheus collect metrics?",
        "Our checkout latency doubled right after a deploy but error rates are flat. It's peak traffic. What do you do?",
        "What if rolling back doesn't help?",
        "Write a Bash script that restarts a service if its health check fails.",
        "Design a multi-region setup for a payment API with a 99.99 percent availability target.",
        "How do you handle secrets in Kubernetes?",
        "A new node hasn't joined the cluster. How would you troubleshoot it?",
        "What is AWS Secrets Manager and how does it work?",
        "Tell me about your background.",
    ]

    static func run() async {
        let client = ClaudeClient(apiKey: Keys.anthropic)
        let model = ProcessInfo.processInfo.environment["ASSISTANT_MODEL"] ?? Settings.defaultModel
        let system = Prompts.system(profile: Store.profile, job: Store.job)
        var transcript: [String] = []
        var earlier: [(question: String, answer: String)] = []
        var firsts: [Double] = []
        var problems = 0

        for question in script {
            transcript.append("Interviewer 1: \(question)")
            let user = Prompts.user(transcript: transcript.joined(separator: "\n"), question: question, previous: Array(earlier.suffix(2)))
            let started = Date()
            var first: Date?
            var text = ""
            do {
                for try await chunk in client.stream(model: model, effort: "low", system: system, user: user) {
                    if first == nil { first = Date() }
                    text += chunk
                }
            } catch {
                print("ERROR \(question): \(error.localizedDescription)")
                problems += 1
                continue
            }
            if let first { firsts.append(first.timeIntervalSince(started)) }

            let sections = AnswerParser.parse(text)
            let blocks = { (title: String) -> [AnswerBlock] in sections.first { $0.title == title }?.blocks ?? [] }
            let spoken = { (title: String) -> Int in
                AnswerParser.spokenLines(blocks(title)).reduce(0) { $0 + $1.split(separator: " ").count }
            }
            let short = spoken("Short"), detailed = spoken("Detailed")
            var issues = shapeIssues(short: blocks("Short"), detailed: blocks("Detailed"), notes: blocks("Notes"))
            if sections.map(\.title) != ["Short", "Detailed", "Notes"] { issues.append("sections \(sections.map(\.title))") }
            if text.contains("```") { issues.append("code") }
            let isAboutMe = question.contains("your background")
            // Comma-separated names from your resume that technical answers must not mention.
            let resumeTerms = (ProcessInfo.processInfo.environment["ASSISTANT_RESUME_TERMS"] ?? "").lowercased()
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if !isAboutMe, resumeTerms.contains(where: text.lowercased().contains) {
                issues.append("mentions resume")
            }
            problems += issues.count
            print("\n=== \(question)")
            print(String(format: "first text %.2fs, short %d words (~%.0fs), detailed %d words (~%.0fs) %@",
                         first?.timeIntervalSince(started) ?? 0, short, Double(short) / 2.5, detailed, Double(detailed) / 2.5,
                         issues.isEmpty ? "OK" : "PROBLEM: " + issues.joined(separator: ", ")))
            print(text)
            let shortText = AnswerParser.spokenLines(blocks("Short")).joined(separator: " ")
            transcript.append("Me: \(shortText)")
            earlier.append((question, shortText))
        }
        print(String(format: "\nSUMMARY answers=%d problems=%d first text p50=%.2fs max=%.2fs",
                     firsts.count, problems, Benchmark.percentile(firsts, 0.5), firsts.max() ?? 0))
    }

    /// Short is 2 or 3 bullets; Detailed is 2 or 3 named parts of 2 or 3 bullets; every bullet is one short line.
    /// Notes is 3 to 6 bullets, each starting with its highlighted term.
    static func shapeIssues(short: [AnswerBlock], detailed: [AnswerBlock], notes: [AnswerBlock]) -> [String] {
        var issues: [String] = []
        var partSizes: [Int] = []
        for block in detailed {
            switch block {
            case .part: partSizes.append(0)
            case .bullet: if !partSizes.isEmpty { partSizes[partSizes.count - 1] += 1 }
            case .text, .code: issues.append("detailed has non-bullet text")
            }
        }
        if case .part = detailed.first {} else { issues.append("detailed doesn't start with a part") }
        if short.contains(where: { if case .bullet = $0 { return false }; return true }) { issues.append("short has non-bullet text") }
        if !(2...3).contains(short.count) { issues.append("short has \(short.count) bullets") }
        if !(2...3).contains(partSizes.count) { issues.append("detailed has \(partSizes.count) parts") }
        if partSizes.contains(where: { !(2...3).contains($0) }) { issues.append("part sizes \(partSizes)") }
        for line in AnswerParser.spokenLines(short + detailed) where line.split(separator: " ").count > 20 {
            issues.append("long bullet: \(line)")
        }
        if !(3...6).contains(notes.count) { issues.append("notes has \(notes.count) bullets") }
        for block in notes {
            guard case .bullet(let line) = block, line.hasPrefix("**"), line.contains("**:") || line.contains(":**") else {
                issues.append("bad note: \(block)")
                continue
            }
            if line.split(separator: " ").count > 45 { issues.append("long note: \(line)") }
        }
        for block in short + detailed {
            guard case .bullet(let line) = block else { continue }
            let highlights = (line.components(separatedBy: "**").count - 1) / 2
            if !(1...2).contains(highlights) { issues.append("\(highlights) highlights: \(line)") }
        }
        return issues
    }
}
