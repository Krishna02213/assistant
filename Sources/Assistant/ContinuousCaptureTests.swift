import Foundation

@MainActor
private final class PacedCaptureSource: CaptureCheckSource {
    var starts = 0, stops = 0
    var failAfterFirst = false
    var burst = false
    var task: Task<Void,Never>?
    func requestPermissions() async throws {}
    func start(mailbox: any CapturePCMReceiver) async throws {
        starts += 1
        for channel in PreviewAudioChannel.allCases { mailbox.append(Data(count:32_000),channel:channel) }
        if burst {
            for _ in 0..<4 {mailbox.append(Data(count:32_000),channel:.me)}
            return
        }
        task = Task {
            while !Task.isCancelled {
                do {try await Task.sleep(for:.seconds(1))}catch{return}
                if failAfterFirst {mailbox.fail();return}
                for channel in PreviewAudioChannel.allCases {mailbox.append(Data(count:32_000),channel:channel)}
            }
        }
    }
    func stop() {stops+=1;task?.cancel();task=nil}
}
@MainActor
private final class ContinuousServices: PreviewMeterService, PreviewAudioService {
    var snapshot:PreviewMeterSnapshot?
    var sequences:[PreviewAudioChannel:[Int]] = [:]
    var prepares = 0
    var failHeartbeat = false
    func currentMeter(_ persona:PreviewPersona) async throws -> PreviewMeterSnapshot? {snapshot}
    func prepareMeter(_ persona:PreviewPersona,key:String) async throws -> PreviewMeterSnapshot {
        prepares+=1;snapshot=MeterPreviewTests.fixture(.preparing);return snapshot!
    }
    func commandMeter(_ persona:PreviewPersona,id:String,action:PreviewMeterAction,key:String,version:Int?) async throws -> PreviewMeterSnapshot {
        if action == .heartbeat && failHeartbeat { throw PreviewAccountError.unavailable }
        snapshot=MeterPreviewTests.fixture(action == .stop ? .stopped : action == .pause ? .paused : .active,
            version:(snapshot?.session.command_version ?? 0)+1)
        return snapshot!
    }
    func audioStatus(_ persona:PreviewPersona,session:PreviewMeterSession) async throws -> PreviewAudioStatus {
        PreviewAudioStatus(simulated:true,format:"pcm_s16le_16000_mono",channels:PreviewAudioChannel.allCases.map{
            .init(channel:$0,next_sequence:0,running:false)
        })
    }
    func sendAudio(_ persona:PreviewPersona,session:PreviewMeterSession,channel:PreviewAudioChannel,sequence:Int,pcm:Data,key:String) async throws -> PreviewAudioTranscript {
        sequences[channel,default:[]].append(sequence)
        return AudioPreviewTests.transcript(channel,sequence)
    }
}
@MainActor
enum ContinuousCaptureTests {
    static func run() async -> Int32 {
        var total=0,failures=0
        func check(_ value:Bool,_ name:String){total+=1;if !value{failures+=1;print("FAIL: \(name)")}}
        let inbox=ContinuousCaptureInbox()
        inbox.append(Data(count:16_000),channel:.me)
        do{check(try inbox.take(.me)==nil,"partial chunks are not transmitted")}catch{check(false,"partial chunks are not transmitted")}
        inbox.append(Data(repeating:1,count:16_000),channel:.me)
        inbox.append(Data(count:32_000),channel:.them)
        do{
            let first=try inbox.takeIfReady()
            check(first?[.me]?.count==32_000 && first?[.them]?.count==32_000,"partial PCM forms an exact dual frame")
            inbox.append(Data(count:32_000),channel:.me)
            check(try inbox.take(.me)?.count==32_000,"receiver remains open after readiness")
        }catch{check(false,"continuous frame drain")}
        let bounded=ContinuousCaptureInbox()
        for channel in PreviewAudioChannel.allCases {
            bounded.append(Data(count:64_000),channel:channel)
            bounded.append(Data(count:31_998),channel:channel)
        }
        check(bounded.byteCount==191_996,"continuous PCM memory remains below 192 KB")
        bounded.append(Data(count:2),channel:.me)
        do{_ = try bounded.take(.me);check(false,"overflow fails closed")}
        catch{check(bounded.byteCount==0,"overflow fails closed and discards buffers")}
        bounded.append(Data(count:32_000),channel:.them)
        check(bounded.byteCount==0,"overloaded receiver rejects subsequent packets")
        inbox.clear();inbox.append(Data(count:32_000),channel:.me)
        check(inbox.byteCount==0,"closed stream cannot restore captured data")
        let failed=ContinuousCaptureInbox();failed.fail()
        do{_ = try failed.take(.them);check(false,"source failure stops the consumer")}
        catch{check(true,"source failure stops the consumer")}
        let service=ContinuousServices(),source=PacedCaptureSource()
        let meter=PreviewMeterModel(service:service,automaticHeartbeat:false)
        await meter.attach(.alice,enabled:true)
        let model=CaptureCheckModel(meter:meter,service:service,continuousDuration:.milliseconds(1150),factory:{source})
        meter.onInactive = {[weak model] in model?.meterBecameInactive()}
        await model.start(continuous:true).value
        for _ in 0..<30 {if meter.snapshot?.session.state == .stopped {break};try? await Task.sleep(for:.milliseconds(10))}
        check(service.sequences[.me] == [0,1] && service.sequences[.them] == [0,1],"continuous capture sends multiple ordered chunks on both sources")
        check(source.stops>0 && !model.isRunning && meter.snapshot?.session.state == .stopped,"duration limit stops devices and settles session")
        check(model.transcripts.count==4,"normalized transcripts accumulate during continuous capture")
        model.cancel(clear:true)
        check(model.transcripts.isEmpty,"logout clears continuous transcript memory")
        let overflowSource=PacedCaptureSource();overflowSource.burst=true
        let overflowService=ContinuousServices(),overflowMeter=PreviewMeterModel(service:ContinuousServices(),automaticHeartbeat:false)
        await overflowMeter.attach(.alice,enabled:true)
        let overflow=CaptureCheckModel(meter:overflowMeter,service:overflowService,continuousDuration:.milliseconds(200),factory:{overflowSource})
        overflowMeter.onInactive = {[weak overflow] in overflow?.meterBecameInactive()}
        await overflow.start(continuous:true).value
        check(overflowSource.stops>0 && overflowService.sequences.isEmpty,"producer overflow cannot activate successful transcription")
        _ = await overflowMeter.detach()
        let stalledService=ContinuousServices(),stalledSource=PacedCaptureSource()
        let stalledMeter=PreviewMeterModel(service:stalledService,automaticHeartbeat:false)
        await stalledMeter.attach(.alice,enabled:true)
        let stalled=CaptureCheckModel(meter:stalledMeter,service:stalledService,continuousDuration:.seconds(2),stallTimeout:.milliseconds(70),factory:{stalledSource})
        stalledMeter.onInactive = {[weak stalled] in stalled?.meterBecameInactive()}
        await stalled.start(continuous:true).value
        check(stalledSource.stops>0 && stalledMeter.snapshot?.session.state == .stopped && (stalled.message ?? "").contains("stopped delivering"),"missing source closes both capture and meter")
        let lostService=ContinuousServices(),lostSource=PacedCaptureSource()
        let lostMeter=PreviewMeterModel(service:lostService,automaticHeartbeat:false)
        await lostMeter.attach(.alice,enabled:true)
        let lost=CaptureCheckModel(meter:lostMeter,service:lostService,continuousDuration:.seconds(2),factory:{lostSource})
        lostMeter.onInactive = {[weak lost] in lost?.meterBecameInactive()}
        let pending=lost.start(continuous:true)
        for _ in 0..<50 {if lost.transcripts.count>=2 {break};try? await Task.sleep(for:.milliseconds(5))}
        lostService.failHeartbeat=true;await lostMeter.act(.heartbeat);await pending.value
        check(lostSource.stops>0 && !lost.isRunning,"uncertain authorization/renewal immediately cuts native capture")
        _ = await lostMeter.detach()
        print("Continuous capture: \(total-failures)/\(total) checks passed")
        return failures==0 ? 0:1
    }
    static func smoke() async -> Int32 {
        let client:PreviewBackendClient
        do{client=try PreviewBackendClient(endpoint:ProcessInfo.processInfo.environment["ASSISTANT_PREVIEW_BACKEND_URL"] ?? "http://127.0.0.1:8787")}
        catch{print("FAIL: continuous fixture URL");return 1}
        let meter=PreviewMeterModel(service:client)
        let source=PacedCaptureSource()
        let model=CaptureCheckModel(meter:meter,service:client,continuousDuration:.milliseconds(4250),factory:{source})
        meter.onInactive = {[weak model] in model?.meterBecameInactive()}
        var code:Int32=0
        do{
            guard try await client.load(.alice).meteringAvailable else{throw ContinuousAudioError.interrupted}
            await meter.attach(.alice,enabled:true)
            if meter.snapshot?.session.state.isOpen==true{await meter.act(.stop)}
            await model.start(continuous:true).value
            for _ in 0..<30 {if meter.snapshot?.session.state == .stopped{break};try await Task.sleep(for:.milliseconds(10))}
            guard model.transcripts.count>=8, meter.snapshot?.session.state == .stopped,
                  (meter.snapshot?.session.command_version ?? 0)>=3, source.stops>0 else{throw ContinuousAudioError.interrupted}
            print("Continuous native HTTP smoke passed: paced dual generated sources, heartbeat boundary, ordered transcripts and automatic cutoff. No capture/provider calls.")
        }catch{print("FAIL: continuous native HTTP smoke: \(model.message ?? meter.message ?? "invalid fixture result")");code=1}
        model.cancel(clear:true);_ = await meter.detach();return code
    }
}
