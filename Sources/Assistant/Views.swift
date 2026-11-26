import AppKit
import SwiftUI

enum Settings {
    static let visibleInShare = "visibleInShare"
    static let minimumBackgroundOpacity = 0.05
    static let backgroundOpacity = "glassOpacity"
    static let textOpacity = "textOpacity"
    static let fontSize = "fontSize"
    static let model = "model"
    static let effort = "effort"
    static let language = "language"
    static let showTranscript = "showTranscript"
    static let autoAnswer = "autoAnswer"
    static let soloTest = "soloTest"
    static let speechProvider = "speechProvider"
    static let transcriptionSpeed = "transcriptionSpeed"
    static let triggerSensitivity = "triggerSensitivity"
    static let answerFormat = "answerFormat"
    static let answerLength = "answerLength"
    static let tone = "tone"
    static let defaultModel = "claude-sonnet-5-5"
    static let defaultEffort = "low"
}

// MARK: - Overlay

private struct GlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct OverlayView: View {
    @ObservedObject var session: SessionController
    @AppStorage(Settings.backgroundOpacity) private var backgroundOpacity = 1.0
    @AppStorage(Settings.textOpacity) private var textOpacity = 0.9
    @AppStorage(Settings.fontSize) private var fontSize = 14.0
    @AppStorage(Settings.showTranscript) private var showTranscript = true
    @AppStorage(Settings.visibleInShare) private var visibleInShare = false
    @State private var typed = ""
    @State private var showMonitor = false
    @State private var showControls = ProcessInfo.processInfo.environment["ASSISTANT_SHOW_CONTROLS"] != nil
    var openSettings: () -> Void
    var hide: () -> Void
    var toggleClickThrough: () -> Void
    var quit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if PersonalKeyMode.enabled {
                Text("Personal API key · billed by your providers").font(.caption).foregroundStyle(.secondary)
            }
            toolbar
            HStack {
                ResumeUploadButton()
                Spacer()
                Toggle("Visible in share", isOn: $visibleInShare)
                    .toggleStyle(.switch).controlSize(.mini)
                    .font(.system(size: 11))
                    .help("On: allow capture. Off: request exclusion; meeting apps may still capture Assistant.")
            }
            if showMonitor {
                MeetingScreenMonitorView(monitor: session.screenMonitor, answer: session.answerScreenQuestion)
            }
            if session.isRunning, !session.callAudioStatus.isEmpty {
                Text(session.callAudioStatus).font(.system(size: 10)).foregroundStyle(.white.opacity(0.75))
            }
            if let status = session.status {
                Text(status).font(.system(size: 11)).foregroundStyle(.yellow)
            }
            if showControls {
                ControlsPanel(session: session, openSettings: openSettings, hide: hide, toggleClickThrough: toggleClickThrough)
            } else {
                answerArea
                if showTranscript { transcript }
                askField
            }
        }
        .padding(12)
        .onChange(of: visibleInShare) { _, _ in WindowCapturePolicy.apply() }
        .opacity(textOpacity)
        .background {
            GlassBackground().opacity(backgroundOpacity)
        }
        .animation(.easeInOut(duration: 0.18), value: backgroundOpacity)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(min(0.25, backgroundOpacity + 0.05))))
        .foregroundStyle(.white)
        // The outline keeps text readable at very low background opacity, even over bright video.
        .shadow(color: .black.opacity(0.9), radius: 1)
        .shadow(color: .black.opacity(0.6), radius: 3)
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button(action: session.toggle) {
                Label(session.isRunning ? "Stop" : "Start", systemImage: session.isRunning ? "stop.fill" : "play.fill")
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(session.isRunning ? Color.red.opacity(0.75) : Color.green.opacity(0.75))
                    .clipShape(Capsule())
                    .fixedSize()
            }
            .help("Start or stop listening")
            LevelBar(label: "Me", level: session.micLevel).fixedSize()
            LevelBar(label: "Them", level: session.systemLevel).fixedSize()
            Spacer()
            Toggle(session.autoDetect ? "Auto" : "Manual", isOn: $session.autoDetect)
                .toggleStyle(.switch).controlSize(.mini).fixedSize()
                .help("Auto answers detected questions. Manual waits for Answer or ⌘⌥↩ (⌘⌥A to switch)")
            Button("Answer", action: session.answerNow).help("Answer now (⌘⌥↩)")
            Button { showMonitor.toggle() } label: {
                Image(systemName: session.screenMonitor.isMonitoring ? "eye.fill" : "eye")
            }.help("Monitor a meeting window for questions")
            Button("Screen", action: session.readScreen).help("Read what's on your screen and answer it")
            Button { session.showPrevious() } label: { Image(systemName: "chevron.left") }
                .disabled(session.selectedCard == 0)
            Button { session.showNext() } label: { Image(systemName: "chevron.right") }
                .disabled(session.selectedCard >= session.cards.count - 1)
            Button { showTranscript.toggle() } label: { Image(systemName: "text.bubble") }.help("Transcript")
            Button { showControls.toggle() } label: {
                Image(systemName: showControls ? "gearshape.fill" : "gearshape")
            }
            .help("Show or hide controls")
            Button(action: cycleGlassOpacity) {
                Text("\(Int((backgroundOpacity * 100).rounded()))%")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .frame(width: 30, height: 22)
                    .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
            }
            .accessibilityLabel("Glass opacity")
            .accessibilityValue("\(Int((backgroundOpacity * 100).rounded())) percent")
            .help("Glass \(Int((backgroundOpacity * 100).rounded()))% — click for more transparency; cycles back to 100%")
            Button(action: quit) { Image(systemName: "xmark") }.help("Quit Assistant (⌘⌥Q)")
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
    }

    private func cycleGlassOpacity() {
        let levels = [1.0, 0.7, 0.3, 0.2, Settings.minimumBackgroundOpacity]
        backgroundOpacity = levels.first { $0 < backgroundOpacity - 0.001 } ?? 1.0
    }

    @ViewBuilder private var answerArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if session.cards.indices.contains(session.selectedCard) {
                        CardView(card: session.cards[session.selectedCard], fontSize: fontSize)
                    } else {
                        Text(session.isRunning ? "Listening…" : "Click Start when your call begins")
                            .font(.system(size: fontSize)).opacity(0.7)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("top")
            }
            .frame(maxHeight: .infinity)
            .onChange(of: session.scrollRequest) { _, value in
                withAnimation { proxy.scrollTo(value > 0 ? "end" : "top", anchor: value > 0 ? .bottom : .top) }
            }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(session.segments.suffix(30)) { segment in
                        TranscriptLine(label: segment.speaker.label, text: segment.text, color: color(for: segment.speaker))
                    }
                    if !session.interimThem.isEmpty {
                        TranscriptLine(label: "…", text: session.interimThem, color: .orange).opacity(0.7)
                    }
                    if !session.interimMe.isEmpty {
                        TranscriptLine(label: "Me", text: session.interimMe, color: .mint).opacity(0.7)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 90)
            .onChange(of: session.segments.count) { proxy.scrollTo("bottom") }
            .onChange(of: session.interimThem) { proxy.scrollTo("bottom") }
        }
    }

    private var askField: some View {
        TextField("Type a question…", text: $typed)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .onSubmit {
                if typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    session.answerScreenQuestion()
                } else { session.ask(typed) }
                typed = ""
            }
    }

    private func color(for speaker: Speaker) -> Color {
        switch speaker {
        case .me: return .mint
        case .interviewer(let n): return [.orange, .cyan, .pink, .yellow][n % 4]
        }
    }
}

