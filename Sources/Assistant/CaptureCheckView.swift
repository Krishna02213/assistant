import SwiftUI

struct CaptureCheckPanel: View {
    @ObservedObject var model: CaptureCheckModel
    @ObservedObject var meter: PreviewMeterModel
    var body: some View {
        DisclosureGroup("Real audio capture check") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Starts microphone and system-audio capture after your permission. Collects one second per source, then sends it only to the local relay. Nothing is saved; transcript output is simulated. Stop any session first. Permission/preparation time is free; active relay time uses test minutes.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Start capture check") { model.start() }
                        .disabled(model.isRunning || !meter.isEnabled || meter.isBusy || meter.needsRecovery || meter.snapshot?.session.state.isOpen == true)
                    if model.isRunning { Button("Cancel capture") { model.cancel() } }
                }
                if let message = model.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                ForEach(model.transcripts) { value in Text("\(value.channel.rawValue): \(value.text)").font(.caption) }
            }.padding(.top, 5)
        }.fixedSize(horizontal: false, vertical: true)
    }
}
