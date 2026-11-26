import AppKit
import Security
import SwiftUI

enum PersonalKeyMode {
    static let enabled = CommandLine.arguments.contains("--personal-keys") || Bundle.main.object(forInfoDictionaryKey: "AssistantPersonalKeys") as? Bool == true
    static func keychainService(personal: Bool) -> String {
        personal ? "local.assistant.accountpreview.personal-keys" : "local.assistant.Assistant"
    }
    static func storageFolder(personal: Bool) -> String {
        personal ? "Assistant Account Preview Personal" : "Assistant"
    }
    static func isStartCommand(_ url: URL) -> Bool {
        url.scheme == "assistant-personal" && url.host == "start" && url.path.isEmpty &&
        url.query == nil && url.fragment == nil && url.user == nil && url.password == nil && url.port == nil
    }
}

@MainActor
final class PersonalWorkspaceLauncher: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var message: String?
    func open(startLive: Bool = false) {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Assistant Personal.app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.arguments = ["--personal-keys"]
        // Never copy keys or provider-endpoint overrides through the environment.
        configuration.environment = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("ASSISTANT_") && !["ANTHROPIC_API_KEY", "ASSEMBLYAI_API_KEY", "DEEPGRAM_API_KEY"].contains($0.key)
        }
        let completion: @Sendable (NSRunningApplication?, Error?) -> Void = { [weak self] app, error in
            Task { @MainActor in
                self?.isRunning = app != nil && error == nil
                self?.message = error == nil ? nil : "Could not open the personal-key workspace. Reopen Assistant and try again."
            }
        }
        if startLive {
            // Target our signed bundled helper explicitly, rather than any scheme handler.
            NSWorkspace.shared.open([URL(string: "assistant-personal://start")!], withApplicationAt: helper,
                                    configuration: configuration, completionHandler: completion)
        } else {
            NSWorkspace.shared.openApplication(at: helper, configuration: configuration, completionHandler: completion)
        }
    }
}

struct PersonalWorkspaceEntry: View {
    @StateObject private var launcher = PersonalWorkspaceLauncher()
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Use your own Claude API key").font(.headline)
            Text("Use your Anthropic API balance directly, without Assistant minutes. Keys are saved on this Mac in Keychain. Live transcription also requires an AssemblyAI or Deepgram key.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Start live call assistant") { launcher.open(startLive: true) }
                .buttonStyle(.borderedProminent).tint(.teal)
            Text("Starts microphone and meeting-audio capture with your saved keys. Your API providers charge for usage; macOS may ask for permissions.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Open personal-key workspace / settings") { launcher.open() }
            if let message = launcher.message { Text(message).foregroundStyle(.orange) }
        }
        .padding(14).background(.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct PersonalAPIKeyFields: View {
    @State private var anthropic = ""
    @State private var assembly = ""
    @State private var deepgram = ""
    @State private var message: String?
    @State private var saved: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Personal API keys").font(.headline)
            Text("Claude requests use your Anthropic API balance. Saving a key makes no API call. Ask or Start initiates usage billed by your provider; Assistant minutes are not used. A Claude subscription is separate.")
                .font(.caption).foregroundStyle(.secondary)
            keyRow("Claude / Anthropic", account: "anthropic", value: $anthropic)
            keyRow("AssemblyAI (live transcription)", account: "assemblyai", value: $assembly)
            keyRow("Deepgram (optional alternative)", account: "deepgram", value: $deepgram)
            Text("Enter a key to add or replace it. Remove deletes the saved key for this personal workspace.")
                .font(.caption).foregroundStyle(.secondary)
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .onAppear { saved = Set(["anthropic", "assemblyai", "deepgram"].filter { Keychain.contains($0) }) }
    }
    private func keyRow(_ title: String, account: String, value: Binding<String>) -> some View {
        HStack {
            SecureField(title, text: value)
            if saved.contains(account) { Image(systemName: "checkmark.shield.fill").help("Saved in Keychain on this Mac") }
            Button("Save") {
                let key = value.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty, key.count <= 8192, !key.contains(where: { $0.isWhitespace }) else {
                    message = "Enter a valid key without spaces."; return
                }
                do { try Keychain.saveChecked(key, for: account); value.wrappedValue = ""; saved.insert(account); message = "\(title) key saved securely. No API call was made." }
                catch { message = "Keychain could not save the key. Unlock Keychain and retry." }
            }.disabled(value.wrappedValue.isEmpty)
            Button("Remove") {
                do { try Keychain.saveChecked("", for: account); value.wrappedValue = ""; saved.remove(account); message = "\(title) key removed." }
                catch { message = "Keychain could not remove the key. Unlock Keychain and retry." }
            }
        }
    }
}
