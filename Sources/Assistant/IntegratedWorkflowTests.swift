import AppKit
import Foundation

@MainActor
private final class WorkflowFixtureService: PreviewMeterService, PreviewAnswerService {
    let owner: PreviewPersona
    var value: PreviewMeterSnapshot?
    var requests: [(PreviewAIPurpose,PreviewRequestContext?,String)] = []
    init(owner: PreviewPersona) { self.owner = owner }
    func state(_ state: PreviewMeterState) -> PreviewMeterSnapshot {
        let active = state == .active || state == .preparing
        return .init(session:.init(id:"33333333-3333-4333-8333-333333333333",user_id:owner.rawValue,state:state,
            active_ms:0,charged_seconds:0,reserved_seconds:600,last_metered_ms:active ? 1_000_000 : nil,
            lease_expires_ms:active ? 1_015_000 : nil,command_version:(value?.session.command_version ?? 0)+1),
            wallet:.init(available_seconds:0,reserved_seconds:600),server_time_ms:1_000_000,simulated_services:!owner.isManaged)
    }
    func currentMeter(_ persona: PreviewPersona) async throws -> PreviewMeterSnapshot? { value }
    func prepareMeter(_ persona: PreviewPersona, key: String) async throws -> PreviewMeterSnapshot { value = state(.preparing); return value! }
    func commandMeter(_ persona: PreviewPersona, id: String, action: PreviewMeterAction, key: String, version: Int?) async throws -> PreviewMeterSnapshot {
        value = state(action == .stop ? .stopped : action == .pause ? .paused : .active); return value!
    }
    func streamAnswer(_ persona: PreviewPersona, session: PreviewMeterSession, question: String, key: String) -> AsyncThrowingStream<PreviewAnswerEvent,Error> {
        streamRequest(persona,session:session,input:question,key:key,purpose:.answer,request:nil)
    }
    func streamRequest(_ persona: PreviewPersona, session: PreviewMeterSession, input: String, key: String, purpose: PreviewAIPurpose, request: PreviewRequestContext?) -> AsyncThrowingStream<PreviewAnswerEvent,Error> {
        requests.append((purpose,request,input))
        return AsyncThrowingStream { output in output.yield(.started(UUID().uuidString)); output.yield(.delta("## Short\n- Fixture answer")); output.yield(.completed); output.finish() }
    }
}

@MainActor
private final class SyntheticWorkflowCapture: CaptureCheckSource {
    var task: Task<Void,Never>?
    func requestPermissions() async throws {}
    func start(mailbox: any CapturePCMReceiver) async throws {
        mailbox.append(Data(count:32_000),channel:.me); mailbox.append(Data(repeating:1,count:32_000),channel:.them)
        task = Task { while !Task.isCancelled { do { try await Task.sleep(for:.seconds(1)) } catch { return }; for channel in PreviewAudioChannel.allCases { mailbox.append(Data(count:32_000),channel:channel) } } }
    }
    func stop() { task?.cancel(); task = nil }
}

