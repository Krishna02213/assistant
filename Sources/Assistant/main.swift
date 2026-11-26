import AppKit
import Foundation

let arguments = CommandLine.arguments

// Preview entry points execute before any original session/key/provider setup.
if arguments.contains("--account-selftest") || arguments.contains("--account-smoke") || arguments.contains("--meter-smoke") || arguments.contains("--answer-smoke") || arguments.contains("--action-smoke") || arguments.contains("--audio-smoke") || arguments.contains("--capture-smoke") || arguments.contains("--continuous-smoke") || arguments.contains("--managed-session-smoke") || arguments.contains("--subscription-smoke") || arguments.contains("--workflow-smoke") {
    Task { @MainActor in
        let code: Int32
        if arguments.contains("--workflow-smoke") { code = await IntegratedWorkflowTests.smoke() }
        else if arguments.contains("--subscription-smoke") { code = await SubscriptionPreviewTests.smoke() }
        else if arguments.contains("--managed-session-smoke") { code = await ManagedSessionTests.smoke() }
        else if arguments.contains("--continuous-smoke") { code = await ContinuousCaptureTests.smoke() }
        else if arguments.contains("--capture-smoke") { code = await CaptureCheckTests.smoke() }
        else if arguments.contains("--audio-smoke") { code = await AudioPreviewTests.smoke() }
        else if arguments.contains("--action-smoke") { code = await ActionPreviewTests.smoke() }
        else if arguments.contains("--answer-smoke") { code = await AnswerPreviewTests.smoke() }
        else if arguments.contains("--meter-smoke") { code = await MeterPreviewTests.smoke() }
        else if arguments.contains("--account-smoke") { code = await AccountPreviewTests.smoke() }
        else {
            let account = await AccountPreviewTests.run()
            let meter = await MeterPreviewTests.run()
            let answer = await AnswerPreviewTests.run()
            let files = await AccountFileTests.run()
            let actions = await ActionPreviewTests.run()
            let audio = await AudioPreviewTests.run()
            let capture = await CaptureCheckTests.run()
            let auth = await ManagedAuthTests.run()
            let continuous = await ContinuousCaptureTests.run()
            let managedSessions = await ManagedSessionTests.run()
            let subscriptions = await SubscriptionPreviewTests.run()
            let integrated = await IntegratedWorkflowTests.run()
            code = max(integrated, max(subscriptions, max(managedSessions, max(continuous, max(auth, max(capture, max(audio, max(actions, max(files, max(account, max(meter, answer)))))))))))
        }
        exit(code)
    }
    RunLoop.main.run()
    exit(1)
}

if arguments.contains("--selftest") {
    exit(SelfTest.run())
}

if !PersonalKeyMode.enabled && (arguments.contains("--account-preview") || Bundle.main.object(forInfoDictionaryKey: "AssistantAccountPreview") as? Bool == true) {
    MainActor.assumeIsolated {
        do {
            let environment = ProcessInfo.processInfo.environment
            let connection = try PreviewConnection.load(environment: environment)
            let configuration = try connection.map { try ManagedAuthConfiguration(project: $0.projectURL, key: $0.publishableKey) }
            let endpoint = connection?.backendURL ?? environment["ASSISTANT_PREVIEW_BACKEND_URL"] ?? "http://127.0.0.1:8787"
            let service = try PreviewBackendClient(endpoint: endpoint, managed: configuration != nil)
            let model = AccountPreviewModel(service: service, files: .localPreview())
            let auth = configuration.map { config in
                ManagedAuthController(configuration: config, service: SupabaseManagedAuth(configuration: config),
                    vault: ManagedKeychainStore(configuration: config, backend: endpoint), account: model)
            }
            let delegate = AccountPreviewDelegate(model: model, managedAuth: auth)
            let app = NSApplication.shared
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        } catch {
            print("Account preview requires valid local backend and public authentication configuration.")
            let delegate = PreviewConnectionRecoveryDelegate()
            let app = NSApplication.shared
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        }
    }
    exit(0)
}

if let index = arguments.firstIndex(of: "--meeting-audio-check"), arguments.count > index + 1 {
    MainActor.assumeIsolated { MeetingAudioCheck.run(path: arguments[index + 1]) }
    exit(0)
}

if arguments.contains("--capture-exclusion-test") {
    MainActor.assumeIsolated { CaptureExclusionTest.run() }
    exit(0)
}

