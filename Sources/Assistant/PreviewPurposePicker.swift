import SwiftUI

struct PreviewPurposePicker: View {
    @ObservedObject var answers: PreviewAnswerModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Test action", selection: $answers.purpose) {
                ForEach(PreviewAIPurpose.allCases) { Text($0.title).tag($0) }
            }.disabled(answers.isStreaming)
            Text("Manual simulations only. Summary and screen text use your typed input; no audio, screen capture or automatic AI runs.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
