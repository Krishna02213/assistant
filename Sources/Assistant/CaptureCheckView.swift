import SwiftUI

struct CaptureCheckPanel: View {
    @ObservedObject var model: CaptureCheckModel
    @ObservedObject var meter: PreviewMeterModel
    var managed = false
    var body: some View {
        DisclosureGroup("Real audio capture") {
            VStack(alignment: .leading, spacing: 6) {
                Text(managed ? "Capture microphone and system audio after your permission, for one second or up to 60 seconds. Audio goes through the backend to the configured transcription provider. The app and backend do not save it. Active time uses included minutes." : "Choose a one-second sample or continuous capture up to 60 seconds. Both capture microphone and system audio after your permission and send it only to the local relay. Nothing is saved; transcripts are simulated. Stop other sessions first. Permission/preparation is free; active relay time uses test minutes.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    if model.isRunning {
                        Button("Stop capture") { model.cancel(); Task { await model.waitForStop() } }
                    } else {
                    Button("Start capture check") { model.start() }
                        .disabled(model.isRunning || !meter.isEnabled || meter.isBusy || meter.needsRecovery || meter.snapshot?.session.state.isOpen == true)
                    Button("Listen up to 60s") { model.start(continuous: true) }
                        .disabled(model.isRunning || !meter.isEnabled || meter.isBusy || meter.needsRecovery || meter.snapshot?.session.state.isOpen == true)
                    }
                }
                Text(managed ? "Continuous mode relays one-second chunks. Source failure or Pause stops capture; restart explicitly. Transcription accuracy and live latency still need verification." : "Continuous mode keeps both sources open and relays one-second chunks. Buffer/source failure or Pause ends the check; restart explicitly. No real speech recognition is enabled.")
                    .font(.caption).foregroundStyle(.secondary)
                if let message = model.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                if !model.transcripts.isEmpty {
                    ScrollView { VStack(alignment: .leading) {
                        ForEach(model.transcripts) { value in Text("\(value.channel.rawValue): \(value.text)").font(.caption) }
                    } }.frame(maxHeight: 90)
                }
            }.padding(.top, 5)
        }.fixedSize(horizontal: false, vertical: true)
    }
}
