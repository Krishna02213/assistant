import AppKit
import SwiftUI

struct AccountPreviewView: View {
    @ObservedObject var model: AccountPreviewModel
    @State private var persona: PreviewPersona = .alice

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill").font(.system(size: 40)).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Assistant").font(.largeTitle.weight(.semibold))
                    Text("Account preview").foregroundStyle(.secondary)
                }
                Spacer()
                Text("LOCAL ONLY").font(.caption.weight(.semibold)).padding(8)
                    .background(.teal.opacity(0.12), in: Capsule())
            }
            Text("Explore the account experience with sample data. No real sign-in, payment or AI calls happen here.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let snapshot = model.snapshot {
                VStack(alignment: .leading, spacing: 14) {
                    Label("Signed in to a sample account", systemImage: "person.crop.circle.badge.checkmark")
                        .font(.headline)
                    Text(snapshot.account.email).textSelection(.enabled)
                    Divider()
                    Text("Sample time available").font(.callout).foregroundStyle(.secondary)
                    Text(snapshot.wallet.formattedBalance).font(.system(size: 36, weight: .semibold, design: .rounded))
                    Text(snapshot.wallet.available_seconds == 0 ? "This sample wallet is empty. Real top-ups are coming later." :
                            "These are simulated minutes. This preview does not consume them.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("Refresh balance") { Task { await model.refresh() } }
                        Spacer()
                        Button("Sign out", role: .destructive, action: model.logout)
                    }
                }
                .padding(20).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Sign in to Assistant").font(.title2.weight(.semibold))
                    Button {} label: { Text("Continue with Google").frame(maxWidth: .infinity) }
                        .disabled(true).help("Requires Google and authentication provider configuration")
                    Button {} label: { Text("Continue with email code").frame(maxWidth: .infinity) }
                        .disabled(true).help("Requires email OTP provider configuration")
                    Text("Google and email sign-in will be enabled after provider setup.")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider().padding(.vertical, 4)
                    Text("Try a local sample account").font(.headline)
                    Picker("Sample", selection: $persona) {
                        ForEach(PreviewPersona.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden()
                    Button("Open sample account") { Task { await model.signIn(persona) } }
                        .buttonStyle(.borderedProminent).tint(.teal).disabled(model.isBusy)
                }
            }
            if model.isBusy {
                HStack { ProgressView().controlSize(.small); Text("Connecting to local backend…").font(.callout) }
                Button("Cancel", action: model.logout)
            }
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Divider()
            Label("Your interview overlay, saved keys and personal files are separate from this preview.", systemImage: "lock.shield")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(30).frame(width: 520, height: 650).buttonStyle(.bordered)
    }
}

@MainActor
final class AccountPreviewDelegate: NSObject, NSApplicationDelegate {
    private let model: AccountPreviewModel
    private var window: NSWindow?

    init(model: AccountPreviewModel) { self.model = model }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Quit Account Preview", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApp.mainMenu = menu
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 650),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        panel.title = "Assistant — Account Preview"
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: AccountPreviewView(model: model))
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        window = panel
        NSApp.activate(ignoringOtherApps: true)
        if let raw = ProcessInfo.processInfo.environment["ASSISTANT_PREVIEW_AUTOSIGNIN"], let persona = PreviewPersona(rawValue: raw) {
            Task { await model.signIn(persona) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

}