@MainActor
enum IntegratedWorkflowTests {
    static func generatedImage() throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:16,pixelsHigh:16,bitsPerSample:8,samplesPerPixel:3,
            hasAlpha:false,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
              let data = bitmap.bitmapData else { throw PreviewScreenError.invalid }
        data.initialize(repeating:127,count:bitmap.bytesPerRow*bitmap.pixelsHigh)
        guard let png = bitmap.representation(using:.png,properties:[:]) else { throw PreviewScreenError.invalid }
        return png
    }
    static func run() async -> Int32 {
        var total = 0, failures = 0
        func check(_ value: Bool, _ name: String) { total += 1; if !value { failures += 1; print("FAIL: \(name)") } }
        func settle(_ condition: @MainActor () -> Bool) async {
            let end = ContinuousClock.now.advanced(by:.seconds(1))
            while !condition(), ContinuousClock.now < end { try? await Task.sleep(for:.milliseconds(5)) }
        }
        do {
            let persona = try PreviewPersona(managedID:"11111111-1111-4111-8111-111111111111",token:"fixture.payload.signature",project:"fixture.supabase.co")
            let service = WorkflowFixtureService(owner:persona), data = PreviewAccountDataModel(files:nil)
            _ = data.attach(persona.storageKey); data.resume = "Private fixture resume"; data.job = "Fixture job"
            let contextual = ContextualPreviewService(base:service,data:data), answers = PreviewAnswerModel(service:contextual)
            let meter = PreviewMeterModel(service:service,automaticHeartbeat:false)
            await meter.attach(persona,enabled:true); await meter.start()
            guard let active = meter.activeAnswerContext?.1 else { throw PreviewAnswerError.inactive }
            answers.question = "What is caching?"; await answers.ask(context:meter.activeAnswerContext)
            check(service.requests.last?.1 == nil,"profile is absent until explicit opt-in")
            data.includeInAnswers = true
            await answers.ask(context:meter.activeAnswerContext)
            check(service.requests.last?.1?.resume == data.resume,"opted-in context reaches the transport")
            check(answers.submittedQuestion == "What is caching?","profile does not enter displayed question/history")
            let before = service.requests.count; data.resume = String(repeating:"x",count:2001)
            await answers.ask(context:meter.activeAnswerContext)
            check(service.requests.count == before && answers.message != nil,"oversized context blocks without silent truncation")
            data.resume = "Fixture resume"; data.detach(); _ = data.attach("other-owner"); data.includeInAnswers = true
            await answers.ask(context:meter.activeAnswerContext)
            check(service.requests.last?.1 == nil,"another account's profile cannot cross the identity boundary")
            data.detach(); _ = data.attach(persona.storageKey)
            check(!data.includeInAnswers,"account changes reset profile opt-in")
            let auto = AutomaticAnswerModel(meter:meter,answers:answers,silenceDelay:.milliseconds(5),cooldown:.milliseconds(10))
            func speech(_ text: String, _ sequence: Int, channel: PreviewAudioChannel = .them, simulated: Bool = false) -> PreviewAudioTranscript {
                .init(request_id:UUID().uuidString,channel:channel,sequence:sequence,text:text,final:true,simulated:simulated,format:"pcm_s16le_16000_mono",billing:"active_session_time")
            }
            let start = service.requests.count
            auto.receive(speech("What is a cache?",0),persona:persona,session:active)
            try? await Task.sleep(for:.milliseconds(15)); check(service.requests.count == start,"automatic answers default off")
            auto.setEnabled(true)
            auto.receive(speech("What is a cache?",0,channel:.me),persona:persona,session:active)
            auto.receive(speech("What is a cache?",0,simulated:true),persona:persona,session:active)
            try? await Task.sleep(for:.milliseconds(15)); check(service.requests.count == start,"Me and simulated speech do not trigger answers")
            auto.receive(speech("What is a cache?",1),persona:persona,session:active)
            auto.receive(speech("",2),persona:persona,session:active)
            await settle { service.requests.count == start+1 }
            check(service.requests.count == start+1,"Them question and silence trigger one bounded answer")
            auto.receive(speech("What is a cache?",3),persona:persona,session:active)
            auto.receive(speech("Why use indexes?",2),persona:persona,session:active)
            try? await Task.sleep(for:.milliseconds(25)); check(service.requests.count == start+1,"duplicate question and old audio sequence are ignored")
            auto.receive(speech("I have some thoughts about this implementation",4),persona:persona,session:active)
            await settle { !auto.reviewText.isEmpty }
            check(!auto.reviewText.isEmpty && service.requests.count == start+1,"uncertain speech requests review without paid classification")
            for index in 0..<5 {
                auto.receive(speech("How does cache number \(index) work?",5+index),persona:persona,session:active)
                await settle { service.requests.count >= start+2+index }
            }
            check(service.requests.count == start+6,"six automatic answers obey the per-enable cap")
            auto.receive(speech("How does one more cache work?",10),persona:persona,session:active)
            await settle { !auto.enabled }; check(!auto.enabled && service.requests.count == start+6,"seventh automatic answer is blocked")
            auto.setEnabled(true); auto.receive(speech("Why does this cancel?",11),persona:persona,session:active); auto.stop()
            try? await Task.sleep(for:.milliseconds(20)); check(service.requests.count == start+6,"stop cancels buffered automatic work")
            let image = try generatedImage(), prepared = try PreviewScreenshot.prepare(image)
            check(prepared.jpeg.count <= 524_288 && prepared.jpeg.starts(with:[0xff,0xd8,0xff]),"generated PNG is normalized into a bounded JPEG")
            let screen = ReviewedScreenshotModel(meter:meter,answers:answers,capture:{image})
            let beforeScreen = service.requests.count
            await screen.captureForReview().value
            check(screen.snapshot != nil && service.requests.count == beforeScreen,"screenshot preparation makes no provider call")
            await screen.sendReviewed()
            check(service.requests.last?.0 == .screen && service.requests.last?.1?.image_jpeg != nil && screen.snapshot == nil,"reviewed screenshot sends only after explicit action and clears the image")
            var continuation: CheckedContinuation<Data,Error>?
            let late = ReviewedScreenshotModel(meter:meter,answers:answers,capture:{try await withCheckedThrowingContinuation { continuation = $0 }})
            let task = late.captureForReview(); await settle { continuation != nil }; late.clear(); continuation?.resume(returning:image); await task.value
            check(late.snapshot == nil && !late.isBusy,"late screen capture cannot survive account/session clear")
            do { _ = try PreviewScreenshot.prepare(Data(count:8_388_609)); check(false,"oversized image rejected before decode") }
            catch { check(true,"oversized image rejected before decode") }
            await meter.act(.pause)
            await screen.captureForReview().value
            check(screen.snapshot == nil,"inactive session cannot prepare another screenshot")
            auto.stop(); screen.clear(); answers.clear(notify:false); _ = await meter.detach()
        } catch { check(false,"integrated native fixture setup") }
        print("Integrated workflow: \(total - failures)/\(total) checks passed")
        return failures == 0 ? 0 : 1
    }

    static func smoke() async -> Int32 {
        let env = ProcessInfo.processInfo.environment
        guard env["ASSISTANT_MANAGED_FIXTURE"] == "true", let token = env["ASSISTANT_MANAGED_FIXTURE_TOKEN"], let endpoint = env["ASSISTANT_PREVIEW_BACKEND_URL"] else { return 1 }
        var meter: PreviewMeterModel?, capture: CaptureCheckModel?
        var phase = "setup"
        var status: () -> String = { "" }
        do {
            let persona = try PreviewPersona(managedID:"11111111-1111-4111-8111-111111111111",token:token,project:"assistantfixture.supabase.co")
            let client = try PreviewBackendClient(endpoint:endpoint,managed:true)
            let account = try await client.load(persona)
            guard account.managedActions, account.subscriptionCheckout, account.wallet.available_seconds == 0 else { throw PreviewAccountError.response }
            _ = try await client.createSubscription(persona,key:"subscription-checkout")
            phase = "verified grant"
            let end = ContinuousClock.now.advanced(by:.seconds(5))
            while try await client.load(persona).wallet.available_seconds == 0 {
                guard ContinuousClock.now < end else { throw PreviewAccountError.response }
                try await Task.sleep(for:.milliseconds(20))
            }
            let data = PreviewAccountDataModel(files:nil); _ = data.attach(persona.storageKey)
            data.resume = "Workflow fixture resume"; data.job = "Workflow fixture job"; data.includeInAnswers = true
            let answers = PreviewAnswerModel(service:ContextualPreviewService(base:client,data:data))
            let clock = PreviewMeterModel(service:client,automaticHeartbeat:true); meter = clock
            let auto = AutomaticAnswerModel(meter:clock,answers:answers,silenceDelay:.milliseconds(10))
            status = { "auto=\(auto.message ?? "none"); answer=\(answers.message ?? "none")" }
            let device = SyntheticWorkflowCapture()
            let audio = CaptureCheckModel(meter:clock,service:client,continuousDuration:.milliseconds(2800),factory:{device}); capture = audio
            var completed: [PreviewAIPurpose] = []
            answers.onCompleted = { completed.append($0.purpose ?? .answer) }
            audio.onTranscript = { value,owner,session in
                if !auto.enabled { auto.setEnabled(true) }
                auto.receive(value,persona:owner,session:session)
            }
            audio.onCaptureEnded = { auto.stop() }
            clock.onInactive = { answers.cancel(); auto.stop(); audio.meterBecameInactive() }
            await clock.attach(persona,enabled:true)
            let running = audio.start(continuous:true)
            phase = "automatic answer"
            let questionDeadline = ContinuousClock.now.advanced(by:.seconds(3))
            while !completed.contains(.answer) { guard ContinuousClock.now < questionDeadline else { throw PreviewAnswerError.invalidResponse }; try await Task.sleep(for:.milliseconds(10)) }
            let screen = ReviewedScreenshotModel(meter:clock,answers:answers,capture:{try generatedImage()})
            phase = "screen review"
            await screen.captureForReview().value; guard screen.snapshot != nil else { throw PreviewScreenError.invalid }
            await screen.sendReviewed(); guard completed.contains(.screen) else { throw PreviewScreenError.invalid }
            await running.value
            await audio.waitForStop()
            phase = "settlement"
            guard clock.snapshot?.session.state == .stopped, !audio.isRunning else { throw PreviewAccountError.response }
            let final = try await client.load(persona)
            guard final.wallet.reserved_seconds == 0, final.wallet.available_seconds > 0, final.wallet.available_seconds < 600 else { throw PreviewAccountError.response }
            _ = try await client.manageSubscription(persona,action:"cancel")
            phase = "logout"
            struct Logout: Decodable { let signed_out: Bool }
            let logout: Logout = try await client.request("v1/auth/logout",persona:persona,method:"POST")
            guard logout.signed_out else { throw PreviewAccountError.response }
            do { _ = try await client.load(persona); throw PreviewAccountError.response }
            catch PreviewAccountError.rejected(401) { }
            screen.clear(); auto.stop(); answers.clear(notify:false); _ = await clock.detach()
            print("Day 2 native HTTP journey passed: signed checkout, verified grant, synthetic dual audio, automatic answer with profile, reviewed image, settled stop, cancellation and revoked logout. No real provider/device calls.")
            return 0
        } catch {
            print("Workflow diagnostic: \(phase); \(status()); capture=\(capture?.message ?? "none"); meter=\(meter?.message ?? "none")")
            capture?.cancel(clear:true); if let meter { _ = await meter.detach() }
            print("FAIL: Day 2 native HTTP journey"); return 1
        }
    }
}