/// Every setting used during a call, inside the overlay so nothing needs a hotkey or another window.
private struct ControlsPanel: View {
    @ObservedObject var session: SessionController
    @AppStorage(Settings.backgroundOpacity) private var backgroundOpacity = 1.0
    @AppStorage(Settings.textOpacity) private var textOpacity = 0.9
    @AppStorage(Settings.fontSize) private var fontSize = 14.0
    @AppStorage(Settings.showTranscript) private var showTranscript = true
    @AppStorage(Settings.speechProvider) private var speechProvider = SpeechProvider.assemblyAI.rawValue
    @AppStorage(Settings.transcriptionSpeed) private var transcriptionSpeed = "fast"
    @AppStorage(Settings.triggerSensitivity) private var triggerSensitivity = "balanced"
    @AppStorage(Settings.model) private var model = Settings.defaultModel
    @AppStorage(Settings.effort) private var effort = Settings.defaultEffort
    @AppStorage(Settings.answerFormat) private var answerFormat = "bullet"
    @AppStorage(Settings.answerLength) private var answerLength = "balanced"
    @AppStorage(Settings.tone) private var tone = "casual"
    @AppStorage(Settings.language) private var language = "en"
    @AppStorage(Settings.soloTest) private var soloTest = false
    var openSettings: () -> Void
    var hide: () -> Void
    var toggleClickThrough: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                row("Answering") {
                    Picker("", selection: $session.autoDetect) {
                        Text("Auto").tag(true)
                        Text("Manual").tag(false)
                    }
                }
                row("Sensitivity") {
                    Picker("", selection: $triggerSensitivity) {
                        Text("Snappy").tag("snappy")
                        Text("Balanced").tag("balanced")
                        Text("Cautious").tag("cautious")
                    }
                }
                row("Model") {
                    Picker("", selection: $model) {
                        Text("Opus").tag("claude-opus-5-5")
                        Text("Sonnet").tag("claude-sonnet-5-5")
                        Text("Haiku").tag("claude-haiku-5-5")
                    }
                }
                row("Effort") {
                    Picker("", selection: $effort) {
                        Text("Low").tag("low")
                        Text("Medium").tag("medium")
                        Text("High").tag("high")
                    }
                }
                row("Length") {
                    Picker("", selection: $answerLength) {
                        Text("Brief").tag("brief")
                        Text("Balanced").tag("balanced")
                        Text("Thorough").tag("thorough")
                    }
                }
                row("Format") {
                    Picker("", selection: $answerFormat) {
                        Text("Bullet").tag("bullet")
                        Text("STAR").tag("star")
                    }
                }
                row("Tone") {
                    Picker("", selection: $tone) {
                        Text("Pro").tag("professional")
                        Text("Casual").tag("casual")
                        Text("Direct").tag("direct")
                    }
                }
                row("Text size") {
                    Picker("", selection: $fontSize) {
                        Text("Small").tag(12.0)
                        Text("Medium").tag(14.0)
                        Text("Large").tag(17.0)
                    }
                }
                slider("Glass", value: $backgroundOpacity, range: Settings.minimumBackgroundOpacity...1)
                slider("Text", value: $textOpacity, range: 0.2...1)
                Text("Applies from the next Start:").font(.system(size: 10)).opacity(0.75)
                row("Transcriber") {
                    Picker("", selection: $speechProvider) {
                        ForEach(SpeechProvider.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                    }
                }
                row("Speed") {
                    Picker("", selection: $transcriptionSpeed) {
                        Text("Standard").tag("standard")
                        Text("Fast").tag("fast")
                    }
                }
                row("Language") {
                    Picker("", selection: $language) {
                        Text("English").tag("en")
                        Text("Mixed").tag("multi")
                    }
                }
                Toggle("Solo test: treat my mic as the interviewer", isOn: $soloTest)
                    .toggleStyle(.switch).controlSize(.mini)
                    .help("Practice alone by speaking questions yourself. Turn this off for real calls.")
                HStack {
                    Toggle("Transcript", isOn: $showTranscript).toggleStyle(.switch).controlSize(.mini)
                    Spacer()
                    Button("Hide window", action: hide).help("Click the Dock icon to bring it back")
                    Button("Click-through", action: toggleClickThrough).help("Clicks pass through. Click the Dock icon to undo")
                    Button("Keys & resume", action: openSettings)
                }
                .font(.system(size: 11))
            }
            .font(.system(size: 11))
        }
        .frame(maxHeight: .infinity)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(title).frame(width: 74, alignment: .leading)
            content().pickerStyle(.segmented).labelsHidden().controlSize(.small)
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 6) {
            Text(title).frame(width: 74, alignment: .leading)
            Slider(value: value, in: range, step: 0.05).controlSize(.small)
            Text("\(Int((value.wrappedValue * 100).rounded()))%").frame(width: 36, alignment: .trailing)
        }
    }
}

