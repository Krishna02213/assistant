import AppKit
import Foundation
import SwiftUI

/// Public connection settings only. Provider secrets and user tokens never belong here.
struct PreviewConnection: Codable {
    let projectURL: String
    let publishableKey: String
    let backendURL: String

    static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("local.assistant.accountpreview/connection.json")
    }

    func validated() throws -> Self {
        _ = try ManagedAuthConfiguration(project: projectURL, key: publishableKey)
        _ = try PreviewBackendClient.validate(backendURL)
        return self
    }

    static func load(environment: [String: String], file: URL = fileURL) throws -> Self? {
        // An explicit environment pair overrides disk; incomplete configuration fails closed.
        if environment["ASSISTANT_AUTH_PROJECT_URL"] != nil || environment["ASSISTANT_AUTH_PUBLISHABLE_KEY"] != nil {
            return try Self(projectURL: environment["ASSISTANT_AUTH_PROJECT_URL"] ?? "",
                            publishableKey: environment["ASSISTANT_AUTH_PUBLISHABLE_KEY"] ?? "",
                            backendURL: environment["ASSISTANT_PREVIEW_BACKEND_URL"] ?? "http://127.0.0.1:8788").validated()
        }
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count <= 8192,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["projectURL", "publishableKey", "backendURL"] else { throw ManagedAuthError.configuration }
        let saved = try JSONDecoder().decode(Self.self, from: data)
        return try Self(projectURL: saved.projectURL, publishableKey: saved.publishableKey,
                        backendURL: environment["ASSISTANT_PREVIEW_BACKEND_URL"] ?? saved.backendURL).validated()
    }

    func save(to file: URL = fileURL) throws {
        _ = try validated()
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

struct PreviewConnectionView: View {
    @State private var project = ""
    @State private var key = ""
    @State private var backend = "http://127.0.0.1:8788"
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Google & email sign-in setup").font(.title2.bold())
            Text("Use your Supabase project’s public URL and publishable key. Keep Google, SMTP and payment secrets in their provider dashboards or server configuration.")
            TextField("https://yourproject.supabase.co", text: $project).accessibilityLabel("Supabase project URL")
            TextField("sb_publishable_…", text: $key).accessibilityLabel("Supabase publishable key")
            TextField("Local backend URL", text: $backend).accessibilityLabel("Managed backend URL")
            Text("Start the managed backend on the matching port. Save, then quit and reopen Assistant to apply these settings. Saving does not send an email or sign you in.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Save sign-in settings") {
                do {
                    try PreviewConnection(projectURL: project.trimmingCharacters(in: .whitespacesAndNewlines),
                                          publishableKey: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                          backendURL: backend.trimmingCharacters(in: .whitespacesAndNewlines)).save()
                    message = "Saved. Quit and reopen Assistant to enable the configured sign-in screen."
                } catch { message = "Could not save. Use a standard HTTPS Supabase URL, an sb_publishable_ key and a 127.0.0.1 backend URL with port 1024–65535." }
            }
            if let message { Text(message).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(24).frame(width: 560)
        .onAppear {
            do {
                if let saved = try PreviewConnection.load(environment: [:]) {
                    project = saved.projectURL; key = saved.publishableKey; backend = saved.backendURL
                }
            } catch { message = "Saved settings are invalid. Replace them with your public project configuration." }
        }
    }
}

/// Configuration failures show a repair screen without creating a sample account.
@MainActor
final class PreviewConnectionRecoveryDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 608, height: 410),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Assistant — Repair Sign-in Setup"
        panel.sharingType = .none; panel.isReleasedWhenClosed = false; panel.delegate = self
        panel.contentView = NSHostingView(rootView: PreviewConnectionView())
        panel.center(); window = panel; panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
