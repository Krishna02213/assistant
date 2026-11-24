import Foundation

@MainActor
private final class TestActionService: PreviewAnswerService {
    var calls: [PreviewAIPurpose] = []
    var invalid = false
    var delayed = false
    var output: AsyncThrowingStream<PreviewAnswerEvent, Error>.Continuation?
    var observer: CheckedContinuation<Void, Never>?
    func streamAnswer(_ persona: PreviewPersona, session: PreviewMeterSession, question: String,
                      key: String) -> AsyncThrowingStream<PreviewAnswerEvent, Error> {
        streamAction(persona, session: session, input: question, key: key, purpose: .answer)
    }
    func streamAction(_ persona: PreviewPersona, session: PreviewMeterSession, input: String,
                      key: String, purpose: PreviewAIPurpose) -> AsyncThrowingStream<PreviewAnswerEvent, Error> {
        calls.append(purpose)
        return AsyncThrowingStream { continuation in
            continuation.yield(.started(UUID().uuidString))
            if delayed { output = continuation; observer?.resume(); observer = nil; return }
            let text: String
            switch purpose {
            case .classify: text = invalid ? #"{"verdict":"question","simulated":false}"# : #"{"verdict":"uncertain","simulated":true}"#
            case .prewarm: text = invalid ? #"{"status":"ready","provider_ready":true}"# : #"{"status":"simulated_only","provider_ready":false}"#
            default: text = "## Short\n- **Fixture:** Simulated output."
            }
            continuation.yield(.delta(text)); continuation.yield(.completed); continuation.finish()
        }
    }
    func wait() async { if output == nil { await withCheckedContinuation { observer = $0 } } }
}