private struct TranscriptLine: View {
    let label: String
    let text: String
    let color: Color

    var body: some View {
        (Text(label + "  ").foregroundColor(color).bold() + Text(text))
            .font(.system(size: 11))
    }
}

private struct LevelBar: View {
    let label: String
    let level: Float

    var body: some View {
        HStack(spacing: 3) {
            Text(label).font(.system(size: 10))
            GeometryReader { geometry in
                Capsule().fill(.white.opacity(0.2)).overlay(alignment: .leading) {
                    Capsule().fill(.green).frame(width: geometry.size.width * CGFloat(level))
                }
            }
            .frame(width: 26, height: 4)
        }
    }
}

/// `--render-card` draws an answer the way the overlay does, to check the layout without running a session.
@MainActor
func renderCardImage(question: String, text: String, to url: URL) {
    let card = AnswerCard(question: question, text: text, firstTokenLatency: 0.9, isStreaming: false)
    let view = CardView(card: card, fontSize: 14)
        .padding(12)
        .frame(width: 460, alignment: .leading)
        .foregroundStyle(.white)
        .background(.black.opacity(0.85))
        .environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: url)
}

struct CardView: View {
    let card: AnswerCard
    let fontSize: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text(card.question).font(.system(size: fontSize - 2)).italic().opacity(0.75).lineLimit(3)
                Spacer()
                if let latency = card.firstTokenLatency {
                    Text(String(format: "%.1fs", latency)).font(.system(size: 10, design: .monospaced)).opacity(0.6)
                } else if card.isStreaming {
                    ProgressView().controlSize(.mini)
                }
            }
            ForEach(card.sections) { section in
                VStack(alignment: .leading, spacing: 3) {
                    if !section.title.isEmpty {
                        Text(section.title.uppercased())
                            .font(.system(size: 10, weight: .bold)).tracking(0.6)
                            .foregroundStyle(section.title == "Short" ? Color.green : section.title == "Notes" ? Color.orange : Color.cyan)
                    }
                    ForEach(Array(section.blocks.enumerated()), id: \.offset) { _, block in
                        blockView(block, emphasized: section.title == "Short")
                    }
                }
            }
            if let error = card.error {
                Text(error).font(.system(size: 12)).foregroundStyle(.red)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func blockView(_ block: AnswerBlock, emphasized: Bool) -> some View {
        switch block {
        case .text(let text):
            Text(inline(text)).font(.system(size: fontSize, weight: emphasized ? .semibold : .regular))
        case .part(let title):
            Text(inline(title))
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(Color.cyan)
                .padding(.top, 6)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("•")
                Text(inline(text)).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: fontSize, weight: emphasized ? .semibold : .regular))
        case .code(let code):
            Text(code)
                .font(.system(size: fontSize - 2, design: .monospaced))
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
    }

    private func inline(_ text: String) -> AttributedString {
        // While streaming, a highlight can be open with its closing marker still to come.
        var source = text
        if source.components(separatedBy: "**").count.isMultiple(of: 2), let open = source.range(of: "**", options: .backwards) {
            source.removeSubrange(open)
        }
        var result = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(source)
        for run in result.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
            result[run.range].foregroundColor = .yellow
        }
        return result
    }
}

