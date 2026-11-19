import Foundation

@MainActor
private final class TestAnswerService: PreviewAnswerService {
    var calls = 0
    var gated = false
    var truncated = false
    var continuation: AsyncThrowingStream<PreviewAnswerEvent, Error>.Continuation?
    private var observer: CheckedContinuation<Void, Never>?

    func streamAnswer(_ persona: PreviewPersona, session: PreviewMeterSession, question: String,
                      key: String) -> AsyncThrowingStream<PreviewAnswerEvent, Error> {
        calls += 1
        return AsyncThrowingStream { output in
            output.yield(.started("11111111-1111-4111-8111-111111111111"))
            if gated { continuation = output; observer?.resume(); observer = nil }
            else {
                output.yield(.delta("new reply"))
                if !truncated { output.yield(.completed) }
                output.finish()
            }
        }
    }
    func waitUntilStarted() async {
        if continuation != nil { return }
        await withCheckedContinuation { observer = $0 }
    }
}

@MainActor
enum AnswerPreviewTests {
    static func run() async -> Int32 {
        var total = 0
        var failures = 0
        func check(_ value: Bool, _ name: String) {
            total += 1; if !value { failures += 1; print("FAIL: \(name)") }
        }
        func parse(_ frames: [String]) throws -> [PreviewAnswerEvent] {
            var parser = PreviewAnswerParser()
            return try frames.compactMap { try parser.consume($0) }
        }
        let started = ["event: started", #"data: {"request_id":"11111111-1111-4111-8111-111111111111","simulated":true}"#, ""]
        do {
            var framed = PreviewAnswerByteParser()
            let wire = (started + ["event: delta", #"data: {"text":"hello 🌏"}"#, "",
                "event: completed", #"data: {"simulated":true,"billing":"active_session_time"}"#, "", ""]).joined(separator: "\r\n")
            var events: [PreviewAnswerEvent] = []
            for byte in wire.utf8 {
                if let event = try framed.consume(byte) { events.append(event) }
                if framed.terminal { break }
            }
            check(events.count == 3 && events[1] == .delta("hello 🌏") && framed.terminal,
                  "wire framing preserves empty separators, CRLF and split UTF-8")
        } catch { check(false, "wire framing preserves empty separators, CRLF and split UTF-8") }
        do {
            let events = try parse(started + [": keepalive", "", "event: delta", #"data: {"text":"hello\nworld"}"#, "",
                "event: completed", #"data: {"simulated":true,"billing":"active_session_time"}"#, ""])
            check(events.count == 3 && events[1] == .delta("hello\nworld") && events[2] == .completed,
                  "SSE start/delta/terminal and comments")
        } catch { check(false, "SSE start/delta/terminal and comments") }
        for invalid in [
            ["event: delta", #"data: {"text":"early"}"#, ""],
            started + started,
            started + ["event: completed", #"data: {"simulated":false,"billing":"active_session_time"}"#, ""],
            started + ["event: delta", "data: not-json", ""],
            started + ["event: unexpected", "data: {}", ""],
            started + ["data: " + String(repeating: "x", count: 66_000)],
        ] {
            do { _ = try parse(invalid); check(false, "reject invalid SSE frame") }
            catch { check(true, "reject invalid SSE frame") }
        }
        let service = TestAnswerService()
        let model = PreviewAnswerModel(service: service)
        var completedRecords: [PreviewAnswerModel.Record] = []
        model.onCompleted = { completedRecords.append($0) }
        model.question = "Test question"
        await model.ask(context: nil)
        check(service.calls == 0 && model.message != nil, "no generation without active session")
        let context = (PreviewPersona.alice, MeterPreviewTests.fixture(.active).session)
        await model.ask(context: context)
        check(model.text == "new reply" && model.message == nil && !model.isStreaming, "complete answer renders")
        check(completedRecords.count == 1 && completedRecords[0].question == "Test question", "only completed response emits persistence callback")
        model.question = "Second question"
        await model.ask(context: context)
        model.previous()
        check(model.answerCount == 2 && model.displayedCard?.question == "Test question", "history preserves previous question")
        model.next()
        check(model.displayedCard?.question == "Second question" && model.selectedAnswer == 1, "history returns to latest answer")
        for index in 0..<22 {
            model.question = "Bounded question \(index)"
            await model.ask(context: context)
        }
        check(model.answerCount == 20 && model.history.count == 19 && model.selectedAnswer == 19,
              "history bounded to twenty answers")
        model.clear()
        check(model.answerCount == 0 && model.displayedCard == nil && model.history.isEmpty, "clear removes complete history")
        model.question = "Truncated question"
        service.truncated = true
        let completedBefore = completedRecords.count
        await model.ask(context: context)
        check(model.message != nil && !model.isStreaming, "missing terminal is not success")
        check(completedRecords.count == completedBefore, "incomplete response is not persisted")

        let delayed = TestAnswerService(); delayed.gated = true
        let switched = PreviewAnswerModel(service: delayed)
        switched.question = "old private test input"
        let old = Task { await switched.ask(context: context) }
        await delayed.waitUntilStarted()
        switched.clear()
        delayed.continuation?.yield(.delta("late old response"))
        delayed.continuation?.finish()
        await old.value
        check(switched.text.isEmpty && switched.question.isEmpty && switched.message == nil && switched.answerCount == 0,
              "logout/account switch clears input and blocks late response")
        check(PreviewAnswerError.serverCode("private-provider-detail").localizedDescription.contains("private-provider-detail") == false,
              "unrecognized server error is sanitized")
        print("Answer preview: \(total - failures)/\(total) checks passed")
        return failures == 0 ? 0 : 1
    }

    static func smoke() async -> Int32 {
        let client: PreviewBackendClient
        do { client = try PreviewBackendClient(endpoint: ProcessInfo.processInfo.environment["ASSISTANT_PREVIEW_BACKEND_URL"] ?? "http://127.0.0.1:8787") }
        catch { print("FAIL: local answer URL"); return 1 }
        let meter = PreviewMeterModel(service: client)
        let answer = PreviewAnswerModel(service: client)
        meter.onInactive = { [weak answer] in answer?.cancel() }
        var code: Int32 = 0
        var stage = "account setup"
        do {
            guard try await client.load(.alice).meteringAvailable else { throw PreviewAnswerError.inactive }
            await meter.attach(.alice, enabled: true)
            if meter.snapshot?.session.state.isOpen == true { await meter.act(.stop) }
            await meter.start()
            stage = "first streamed response"
            answer.question = "Explain a Kubernetes liveness probe."
            await answer.ask(context: meter.activeAnswerContext)
            guard answer.message == nil, answer.text.contains("## Short"), answer.text.contains("## Detailed"), answer.text.contains("## Notes") else {
                throw PreviewAnswerError.invalidResponse
            }
            let pending = Task { await answer.ask(context: meter.activeAnswerContext) }
            stage = "pause cancellation"
            try await Task.sleep(for: .milliseconds(200))
            await meter.suspend()
            await pending.value
            guard !answer.isStreaming, meter.snapshot?.session.state == .paused else { throw PreviewAnswerError.invalidResponse }
            await meter.act(.stop)
            print("Native answer smoke passed: metered simulated answer and workspace-hide cancellation; no Claude calls.")
        } catch {
            print("FAIL: native answer smoke at \(stage): \(answer.message ?? meter.message ?? "invalid local result")")
            code = 1
        }
        answer.clear()
        _ = await meter.detach()
        return code
    }
}
