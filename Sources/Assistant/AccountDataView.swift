import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PreviewAccountDataView: View {
    @ObservedObject var data: PreviewAccountDataModel
    var body: some View {
        DisclosureGroup("Resume, job & saved history") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Saved for this account on this Mac. Profile context is off at sign-in. Each editor stores up to 100 KB locally; sending context allows at most 2,000 UTF-16 units per field.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Resume").font(.headline)
                TextEditor(text: $data.resume).frame(height: 90).accessibilityLabel("Account resume")
                Button("Import resume text…") { chooseFile(resume: true) }
                Text("Job details").font(.headline)
                TextEditor(text: $data.job).frame(height: 70).accessibilityLabel("Account job details")
                Button("Import job text…") { chooseFile(resume: false) }
                Button("Save profile", action: data.saveProfile)
                Toggle("Include this profile in answer requests",isOn:$data.includeInAnswers)
                Text("When enabled, the current resume and job text accompany typed, automatic and screen answers. Managed mode sends them to the configured AI provider. Over-limit fields block the request; they are not silently truncated.").font(.caption).foregroundStyle(.secondary)
                Toggle("Save completed answers on this Mac", isOn: Binding(get: { data.saveHistory }, set: data.setHistory))
                Text("History saving starts off. Enabling saves future completed answers; signout clears memory but keeps saved files. Turning it off removes saved answers. Clear history in the workspace removes saved and visible answers. Files are local plain text protected by Mac file permissions.")
                    .font(.caption).foregroundStyle(.secondary)
                if let message = data.message { Text(message).font(.caption).foregroundStyle(.orange) }
            }.padding(.top, 8)
        }
    }
    private func chooseFile(resume: Bool) {
        let panel = NSOpenPanel()
        panel.sharingType = .none
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "txt")!, UTType(filenameExtension: "md")!]
        panel.message = "Select text to copy into this account's editor. Original files stay unchanged."
        if panel.runModal() == .OK, let url = panel.url { data.importText(url, intoResume: resume) }
    }
}