// MARK: - Settings

struct SettingsView: View {
    @AppStorage(Settings.backgroundOpacity) private var backgroundOpacity = 1.0
    @AppStorage(Settings.textOpacity) private var textOpacity = 0.9
    @AppStorage(Settings.fontSize) private var fontSize = 14.0
    @AppStorage(Settings.model) private var model = Settings.defaultModel
    @AppStorage(Settings.effort) private var effort = Settings.defaultEffort
    @AppStorage(Settings.language) private var language = "en"
    @AppStorage(Settings.transcriptionSpeed) private var transcriptionSpeed = "fast"
    @AppStorage(Settings.triggerSensitivity) private var triggerSensitivity = "balanced"
    @AppStorage(Settings.answerFormat) private var answerFormat = "bullet"
    @AppStorage(Settings.answerLength) private var answerLength = "balanced"
    @AppStorage(Settings.tone) private var tone = "casual"
    @State private var anthropicKey = PersonalKeyMode.enabled ? "" : Keychain.get("anthropic") ?? ""
    @State private var deepgramKey = PersonalKeyMode.enabled ? "" : Keychain.get("deepgram") ?? ""
    @State private var assemblyAIKey = PersonalKeyMode.enabled ? "" : Keychain.get("assemblyai") ?? ""
    @AppStorage(Settings.speechProvider) private var speechProvider = SpeechProvider.assemblyAI.rawValue
    @State private var profile = Store.profile
    @State private var job = Store.job

