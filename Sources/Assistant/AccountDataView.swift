import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PreviewAccountDataView: View {
    @ObservedObject var data: PreviewAccountDataModel
    var body: some View {
        DisclosureGroup("Resume, job & saved history") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Saved only for this sample account on this Mac. Profile text is not sent to the simulated AI. Each editor allows up to 100 KB of UTF-8 text.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Resume").font(.headline)
                TextEditor(text: $data.resume).frame(height: 90).accessibilityLabel("Account resume")
                Button("Import resume text…") { chooseFile(resume: true) }
                Text("Job details").font(.headline)
                TextEditor(text: $data.job).frame(height: 70).accessibilityLabel("Account job details")
                Button("Import job text…") { chooseFile(resume: false) }
                Button("Save profile", action: data.saveProfile)
                Toggle("Save completed answers on this Mac", isOn: Binding(get: { data.saveHistory }, set: data.setHistory))
                Text("History saving starts off. Enabling saves future completed answers; signout clears memory but keeps saved files. Turning it off removes saved answers. Clear history in the workspace removes saved and visible answers. Files are local plain text protected by Mac file permissions.")
                    .font(.caption).foregroundStyle(.secondary)
                if let message = data.message { Text(message).font(.caption).foregroundStyle(.orange) }
            }.padding(.top, 8)
        }
    }
    private func chooseFile(resume: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "txt")!, UTType(filenameExtension: "md")!]
        panel.message = "Select text to copy into this account's editor. Original files stay unchanged."
        if panel.runModal() == .OK, let url = panel.url { data.importText(url, intoResume: resume) }
    }
}