// `--set-key anthropic|deepgram` saves the key from stdin to Keychain, so it never appears in process arguments.
if let index = arguments.firstIndex(of: "--set-key"), arguments.count > index + 1 {
    let value = (readLine() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    Keychain.set(value, for: arguments[index + 1])
    print(Keychain.get(arguments[index + 1]) == value ? "Saved" : "Could not save")
    exit(0)
}

if let index = arguments.firstIndex(of: "--e2e"), arguments.count > index + 1 {
    let model = arguments.firstIndex(of: "--model").map { arguments[$0 + 1] } ?? Settings.defaultModel
    E2ERunner(model: model).run(path: arguments[index + 1], provider: arguments.contains("--deepgram") ? .deepgram : .assemblyAI,
                                  diarize: !arguments.contains("--no-diarize"))
    exit(0)
}

// `--ask-image file "prompt"` checks the Read screen request with an image from disk.
if let index = arguments.firstIndex(of: "--ask-image"), arguments.count > index + 2 {
    let image = try! Data(contentsOf: URL(fileURLWithPath: arguments[index + 1])).base64EncodedString()
    let prompt = arguments[index + 2]
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            let client = ClaudeClient(apiKey: Keys.anthropic)
            let started = Date()
            var first = true
            for try await chunk in client.stream(model: Settings.defaultModel, effort: Settings.defaultEffort,
                                                 system: Prompts.system(profile: "", job: ""),
                                                 user: prompt, imageJPEGBase64: image) {
                if first {
                    print(String(format: "first text %.2fs", Date().timeIntervalSince(started)))
                    first = false
                }
                print(chunk, terminator: "")
            }
            print()
        } catch {
            print("error: \(error.localizedDescription)")
        }
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

if let index = arguments.firstIndex(of: "--replay"), arguments.count > index + 1 {
    let path = arguments[index + 1]
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        await Replay.run(path: path)
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

if arguments.contains("--latency-test") || arguments.contains("--emulate") {
    let runs = arguments.firstIndex(of: "--latency-test").flatMap { $0 + 1 < arguments.count ? Int(arguments[$0 + 1]) : nil } ?? 12
    let emulate = arguments.contains("--emulate")
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        if emulate { await Emulation.run() } else { await LatencyTest.run(runs: runs) }
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

// `--answer-test` asks a scripted conversation through the real prompt and checks each answer's shape.
if arguments.contains("--answer-test") {
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        await AnswerTest.run()
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

// `--tap-test` listens to system audio for 15 s and writes what it heard. Launch through `open` so
// macOS attributes the permission to this app.
if arguments.contains("--tap-test") {
    let box = TapTestBox()
    let capture = SystemAudioCapture()
    var outcome = "started"
    do {
        try capture.start(handler: { data, level in box.add(data, level: level) }, onFailure: { outcome = "failed: \($0)" })
    } catch {
        outcome = "failed: \(error.localizedDescription)"
    }
    Thread.sleep(forTimeInterval: 15)
    capture.stop()
    let report = "\(outcome) bytes=\(box.pcm.count) peak=\(box.peak)\n"
    try? report.write(to: Store.root.appendingPathComponent("tap_test.txt"), atomically: true, encoding: .utf8)
    // `--transcribe` only needs the "data" marker and a length field before the samples.
    try? (Data("data0000".utf8) + box.pcm).write(to: Store.root.appendingPathComponent("tap_test.wav"))
    exit(0)
}

// `--render-card out.png "question"` writes a real answer to an image, drawn as the overlay draws it.
if let index = arguments.firstIndex(of: "--render-card"), arguments.count > index + 2 {
    let question = arguments[index + 2]
    let semaphore = DispatchSemaphore(value: 0)
    let box = TextBox()
    Task.detached {
        let model = Settings.defaultModel
        do {
            for try await chunk in ClaudeClient(apiKey: Keys.anthropic).stream(
                model: model, effort: Settings.defaultEffort, system: Prompts.system(profile: Store.profile, job: Store.job),
                user: Prompts.user(transcript: "", question: question), thinking: ClaudeClient.fastThinking(for: model)) {
                box.text += chunk
            }
        } catch {
            print("error: \(error.localizedDescription)")
        }
        semaphore.signal()
    }
    semaphore.wait()
    print(box.text)
    MainActor.assumeIsolated {
        renderCardImage(question: question, text: box.text, to: URL(fileURLWithPath: arguments[index + 1]))
    }
    exit(0)
}

// `--import-resume file` saves a PDF or text resume as the default profile.
if let index = arguments.firstIndex(of: "--import-resume"), arguments.count > index + 1 {
    guard let text = Store.readDocument(URL(fileURLWithPath: arguments[index + 1])), !text.isEmpty else {
        print("Could not read that file")
        exit(1)
    }
    Store.profile = text
    print("Imported \(text.count) characters")
    exit(0)
}

// `--benchmark [runs]` measures real Claude latency for the current key.
if let index = arguments.firstIndex(of: "--benchmark") {
    let runs = arguments.count > index + 1 ? Int(arguments[index + 1]) ?? 5 : 5
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        await Benchmark.run(runs: runs)
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

// `--classify "text"` checks the live question classifier.
if let index = arguments.firstIndex(of: "--classify"), arguments.count > index + 1 {
    let text = arguments[index + 1]
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        let started = Date()
        do {
            let result = try await ClaudeClient(apiKey: Keys.anthropic).intent(of: text, context: "")
            print(String(format: "%@ %.2fs: %@", result.rawValue, Date().timeIntervalSince(started), text))
        } catch {
            print("error: \(error.localizedDescription)")
        }
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

// `--transcribe file.wav` streams 16 kHz mono PCM to Deepgram in real time and prints the events.
if let index = arguments.firstIndex(of: "--transcribe"), arguments.count > index + 1 {
    let wav = try! Data(contentsOf: URL(fileURLWithPath: arguments[index + 1]))
    let start = wav.range(of: Data("data".utf8))!.upperBound + 4
    let pcm = wav[start...]
    let provider: SpeechProvider = arguments.contains("--assemblyai") ? .assemblyAI : .deepgram
    let audioStart = Date()
    let speechSeconds = Double(pcm.count) / 32_000
    let stream = TranscriptionStream(provider: provider, language: "en", diarize: true, endpointingMs: 250, onEvent: { event in
        switch event {
        case .interim: break
        case .final(let parts, let speechFinal):
            for part in parts { print("speaker \(part.speaker): \(part.text)") }
            if !parts.isEmpty {
                print(String(format: "-- final at %.2fs (speech ends %.2fs)%@", Date().timeIntervalSince(audioStart), speechSeconds, speechFinal ? " end_of_turn" : ""))
            }
        case .utteranceEnd: print("-- utterance_end")
        }
    }, onStatus: { print("status: \($0 ?? "ok")") })
    stream.start()
    var offset = pcm.startIndex
    var chunk = 0
    // Pacing against the start time avoids the drift that repeated short sleeps build up.
    while offset < pcm.endIndex {
        let end = min(offset + 3_200, pcm.endIndex)
        stream.send(Data(pcm[offset..<end]))
        offset = end
        chunk += 1
        Thread.sleep(until: audioStart.addingTimeInterval(Double(chunk) * 0.1))
    }
    // Trailing silence lets the endpointer fire, as it would in a real pause.
    for _ in 0..<30 {
        stream.send(Data(count: 3_200))
        chunk += 1
        Thread.sleep(until: audioStart.addingTimeInterval(Double(chunk) * 0.1))
    }
    stream.stop()
    sleep(2)
    exit(0)
}

// `--ask "question"` checks the Claude connection from a terminal.
if let index = arguments.firstIndex(of: "--ask"), arguments.count > index + 1 {
    let question = arguments[index + 1]
    let semaphore = DispatchSemaphore(value: 0)
    let box = ExitBox()
    Task.detached {
        do {
            let client = ClaudeClient(apiKey: Keys.anthropic)
            let system = Prompts.system(profile: Store.profile, job: Store.job)
            let started = Date()
            var first = true
            for try await chunk in client.stream(model: Settings.defaultModel, effort: Settings.defaultEffort, system: system,
                                                 user: Prompts.user(transcript: "", question: question)) {
                if first {
                    FileHandle.standardError.write(Data(String(format: "first token %.2fs\n", Date().timeIntervalSince(started)).utf8))
                    first = false
                }
                print(chunk, terminator: "")
            }
            print()
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            box.code = 1
        }
        semaphore.signal()
    }
    semaphore.wait()
    exit(box.code)
}

final class TapTestBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var pcm = Data()
    private(set) var peak: Float = 0

    func add(_ data: Data, level: Float) {
        lock.lock()
        pcm.append(data)
        peak = max(peak, level)
        lock.unlock()
    }
}

final class TextBox: @unchecked Sendable {
    var text = ""
}

final class ExitBox: @unchecked Sendable {
    var code: Int32 = 0
}

MainActor.assumeIsolated {
    let delegate = AppDelegate(demo: arguments.contains("--demo"))
    let app = NSApplication.shared
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