    var body: some View {
        TabView {
            Form {
                Section("API keys (stored in Keychain)") {
                    if PersonalKeyMode.enabled { PersonalAPIKeyFields() }
                    else {
                    SecureField("Deepgram", text: $deepgramKey)
                        .onChange(of: deepgramKey) { Keychain.set(deepgramKey, for: "deepgram") }
                    SecureField("AssemblyAI", text: $assemblyAIKey)
                        .onChange(of: assemblyAIKey) { Keychain.set(assemblyAIKey, for: "assemblyai") }
                    SecureField("Anthropic", text: $anthropicKey)
                        .onChange(of: anthropicKey) { Keychain.set(anthropicKey, for: "anthropic") }
                    }
                }
                Section("Appearance") {
                    Slider(value: $backgroundOpacity, in: Settings.minimumBackgroundOpacity...1, step: 0.05) {
                        Text("Glass \(Int((backgroundOpacity * 100).rounded()))%")
                    }
                    Slider(value: $textOpacity, in: 0.2...1, step: 0.05) { Text("Text \(Int(textOpacity * 100))%") }
                    Picker("Text size", selection: $fontSize) {
                        Text("Small").tag(12.0)
                        Text("Medium").tag(14.0)
                        Text("Large").tag(17.0)
                    }
                    .pickerStyle(.segmented)
                }
                Section("Listening") {
                    Picker("Transcription provider", selection: $speechProvider) {
                        ForEach(SpeechProvider.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Transcription speed", selection: $transcriptionSpeed) {
                        Text("Standard").tag("standard")
                        Text("Fast").tag("fast")
                    }
                    .pickerStyle(.segmented)
                    Picker("Trigger sensitivity", selection: $triggerSensitivity) {
                        Text("Snappy").tag("snappy")
                        Text("Balanced").tag("balanced")
                        Text("Cautious").tag("cautious")
                    }
                    .pickerStyle(.segmented)
                    Text("Sets how long a pause must last before a question counts as finished. Cautious suits slow speakers.")
                        .font(.caption)
                }
                Section("Answers") {
                    Picker("Format", selection: $answerFormat) {
                        Text("Bullet").tag("bullet")
                        Text("STAR").tag("star")
                    }
                    .pickerStyle(.segmented)
                    Picker("Length", selection: $answerLength) {
                        Text("Brief").tag("brief")
                        Text("Balanced").tag("balanced")
                        Text("Thorough").tag("thorough")
                    }
                    .pickerStyle(.segmented)
                    Picker("Tone", selection: $tone) {
                        Text("Professional").tag("professional")
                        Text("Casual").tag("casual")
                        Text("Direct").tag("direct")
                    }
                    .pickerStyle(.segmented)
                    Picker("Model", selection: $model) {
                        Text("Claude Opus 5.5 (best)").tag("claude-opus-5-5")
                        Text("Claude Sonnet 5.5").tag("claude-sonnet-5-5")
                        Text("Claude Haiku 5.5 (fastest)").tag("claude-haiku-5-5")
                    }
                    Picker("Effort", selection: $effort) {
                        Text("Low (fastest)").tag("low")
                        Text("Medium").tag("medium")
                        Text("High").tag("high")
                    }
                    Picker("Speech language", selection: $language) {
                        Text("English (all accents)").tag("en")
                        Text("Mixed languages").tag("multi")
                    }
                }
                Section {
                    Button("Open saved sessions") { NSWorkspace.shared.open(Store.sessionsDir) }
                }
            }
            .formStyle(.grouped)
            .tabItem { Text("General") }

            VStack(alignment: .leading) {
                HStack {
                    Text("Resume (optional). Answers use a general DevOps/SRE/platform profile when empty.").font(.caption)
                    Spacer()
                    ResumeUploadButton()
                }
                TextEditor(text: $profile).font(.system(size: 12, design: .monospaced))
                    .onChange(of: profile) { if profile != Store.profile { Store.profile = profile } }
                    .onReceive(NotificationCenter.default.publisher(for: .assistantResumeChanged)) { _ in profile = Store.profile }
                Text("Current role (optional): company and job description. Applies from the next session.").font(.caption)
                TextEditor(text: $job).font(.system(size: 12, design: .monospaced))
                    .onChange(of: job) { Store.job = job }
            }
            .padding()
            .tabItem { Text("Context") }

            HotkeyList().tabItem { Text("Hotkeys") }
        }
        .frame(width: 520, height: 560)
    }
}

private struct HotkeyList: View {
    private let rows = [
        ("⌘⌥S", "Start or stop session"), ("⌘⌥↩", "Answer now"), ("⌘⌥A", "Toggle automatic answers"),
        ("⌘⌥H", "Hide or show overlay"), ("⌘⌥L", "Toggle click-through"), ("⌘⌥↑ / ↓", "Background opacity"),
        ("⌘⌥← / →", "Previous or next answer"), ("⌘⌥J / K", "Scroll answer down or up"), ("⌘⌥Q", "Quit Assistant"),
    ]

