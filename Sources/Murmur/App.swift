import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private enum Phase { case idle, recording, processing }

    private let overlay = OverlayController()
    private let transcriber = Transcriber()
    private let hotkeys = Hotkeys()
    private let history = HistoryStore()
    private let shortcuts = ShortcutSettings()
    private let recorder = ShortcutRecorder()
    private var statusItem: NSStatusItem!
    private var settingsMenu = NSMenu()
    private lazy var historyPanel = HistoryPanel(store: history, shortcuts: shortcuts) { [weak self] in
        self?.showSettingsFromPanel()
    }

    private var phase: Phase = .idle
    private var session = 0
    private var pressedAt = Date()
    private var pressStartedRecording = false
    private var stopOnRelease = false

    /// Holding the key longer than this is push-to-talk; a shorter tap toggles.
    private let holdThreshold: TimeInterval = 0.35

    private var engine: CleanupEngine {
        get { CleanupEngine(rawValue: UserDefaults.standard.string(forKey: "cleanup") ?? "") ?? .claude }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "cleanup"); rebuildMenu() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Two copies would both hear the shortcut and paste twice.
        let me = ProcessInfo.processInfo.processIdentifier
        if NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .contains(where: { $0.processIdentifier != me }) {
            NSApp.terminate(nil)
            return
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Murmur")
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        rebuildMenu()
        DistributedNotificationCenter.default().addObserver(forName: .init("local.murmur.showHistory"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.toggleHistory() }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("local.murmur.changeShortcut"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recordCombo() }
        }

        hotkeys.onPress = { [weak self] in self?.keyDown() }
        hotkeys.onRelease = { [weak self] in self?.keyUp() }
        hotkeys.onChord = { [weak self] in self?.chord() }
        hotkeys.onEscape = { [weak self] in self?.cancel() }
        hotkeys.holdKey = shortcuts.holdKey
        if !hotkeys.start(combo: shortcuts.combo) { shortcuts.combo = nil; rebuildMenu() }

        recorder.onOpen = { [weak self] in
            self?.cancel()
            self?.hotkeys.paused = true
            self?.hotkeys.register(nil)   // so the current combo can be pressed and recorded
        }
        recorder.onClose = { [weak self] in
            guard let self else { return }
            hotkeys.register(shortcuts.combo)
            hotkeys.paused = false
        }
        recorder.onRecord = { [weak self] combo in
            guard let self, hotkeys.register(combo) else { return false }
            shortcuts.combo = combo
            rebuildMenu()
            return true
        }

        let overlay = self.overlay
        transcriber.onLevel = { level in
            DispatchQueue.main.async { MainActor.assumeIsolated { overlay.push(level: level) } }
        }

        if !AXIsProcessTrusted() {
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        Task {
            _ = await Transcriber.ensureMicAccess()
            do { try await transcriber.prepare() } catch {
                overlay.flash(.message(error.localizedDescription), for: 3)
            }
        }
    }

    // MARK: - Key handling (hold = push-to-talk, tap = toggle)

    private func keyDown() {
        pressedAt = Date()
        switch phase {
        case .idle:
            pressStartedRecording = true
            stopOnRelease = false
            startRecording()
        case .recording:
            pressStartedRecording = false
            stopOnRelease = true
        case .processing:
            break
        }
    }

    private func keyUp() {
        if stopOnRelease {
            stopOnRelease = false
            stopRecording()
        } else if pressStartedRecording {
            pressStartedRecording = false
            if Date().timeIntervalSince(pressedAt) >= holdThreshold { stopRecording() }
        }
    }

    private func chord() {
        // Right Option was used as a modifier (e.g. ⌥E), not for dictation.
        if pressStartedRecording, phase == .recording {
            pressStartedRecording = false
            cancel()
        }
    }

    // MARK: - Recording

    private func startRecording() {
        session += 1
        let current = session
        phase = .recording
        overlay.show(.listening)
        let task = transcriber.start()
        Task {
            do { try await task.value } catch {
                guard current == session else { return }
                transcriber.cancel()
                phase = .idle
                overlay.flash(.message(error.localizedDescription), for: 2.5)
            }
        }
    }

    private func stopRecording() {
        guard phase == .recording else { return }
        let current = session
        phase = .processing
        overlay.set(.processing)
        let engine = self.engine
        Task {
            let raw = await transcriber.stop()
            guard current == session else { return }
            guard !raw.isEmpty else {
                phase = .idle
                overlay.hide()
                return
            }
            let text = await Cleanup.run(raw, engine: engine)
            guard current == session else { return }
            history.add(text)
            phase = .idle
            switch Inserter.deliver(text) {
            case .pasted: overlay.hide()
            case .copied: overlay.flash(.copied)
            }
        }
    }

    private func cancel() {
        guard phase != .idle else { return }
        session += 1
        pressStartedRecording = false
        stopOnRelease = false
        transcriber.cancel()
        phase = .idle
        overlay.hide()
    }

    // MARK: - Menu

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.addItem(disabled: shortcutSummary)
        menu.addItem(disabled: "Hold to talk, tap to toggle · Esc cancels")
        menu.addItem(.separator())

        let shortcutItem = NSMenuItem(title: "Shortcut", action: nil, keyEquivalent: "")
        shortcutItem.submenu = shortcutMenu()
        menu.addItem(shortcutItem)
        menu.addItem(.separator())

        menu.addItem(disabled: "Clean up transcript with")
        for option in CleanupEngine.allCases {
            let item = NSMenuItem(title: option.title, action: #selector(pickEngine(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = option == engine ? .on : .off
            item.indentationLevel = 1
            if option != .off, Cleanup.find(option.rawValue) == nil {
                item.isEnabled = false
                item.title += " (not installed)"
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())

        if !AXIsProcessTrusted() {
            let ax = NSMenuItem(title: "Grant Accessibility Access…", action: #selector(openAccessibility),
                                keyEquivalent: "")
            ax.target = self
            menu.addItem(ax)
        }

        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Murmur", action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))
        menu.delegate = self
        settingsMenu = menu
    }

    // MARK: - Status item

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showSettingsMenu()
        } else {
            toggleHistory()
        }
    }

    private func toggleHistory() {
        guard let button = statusItem.button else { return }
        if historyPanel.isVisible {
            historyPanel.hide()
        } else {
            history.prune()
            historyPanel.show(below: button)
        }
    }

    private func showSettingsMenu() {
        historyPanel.hide()
        statusItem.menu = settingsMenu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func showSettingsFromPanel() {
        DispatchQueue.main.async { self.showSettingsMenu() }
    }

    private var shortcutSummary: String {
        let parts = [shortcuts.holdKey == .none ? nil : shortcuts.holdKey.short.capitalizedFirst,
                     shortcuts.combo?.display].compactMap { $0 }
        return parts.isEmpty ? "No shortcut set" : "Shortcut: " + parts.joined(separator: " or ")
    }

    private func shortcutMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(disabled: "Hold-to-talk key")
        for key in HoldKey.allCases {
            let item = NSMenuItem(title: key.title, action: #selector(pickHoldKey(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key.rawValue
            item.state = key == shortcuts.holdKey ? .on : .off
            item.indentationLevel = 1
            // Keep at least one way to start dictation.
            if key == .none && shortcuts.combo == nil { item.isEnabled = false }
            menu.addItem(item)
        }
        if shortcuts.holdKey == .fn {
            menu.addItem(disabled: "Set “Press 🌐 key to” to “Do Nothing” in Keyboard settings")
        }
        menu.addItem(.separator())

        menu.addItem(disabled: "Key combination: " + (shortcuts.combo?.display ?? "Off"))
        let change = NSMenuItem(title: "Change…", action: #selector(recordCombo), keyEquivalent: "")
        change.target = self
        change.indentationLevel = 1
        menu.addItem(change)
        if shortcuts.combo != nil {
            let off = NSMenuItem(title: "Turn Off", action: #selector(turnOffCombo), keyEquivalent: "")
            off.target = self
            off.indentationLevel = 1
            if shortcuts.holdKey == .none { off.isEnabled = false }
            menu.addItem(off)
        }
        return menu
    }

    @objc private func pickHoldKey(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let key = HoldKey(rawValue: raw) else { return }
        shortcuts.holdKey = key
        hotkeys.holdKey = key
        rebuildMenu()
    }

    @objc private func recordCombo() {
        historyPanel.hide()
        recorder.show(current: shortcuts.combo)
    }

    @objc private func turnOffCombo() {
        hotkeys.register(nil)
        shortcuts.combo = nil
        rebuildMenu()
    }

    @objc private func pickEngine(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let value = CleanupEngine(rawValue: raw) { engine = value }
    }

    @objc private func openAccessibility() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        if service.status == .enabled { try? service.unregister() } else { try? service.register() }
        rebuildMenu()
    }
}

extension AppDelegate: NSMenuDelegate {
    nonisolated func menuWillOpen(_ menu: NSMenu) {
        MainActor.assumeIsolated { rebuildMenuIfNeeded(menu) }
    }

    private func rebuildMenuIfNeeded(_ menu: NSMenu) {
        // Refresh permission/login state without replacing the menu that is opening.
        let needsAX = !AXIsProcessTrusted()
        let hasAXItem = menu.items.contains { $0.action == #selector(openAccessibility) }
        if needsAX != hasAXItem { DispatchQueue.main.async { self.rebuildMenu() } }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

private extension NSMenu {
    func addItem(disabled title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        addItem(item)
    }
}
