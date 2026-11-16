import Foundation

/// Measures Claude latency. Reports time to first text and to the full answer, per model.
enum Benchmark {
    private static let questions = [
        "How would you debug a pod stuck in CrashLoopBackOff?",
        "What is the difference between liveness and readiness probes?",
        "Design a highly available Prometheus setup across three regions.",
        "Write a Bash script that retries a command with exponential backoff.",
        "Tell me about a time you handled a major production outage.",
        "How does etcd keep quorum during a network partition?",
        "How would you find a memory leak in a Python service in production?",
        "Latency doubled after a deploy but error rates are flat. Where do you start?",
    ]

    static func run(runs: Int) async {
        let client = ClaudeClient(apiKey: Keys.anthropic)
        let system = Prompts.system(profile: Store.profile, job: Store.job)

        var classifier: [Double] = []
        var failures = 0
        for i in 0..<runs {
            let started = Date()
            do {
                _ = try await client.intent(of: questions[i % questions.count], context: "")
                classifier.append(Date().timeIntervalSince(started))
            } catch {
                failures += 1
                print("classifier error: \(error.localizedDescription)")
            }
        }
        report("classifier", classifier, nil, failures: failures)

        for (model, effort) in [("claude-opus-5-5", "low"), ("claude-sonnet-5-5", "low"), ("claude-haiku-5-5", "low")] {
            var first: [Double] = []
            var total: [Double] = []
            failures = 0
            for i in 0..<runs {
                let started = Date()
                var firstAt: Date?
                do {
                    for try await _ in client.stream(model: model, effort: effort, system: system,
                                                     user: Prompts.user(transcript: "", question: questions[i % questions.count])) {
                        if firstAt == nil { firstAt = Date() }
                    }
                    if let firstAt { first.append(firstAt.timeIntervalSince(started)) }
                    total.append(Date().timeIntervalSince(started))
                } catch {
                    failures += 1
                    print("\(model) error: \(error.localizedDescription)")
                }
            }
            report(model, first, total, failures: failures)
        }
    }

    private static func report(_ name: String, _ first: [Double], _ total: [Double]?, failures: Int) {
        var line = "\(name): n=\(first.count) failed=\(failures) p50=\(fmt(percentile(first, 0.5)))s p95=\(fmt(percentile(first, 0.95)))s"
        if let total { line += " full answer p50=\(fmt(percentile(total, 0.5)))s" }
        print(line)
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }

    private static func fmt(_ value: Double) -> String { String(format: "%.2f", value) }
}