    var body: some View {
        Grid(alignment: .leading) {
            ForEach(rows, id: \.0) { row in
                GridRow {
                    Text(row.0).font(.system(.body, design: .monospaced))
                    Text(row.1)
                }
            }
        }
        .padding()
    }
}


private struct MeetingScreenMonitorView: View {
    @ObservedObject var monitor: MeetingScreenMonitor
    var answer: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Meeting window", selection: $monitor.selectedWindow) {
                    Text("Choose window…").tag(CGWindowID(0))
                    ForEach(monitor.windows, id: \.windowID) { window in
                        Text(MeetingScreenMonitor.label(window)).tag(window.windowID)
                    }
                }.labelsHidden()
                Button { monitor.refreshWindows() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(monitor.isLoading).help("Refresh meeting windows")
                Button(monitor.isMonitoring ? "Pause" : "Monitor") {
                    if monitor.isMonitoring { monitor.stop() } else { monitor.start() }
                }.disabled(!monitor.isMonitoring && monitor.selectedWindow == 0)
            }
            Text(monitor.message).font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
            if !monitor.question.isEmpty {
                TextEditor(text: $monitor.question)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(height: 110)
                    .background(.black.opacity(0.18))
                    .accessibilityLabel("Detected screen question, editable")
                HStack {
                    Button("Answer ↩", action: answer)
                    Button("Dismiss") { monitor.dismissQuestion() }
                    Spacer()
                    Text("API call only when you answer").font(.system(size: 10))
                }
            }
        }
        .padding(8)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .onAppear { monitor.refreshWindows() }
    }
}
