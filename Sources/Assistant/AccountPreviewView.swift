import AppKit
import Combine
import SwiftUI

struct AccountPreviewView: View {
    @ObservedObject var model: AccountPreviewModel
    @State private var persona: PreviewPersona = .alice
    var openWorkspace: () -> Void = {}
    var managedAuth: ManagedAuthController? = nil

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill").font(.system(size: 40)).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Assistant").font(.largeTitle.weight(.semibold))
                    Text("Account preview").foregroundStyle(.secondary)
                }
                Spacer()
                Text(managedAuth == nil ? "LOCAL ONLY" : "DEV BACKEND").font(.caption.weight(.semibold)).padding(8)
                    .background(.teal.opacity(0.12), in: Capsule())
            }
            Text(managedAuth == nil ? "Explore the account experience with sample data. No real sign-in, payment or AI calls happen here." : "Managed sign-in is configured. Account verification uses the local backend. Session, AI and test checkout access depend on backend configuration.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let snapshot = model.snapshot {
                VStack(alignment: .leading, spacing: 14) {
                    Label(managedAuth == nil ? "Signed in to a sample account" : "Signed in to your account", systemImage: "person.crop.circle.badge.checkmark")
                        .font(.headline)
                    Text(snapshot.account.email).textSelection(.enabled)
                    Divider()
                    PreviewAccountDataView(data: model.accountData)
                    if snapshot.subscriptionCheckout { PreviewSubscriptionPanel(model:model.subscription,refreshBalance:{ await model.refresh() }) }
                    if managedAuth == nil || snapshot.meteringAvailable { PreviewMeterPanel(meter: model.meter, account: snapshot) }
                    else {
                        Text("Available time: \(snapshot.wallet.formattedBalance)").font(.title2)
                        Text("Managed AI access is not configured yet.").font(.caption).foregroundStyle(.secondary)
                    }
                    if snapshot.meteringAvailable {
                        Button("Open assistant workspace", action: openWorkspace)
                            .buttonStyle(.borderedProminent).tint(.teal)
                        PreviewAnswerPanel(meter: model.meter, answers: model.answers, managed: snapshot.managedAI, managedActions: snapshot.managedActions)
                    }
                    HStack {
                        Button("Refresh balance") { Task { await model.refresh() } }.disabled(model.isBusy)
                        Spacer()
                        Button("Sign out", role: .destructive) { Task { if let managedAuth { await managedAuth.logout() } else { await model.logout() } } }
                    }
                }
                .padding(20).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
            } else if let managedAuth {
                ManagedAuthPanel(auth: managedAuth)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Sign in to Assistant").font(.title2.weight(.semibold))
                    Button {} label: { Text("Continue with Google").frame(maxWidth: .infinity) }
                        .disabled(true).help("Requires Google and authentication provider configuration")
                    Button {} label: { Text("Continue with email code").frame(maxWidth: .infinity) }
                        .disabled(true).help("Requires email OTP provider configuration")
                    Text("To enable Google and email sign-in, open Sign-in Setup… from the app menu.")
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
                Button("Cancel") { Task { await model.logout() } }
            }
            Divider()
            PersonalWorkspaceEntry()
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Divider()
            Label("Your interview overlay, saved keys and personal files are separate from this preview.", systemImage: "lock.shield")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(30)
        }.frame(width: 600, height: 780).buttonStyle(.bordered)
    }
}

@MainActor
final class AccountPreviewDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model: AccountPreviewModel
    private let managedAuth: ManagedAuthController?
    private var window: NSWindow?
    private var terminating = false
    private var overlay: MeteredOverlayController?
    private var accountObserver: AnyCancellable?
    private var setupWindow: NSWindow?

    init(model: AccountPreviewModel, managedAuth: ManagedAuthController? = nil) { self.model = model; self.managedAuth = managedAuth }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let setupItem = NSMenuItem(title: "Sign-in Setup…", action: #selector(showSignInSetup), keyEquivalent: ",")
        setupItem.target = self
        appMenu.addItem(setupItem)
        appMenu.addItem(NSMenuItem(title: "Quit Account Preview", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        let editItem = NSMenuItem()
        editItem.submenu = editMenu
        menu.addItem(editItem)
        NSApp.mainMenu = menu
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 780),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        // Match the older overlay’s best-effort capture exclusion before display.
        panel.sharingType = .none
        panel.title = "Assistant — Account Preview"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let workspace = MeteredOverlayController(model: model)
        overlay = workspace
        accountObserver = model.$snapshot.sink { [weak workspace] value in
            if value == nil { workspace?.dismissForAccountChange() }
        }
        panel.contentView = NSHostingView(rootView: AccountPreviewView(model: model,
            openWorkspace: { [weak workspace] in workspace?.show() }, managedAuth: managedAuth))
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        window = panel
        NSApp.activate(ignoringOtherApps: true)
        if managedAuth == nil, let raw = ProcessInfo.processInfo.environment["ASSISTANT_PREVIEW_AUTOSIGNIN"], let persona = PreviewPersona(rawValue: raw) {
            Task { await model.signIn(persona) }
        }
    }

    @objc private func showSignInSetup() {
        if setupWindow == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 608, height: 410),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
            panel.title = "Assistant — Sign-in Setup"
            panel.sharingType = .none
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: PreviewConnectionView())
            panel.center()
            setupWindow = panel
        }
        setupWindow?.sharingType = .none
        setupWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil) // Close every preview window and settle even if the overlay is visible.
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        overlay?.dismissForAccountChange()
        Task { if let managedAuth { await managedAuth.closeApp() } else { await model.logout() }; NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

}