@MainActor
enum ActionPreviewTests {
    static func run() async -> Int32 {
        var total = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            total += 1; if !value { failures += 1; print("FAIL: \(name)") }
        }
        let service = TestActionService(), model = PreviewAnswerModel(service: nil)
        model.question = "input"
        await model.ask(context: nil, purpose: .draft)
        check(model.message != nil, "unavailable action fails closed")
        let actions = PreviewAnswerModel(service: service)
        let context = (PreviewPersona.alice, MeterPreviewTests.fixture(.active).session)
        var saved: [PreviewAnswerModel.Record] = []
        actions.onCompleted = { saved.append($0) }
        for purpose in PreviewAIPurpose.allCases {
            actions.question = "test input"
            let inactiveCount = service.calls.count
            await actions.ask(context: nil, purpose: purpose)
            check(service.calls.count == inactiveCount, "inactive gate applies to action")
            let before = service.calls.count
            await actions.ask(context: context, purpose: purpose)
            check(service.calls.count == before + 1 && service.calls.last == purpose && actions.message == nil,
                  "native model dispatches \(purpose.rawValue)")
        }
        check(saved.map { $0.purpose } == [.answer, .draft, .summary, .screen], "only user-facing completed output persists with purpose")
        service.invalid = true
        for purpose in [PreviewAIPurpose.classify, .prewarm] {
            await actions.ask(context: context, purpose: purpose)
            check(actions.message != nil && actions.displayedCard?.text == "Simulated result not verified.", "reject misleading utility result")
        }
        let old = try? JSONDecoder().decode(PreviewAnswerModel.Record.self, from: Data(#"{"question":"old","text":"old answer"}"#.utf8))
        check(old?.purpose == nil && old?.question == "old", "existing saved answer records remain readable")
        if let record = saved.first(where: { $0.purpose == .draft }) {
            actions.restore([record])
            check(actions.displayedCard?.question.hasPrefix("Draft ·") == true, "restored output preserves action label")
        }
        for purpose in [PreviewAIPurpose.classify, .prewarm] {
            var parser = PreviewAnswerParser(expectedPurpose: purpose)
            do {
                _ = try parser.consume("event: started")
                _ = try parser.consume(#"data: {"request_id":"11111111-1111-4111-8111-111111111111","simulated":true,"purpose":"answer"}"#)
                _ = try parser.consume("")
                check(false, "reject cross-purpose SSE")
            } catch { check(true, "reject cross-purpose SSE") }
        }
        service.delayed = true
        actions.question = "private input"
        let pending = Task { await actions.ask(context: context, purpose: .draft) }
        await service.wait()
        let count = service.calls.count
        await actions.ask(context: context, purpose: .summary)
        check(service.calls.count == count, "one model blocks concurrent cross-purpose submission")
        actions.clear(notify: false)
        service.output?.yield(.delta("late private draft")); service.output?.yield(.completed); service.output?.finish()
        await pending.value
        check(actions.answerCount == 0 && actions.question.isEmpty && actions.purpose == .answer && actions.message == nil,
              "logout clears action state and blocks late callbacks")
        check(saved.count == 4, "cancelled or invalid actions do not persist")
        actions.question = "queued private input"; actions.purpose = .draft
        let beforeQueued = service.calls.count
        let queued = actions.submit { context }
        actions.clear(notify: false)
        await queued.value
        check(service.calls.count == beforeQueued && actions.answerCount == 0, "logout invalidates queued UI submission before dispatch")
        for verdict in ["answer","ignore","uncertain"] {
            do { try PreviewAIPurpose.classify.validateOutput("{\"verdict\":\"\(verdict)\",\"simulated\":false}",simulated:false); check(true,"managed classifier accepts a validated verdict") }
            catch { check(false,"managed classifier accepts a validated verdict") }
        }
        do { try PreviewAIPurpose.prewarm.validateOutput("{\"status\":\"ready\",\"provider_ready\":true}",simulated:false); check(true,"managed readiness result validated") }
        catch { check(false,"managed readiness result validated") }
        do { try PreviewAIPurpose.classify.validateOutput("{\"verdict\":\"answer\",\"simulated\":true}",simulated:false); check(false,"managed classifier rejects sample provenance") }
        catch { check(true,"managed classifier rejects sample provenance") }
        print("Native actions: \(total - failures)/\(total) checks passed")
        return failures == 0 ? 0 : 1
    }

    static func smoke() async -> Int32 {
        let client: PreviewBackendClient
        do { client = try PreviewBackendClient(endpoint: ProcessInfo.processInfo.environment["ASSISTANT_PREVIEW_BACKEND_URL"] ?? "http://127.0.0.1:8787") }
        catch { print("FAIL: action smoke local URL"); return 1 }
        let meter = PreviewMeterModel(service: client, automaticHeartbeat: false)
        let answers = PreviewAnswerModel(service: client)
        meter.onInactive = { [weak answers] in answers?.cancel() }
        var result: Int32 = 0
        do {
            guard try await client.load(.alice).meteringAvailable else { throw PreviewAnswerError.inactive }
            await meter.attach(.alice, enabled: true)
            if meter.snapshot?.session.state.isOpen == true { await meter.act(.stop) }
            await meter.start()
            for purpose in PreviewAIPurpose.allCases {
                await meter.act(.heartbeat)
                answers.question = "Local action transport fixture"
                await answers.ask(context: meter.activeAnswerContext, purpose: purpose)
                guard answers.message == nil, !answers.text.isEmpty, answers.submittedPurpose == purpose else { throw PreviewAnswerError.invalidResponse }
            }
            await meter.act(.heartbeat)
            let pending = Task { await answers.ask(context: meter.activeAnswerContext, purpose: .draft) }
            try await Task.sleep(for: .milliseconds(80))
            await meter.suspend(); await pending.value
            guard meter.snapshot?.session.state == .paused, !answers.isStreaming else { throw PreviewAnswerError.invalidResponse }
            await meter.act(.stop)
            print("Native action smoke passed: all six purposes, shared active meter and pause cancellation; no Claude calls.")
        } catch { print("FAIL: native action smoke: \(answers.message ?? meter.message ?? "invalid local result")"); result = 1 }
        answers.clear(notify: false); _ = await meter.detach()
        return result
    }
}
