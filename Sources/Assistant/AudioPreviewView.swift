import SwiftUI

struct PreviewAudioPanel: View {
    @ObservedObject var audio: PreviewAudioModel
    @ObservedObject var meter: PreviewMeterModel
    var body: some View {
        DisclosureGroup("Audio relay test") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sends 100 ms of generated silence on each channel. No microphone or call is captured. Session time must be running. In managed mode this invokes the configured transcription provider.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Send silence pair") { audio.sendSilencePair { meter.activeAnswerContext } }
                        .disabled(audio.isRunning || meter.activeAnswerContext == nil)
                    if audio.isRunning { Button("Cancel fixtures") { audio.stop() } }
                    Button("Clear transcripts") { audio.stop(clear: true) }
                }
                if let message = audio.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                if !audio.transcripts.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(audio.transcripts) { item in
                                Text("\(item.channel == .me ? "Me" : "Them") #\(item.sequence): \(item.text.isEmpty ? "(no speech)" : item.text)")
                                    .font(.caption).textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 90)
                }
            }.padding(.top, 5)
        }
    }
}