private struct PreviewAnswerPanel: View {
    @ObservedObject var meter: PreviewMeterModel
    @ObservedObject var answers: PreviewAnswerModel
    var managed = false
    var managedActions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text(managed ? "Ask Assistant" : "Simulated answer").font(.headline)
            if !managed || managedActions { PreviewPurposePicker(answers: answers, managed: managed) }
            TextEditor(text: $answers.question).font(.system(size: 12))
                .frame(height: 58).overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.25)))
                .accessibilityLabel("Test question")
            HStack {
                Button(managed ? "Ask question" : (answers.purpose == .answer ? "Ask test question" : "Run test action")) {
                    answers.submit { meter.activeAnswerContext }
                }
                    .disabled(answers.isStreaming || meter.activeAnswerContext == nil || answers.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if answers.isStreaming {
                    ProgressView().controlSize(.small)
                    Button("Cancel response", action: answers.cancel)
                }
            }
            Text("Requires a running session. Cancelling a response does not pause the session timer.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let card = answers.displayedCard {
                ScrollView {
                    CardView(card: card, fontSize: 13)
                }.frame(minHeight: 70, maxHeight: 220)
            }
            if let message = answers.message {
                Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct PreviewMeterPanel: View {
    @ObservedObject var meter: PreviewMeterModel
    let account: PreviewAccountSnapshot

    private func time(_ seconds: Int) -> String { "\(max(0, seconds) / 60)m \(max(0, seconds) % 60)s" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(account.managedAI ? "Time remaining" : (account.meteringAvailable ? "Test time remaining" : "Sample time available"))
                .font(.callout).foregroundStyle(.secondary)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(time(meter.remainingSeconds() ?? (account.wallet.available_seconds + account.wallet.reserved_seconds)))
                    .font(.system(size: 36, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            if account.meteringAvailable {
                Text(account.managedAI ? "Active sessions use your included minutes. AI requests use the configured backend providers." : "Local sessions consume test minutes. Real AI and subscription payments are not connected.")
                    .font(.callout).foregroundStyle(.secondary)
                if let value = meter.snapshot {
                    HStack {
                        Label(meter.needsRecovery ? "Recovery needed" : value.session.state.title,
                              systemImage: value.session.state == .active && !meter.needsRecovery ? "timer" : "pause.circle")
                        Spacer()
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text("Elapsed \(time(meter.estimatedActiveMilliseconds() / 1000))").monospacedDigit()
                        }
                    }.font(.callout)
                    if !value.session.state.isOpen {
                        Text("Final charge: \(value.session.charged_seconds)s of active time.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    if meter.snapshot?.session.state.isOpen == true {
                        if meter.snapshot?.session.state == .paused {
                            Button("Resume") { Task { await meter.act(.resume) } }
                                .disabled(meter.isBusy || meter.needsRecovery)
                        } else if meter.snapshot?.session.state == .active {
                            Button("Pause") { Task { await meter.act(.pause) } }
                                .disabled(meter.isBusy || meter.needsRecovery)
                        }
                        Button("Stop session") { Task { await meter.act(.stop) } }
                    } else {
                        Button(account.managedAI ? "Start session" : "Start test session") { Task { await meter.start() } }
                            .buttonStyle(.borderedProminent).tint(.teal)
                            .disabled(meter.isBusy || meter.needsRecovery || !meter.isEnabled ||
                                      (meter.snapshot?.wallet.total ?? account.wallet.available_seconds) <= 0)
                    }
                    if meter.needsRecovery {
                        Button("Recover session") { Task { await meter.recover() } }.disabled(meter.isBusy)
                    }
                    if meter.isBusy { ProgressView().controlSize(.small) }
                }
                if let message = meter.message {
                    Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if meter.needsRecovery {
                    Text("Renewals stopped. An unconfirmed running lease can last up to 15 seconds. Recover before resuming.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("These are static sample minutes. Start the local-ledger backend to test session timing.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
