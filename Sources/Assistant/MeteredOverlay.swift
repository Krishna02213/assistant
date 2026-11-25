import AppKit
import SwiftUI

// Uses only the account preview's backend adapters. Never creates SessionController.
struct MeteredOverlayView: View {
    @ObservedObject var account: AccountPreviewModel
    @ObservedObject var meter: PreviewMeterModel
    @ObservedObject var answers: PreviewAnswerModel
    @State private var fontSize = 14.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Assistant", systemImage: "waveform.circle.fill").font(.headline)
                Spacer()
                Text(account.snapshot?.managedAI == true ? "MANAGED AI" : "SIMULATED").font(.caption.bold()).foregroundStyle(.teal)
            }
            Text(account.snapshot?.account.email ?? "Signed out").font(.caption).foregroundStyle(.secondary)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                HStack {
                    Text(meter.needsRecovery ? "Recovery needed" : (meter.snapshot?.session.state.title ?? "Ready"))
                    Spacer()
                    let seconds = meter.remainingSeconds() ?? account.snapshot.map { $0.wallet.available_seconds + $0.wallet.reserved_seconds } ?? 0
                    Text("\(seconds / 60)m \(seconds % 60)s remaining").monospacedDigit()
                }.font(.callout)
            }
            HStack {
                if meter.snapshot?.session.state.isOpen == true {
                    if meter.snapshot?.session.state == .paused {
                        Button("Resume") { Task { await meter.act(.resume) } }.disabled(meter.isBusy || meter.needsRecovery)
                    } else {
                        Button("Pause") { Task { await meter.act(.pause) } }.disabled(meter.isBusy || meter.needsRecovery)
                    }
                    Button("Stop") { Task { await meter.act(.stop) } }.disabled(meter.isBusy)
                } else {
                    Button(account.snapshot?.managedAI == true ? "Start session" : "Start test session") { Task { await meter.start() } }
                        .disabled(meter.isBusy || meter.needsRecovery || !meter.isEnabled ||
                                  (meter.remainingSeconds() ?? account.snapshot?.wallet.available_seconds ?? 0) <= 0)
                }
                if meter.needsRecovery {
                    Button("Recover") { Task { await meter.recover() } }.disabled(meter.isBusy)
                }
                Spacer()
                Button { answers.previous() } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Previous answer").disabled(answers.selectedAnswer == 0)
                Text(answers.answerCount == 0 ? "0 / 0" : "\(answers.selectedAnswer + 1) / \(answers.answerCount)")
                    .font(.caption).monospacedDigit()
                Button { answers.next() } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("Next answer").disabled(answers.selectedAnswer >= answers.answerCount - 1)
            }
            Divider()
            ScrollView {
            VStack(alignment:.leading,spacing:8) {
            if account.snapshot?.managedAI != true || account.snapshot?.managedActions == true { PreviewPurposePicker(answers: answers, managed: account.snapshot?.managedAI == true) }
            PreviewAudioPanel(audio: account.audio, meter: meter)
            CaptureCheckPanel(model: account.captureCheck, meter: meter, managed: account.snapshot?.managedAI == true)
            AutomaticAnswerPanel(model:account.automatic,meter:meter) { text in answers.question = text; answers.purpose = .answer }
            if account.snapshot?.managedActions == true { ReviewedScreenshotPanel(model:account.screenshot,meter:meter) }
            }
            }.frame(maxHeight:300)
            ScrollView {
                if let card = answers.displayedCard {
                    CardView(card: card, fontSize: fontSize).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("Start a session, then type a question below.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let message = answers.message ?? meter.message {
                Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                TextField("Type test input…", text: $answers.question)
                    .accessibilityLabel("Overlay question")
                    .onSubmit(ask)
                Button(answers.purpose == .answer ? "Ask" : "Run test", action: ask)
                    .disabled(answers.isStreaming || meter.activeAnswerContext == nil || answers.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if answers.isStreaming { Button("Cancel", action: answers.cancel) }
            }
            HStack {
                Text("Text size").font(.caption)
                Slider(value: $fontSize, in: 12...22, step: 1).frame(width: 100).accessibilityLabel("Answer text size")
                Spacer()
                Button("Clear history") { answers.clear() }
            }
            Text(account.snapshot?.managedAI == true ? "Minutes run until paused or stopped. Closing this window pauses the session. Screenshots upload only after review and Send. Profile context and automatic answers are opt-in." : "Test minutes run until paused or stopped. Sample transcripts never trigger automatic AI requests.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(18).frame(minWidth: 480, minHeight: 480)
        .background(.regularMaterial)
    }

    private func ask() {
        // Return and button actions use the same gate, including while renewing.
        guard !answers.isStreaming, meter.activeAnswerContext != nil else { return }
        answers.submit { meter.activeAnswerContext }
    }
}

@MainActor
final class MeteredOverlayController: NSObject, NSWindowDelegate {
    private let model: AccountPreviewModel
    private var panel: OverlayPanel?

    init(model: AccountPreviewModel) { self.model = model }

    func show() {
        guard model.snapshot?.meteringAvailable == true else { return }
        if panel == nil {
            let value = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                                     styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
            // Legacy capture exclusion: best effort, not a ScreenCaptureKit guarantee.
            value.sharingType = .none
            value.title = "Assistant — Metered Preview"
            value.level = .floating
            value.hidesOnDeactivate = false
            value.isReleasedWhenClosed = false
            value.minSize = NSSize(width: 500, height: 520)
            value.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            value.delegate = self
            value.contentView = NSHostingView(rootView: MeteredOverlayView(account: model, meter: model.meter,
                answers: model.answers))
            value.center()
            panel = value
        }
        panel?.sharingType = .none
        panel?.makeKeyAndOrderFront(nil)
    }

    func closeWorkspace() {
        model.answers.cancel()
        model.audio.stop()
        model.captureCheck.cancel()
        panel?.orderOut(nil)
        let accountID = model.snapshot?.account.id
        Task {
            guard accountID != nil, model.snapshot?.account.id == accountID else { return }
            await model.meter.suspend()
            guard model.snapshot?.account.id == accountID else { return }
            await model.refresh()
        }
    }

    func dismissForAccountChange() {
        // Logout/switch clears memory and settles the session in AccountPreviewModel.
        panel?.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { closeWorkspace(); return false }
}
