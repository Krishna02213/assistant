import SwiftUI

struct PreviewPurposePicker: View {
    @ObservedObject var answers: PreviewAnswerModel
    var managed = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(managed ? "Action" : "Test action", selection: $answers.purpose) {
                ForEach(PreviewAIPurpose.allCases) { Text($0.title).tag($0) }
            }.disabled(answers.isStreaming)
            Text(managed ? "Explicit requests only. Summary and reviewed screen text use the input you provide; no image is uploaded and no automatic AI request runs." : "Manual simulations only. Summary and screen text use your typed input; no audio, screen capture or automatic AI runs.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
