import AppKit
import Carbon.HIToolbox
import SwiftUI

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

enum WindowCapturePolicy {
    static var sharingType: NSWindow.SharingType {
        UserDefaults.standard.bool(forKey: Settings.visibleInShare) ? .readOnly : .none
    }

    @MainActor static func apply() {
        for window in NSApp.windows { window.sharingType = sharingType }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = SessionController()
    let demo: Bool
    private var panel: OverlayPanel!
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem!
    private var hotkeys: HotkeyCenter?
    private var enterMonitor: Any?
    private var captureObserver: NSObjectProtocol?
    private var captureMenuItem: NSMenuItem?

    init(demo: Bool) {
        self.demo = demo
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        makeMainMenu()
        UserDefaults.standard.register(defaults: [Settings.backgroundOpacity: 1.0, Settings.textOpacity: 0.9])
        makePanel()
        makeStatusItem()
        enterMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, event.window === self.panel,
                      event.keyCode == 36 || event.keyCode == 76,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      !self.session.screenMonitor.question.isEmpty else { return false }
                if let editor = self.panel.firstResponder as? NSTextView, editor.isFieldEditor { return false }
                self.session.answerScreenQuestion()
                return true
            }
            return handled ? nil : event
        }
        captureObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyCapturePolicy() }
        }
        hotkeys = HotkeyCenter(actions: [
            (kVK_ANSI_S, { [weak self] in self?.session.toggle() }),
            (kVK_Return, { [weak self] in self?.session.answerNow() }),
            (kVK_ANSI_A, { [weak self] in self?.session.autoDetect.toggle() }),
            (kVK_ANSI_H, { [weak self] in self?.toggleOverlay() }),
            (kVK_ANSI_L, { [weak self] in self?.toggleClickThrough() }),
            (kVK_UpArrow, { [weak self] in self?.adjustOpacity(0.05) }),
            (kVK_DownArrow, { [weak self] in self?.adjustOpacity(-0.05) }),
            (kVK_LeftArrow, { [weak self] in self?.session.showPrevious() }),
            (kVK_RightArrow, { [weak self] in self?.session.showNext() }),
            (kVK_ANSI_J, { [weak self] in self?.session.scrollRequest = abs(self?.session.scrollRequest ?? 0) + 1 }),
            (kVK_ANSI_K, { [weak self] in self?.session.scrollRequest = -abs(self?.session.scrollRequest ?? 0) - 1 }),
            (kVK_ANSI_Q, { [weak self] in self?.quit() }),
        ])
        if demo { session.runDemo() }
        if PersonalKeyMode.enabled { showSettings() }
        if let path = ProcessInfo.processInfo.environment["ASSISTANT_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.writeSnapshot(to: path) }
        }
    }

    /// Debug aid: renders the overlay over a bright background to judge legibility, then quits.
    private func writeSnapshot(to path: String) {
        guard let view = panel.contentView else { return }
        let overlay = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: overlay)
        let composite = NSImage(size: view.bounds.size, flipped: false) { rect in
            NSGradient(starting: .white, ending: .systemTeal)?.draw(in: rect, angle: 90)
            overlay.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
        if let tiff = composite.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
        print("cards: \(session.cards.count), segments: \(session.segments.count)")
        NSApp.terminate(nil)
    }

    /// Clicking the Dock icon brings the overlay back and makes it clickable again.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard PersonalKeyMode.enabled, urls.count == 1, PersonalKeyMode.isStartCommand(urls[0]) else { return }
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
        guard !session.isRunning, !session.isStarting else { return }
        settingsWindow?.orderOut(nil)
        Task {
            await session.start()
            if !session.isRunning { showSettings() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
        return true
    }

    /// Covers every way of quitting, including the Dock menu, so the session summary still gets saved.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard (session.isRunning || session.isSummarizing), !demo else { return .terminateNow }
        session.stop()
        panel.orderOut(nil)
        waitForSummary(until: Date().addingTimeInterval(30))
        return .terminateLater
    }

    private func waitForSummary(until limit: Date) {
        guard session.isSummarizing, Date() < limit else {
            NSApp.reply(toApplicationShouldTerminate: true)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.waitForSummary(until: limit) }
    }

    private func makeMainMenu() {
        let appMenu = NSMenu()
        appMenu.addItem(item("Settings…", #selector(menuSettings)))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Assistant", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let appItem = NSMenuItem()
        appItem.submenu = appMenu

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        let editItem = NSMenuItem()
        editItem.submenu = editMenu

        let main = NSMenu()
        main.addItem(appItem)
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    private func makePanel() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: screen.maxX - 500, y: screen.maxY - 660, width: 480, height: 640)
        panel = OverlayPanel(contentRect: frame,
                             styleMask: [.borderless, .nonactivatingPanel, .resizable],
                             backing: .buffered, defer: false)
        panel.level = .floating
        // Best effort for capture paths that honor the legacy exclusion flag.
        // ScreenCaptureKit clients may still capture this window.
        panel.sharingType = WindowCapturePolicy.sharingType
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.setFrameAutosaveName("AssistantOverlay")
        let view = OverlayView(session: session, openSettings: { [weak self] in self?.showSettings() },
                               hide: { [weak self] in self?.toggleOverlay() },
                               toggleClickThrough: { [weak self] in self?.toggleClickThrough() },
                               quit: { [weak self] in self?.quit() })
        panel.contentView = NSHostingView(rootView: view)
        panel.orderFrontRegardless()
    }

    private func makeStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Assistant")
        let menu = NSMenu()
        let captureItem = item("Visible in screen shares", #selector(menuCaptureVisibility))
        captureMenuItem = captureItem
        captureItem.state = UserDefaults.standard.bool(forKey: Settings.visibleInShare) ? .on : .off
        menu.addItem(captureItem)
        menu.addItem(item("Start or Stop Session", #selector(menuToggle)))
        menu.addItem(item("Show or Hide Overlay", #selector(menuOverlay)))
        menu.addItem(item("Settings…", #selector(menuSettings)))
        menu.addItem(.separator())
        menu.addItem(item("Quit", #selector(menuQuit)))
        statusItem.menu = menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func menuToggle() { session.toggle() }
    @objc private func menuOverlay() { toggleOverlay() }
    @objc private func menuSettings() { showSettings() }
    @objc private func menuQuit() { quit() }
    @objc private func menuCaptureVisibility() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: Settings.visibleInShare), forKey: Settings.visibleInShare)
        applyCapturePolicy()
    }

    private func applyCapturePolicy() {
        WindowCapturePolicy.apply()
        captureMenuItem?.state = UserDefaults.standard.bool(forKey: Settings.visibleInShare) ? .on : .off
    }

    private func quit() { NSApp.terminate(nil) }

    private func toggleOverlay() {
        if panel.isVisible { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
    }

    private func toggleClickThrough() {
        panel.ignoresMouseEvents.toggle()
    }

    private func adjustOpacity(_ delta: Double) {
        let defaults = UserDefaults.standard
        let value = defaults.double(forKey: Settings.backgroundOpacity) + delta
        defaults.set(max(Settings.minimumBackgroundOpacity, min(1, value)), forKey: Settings.backgroundOpacity)
    }

    private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = PersonalKeyMode.enabled ? "Assistant — Personal API Keys & Settings" : "Assistant Settings"
            window.sharingType = WindowCapturePolicy.sharingType
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

/// Carbon hotkeys work from any app and don't need the Accessibility permission. All use ⌘⌥.
final class HotkeyCenter {
    private static var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef?] = []

    init(actions: [(Int, @MainActor () -> Void)]) {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            DispatchQueue.main.async { HotkeyCenter.handlers[id.id]?() }
            return noErr
        }, 1, &spec, nil, nil)

        for (index, entry) in actions.enumerated() {
            let id = UInt32(index + 1)
            let (keyCode, action) = entry
            Self.handlers[id] = { MainActor.assumeIsolated { action() } }
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(keyCode), UInt32(cmdKey | optionKey),
                                EventHotKeyID(signature: OSType(0x41535354), id: id),
                                GetApplicationEventTarget(), 0, &ref)
            refs.append(ref)
        }
    }
}
