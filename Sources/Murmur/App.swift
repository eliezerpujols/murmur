import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private enum Phase { case idle, recording, processing }

    private let overlay = OverlayController()
    private let transcriber = Transcriber()
    private let hotkeys = Hotkeys()
    private let history = HistoryStore()
    private let shortcuts = ShortcutSettings()
    private let prefs = Preferences()
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private lazy var settingsWindow = SettingsWindow { [unowned self] in
        SettingsForm(shortcuts: shortcuts, prefs: prefs, actions: settingsActions)
    }

    private var phase: Phase = .idle
    private var session = 0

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
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        // Test hooks: open a page from the command line (see README).
        DistributedNotificationCenter.default().addObserver(forName: .init("local.murmur.showHistory"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.openMenuForTesting() }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("local.murmur.showSettings"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.toggleSettingsForTesting() }
        }

        hotkeys.onTrigger = { [weak self] in self?.toggle() }
        overlay.onStop = { [weak self] in self?.stopRecording() }
        hotkeys.holdKey = shortcuts.holdKey
        if !hotkeys.start(combo: shortcuts.combo) { shortcuts.combo = nil }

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

    // MARK: - Shortcut: press once to start, again to stop

    private func toggle() {
        switch phase {
        case .idle: startRecording()
        case .recording: stopRecording()
        case .processing: break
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
        let engine = prefs.engine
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
        transcriber.cancel()
        phase = .idle
        overlay.hide()
    }

    // MARK: - Menu (rebuilt every time it opens)

    private func buildMenu() {
        menu.removeAllItems()

        let dictate = item(phase == .recording ? "Stop Dictation" : "Start Dictation",
                           icon: phase == .recording ? "stop" : "mic",
                           action: #selector(dictateFromMenu))
        dictate.isEnabled = phase != .processing
        menu.addItem(dictate)
        menu.addItem(.separator())

        let recent = Array(history.entries.prefix(5))
        if recent.isEmpty {
            let empty = NSMenuItem(title: "No Dictations Yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for entry in recent { addEntry(entry, to: menu) }
        }

        let historyItem = item("History", icon: "history", action: nil)
        historyItem.submenu = historyMenu()
        menu.addItem(historyItem)
        menu.addItem(.separator())

        menu.addItem(item("About Murmur", icon: "about", action: #selector(showAbout)))
        menu.addItem(item("Settings…", icon: "settings", action: #selector(openSettings)))
        menu.addItem(.separator())
        menu.addItem(item("Quit Murmur", icon: "quit", action: #selector(quit)))
    }

    private func historyMenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        let calendar = Calendar.current
        let days = Dictionary(grouping: history.entries) { calendar.startOfDay(for: $0.date) }
        for day in days.keys.sorted(by: >) {
            sub.addItem(NSMenuItem.sectionHeader(title: dayTitle(day)))
            for entry in days[day]! { addEntry(entry, to: sub) }
        }
        if history.entries.isEmpty {
            let empty = NSMenuItem(title: "No Dictations Yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            sub.addItem(empty)
        }
        sub.addItem(.separator())
        let clear = item("Clear History…", action: #selector(clearHistory))
        clear.isEnabled = !history.entries.isEmpty
        sub.addItem(clear)
        return sub
    }

    /// One dictation: click copies it; holding ⌥ turns it into Delete.
    private func addEntry(_ entry: HistoryEntry, to menu: NSMenu) {
        let title = preview(entry.text)
        let copy = item(title, icon: "entry", action: #selector(copyEntry(_:)))
        copy.subtitle = entry.date.formatted(date: .omitted, time: .shortened)
        copy.representedObject = entry.id
        copy.toolTip = entry.text
        menu.addItem(copy)

        // Hidden until ⌥ is held, but the menu is still sized to fit it: keep it no wider than the row it replaces.
        let delete = item("Delete", icon: "delete", action: #selector(deleteEntry(_:)))
        delete.subtitle = title
        delete.representedObject = entry.id
        delete.keyEquivalentModifierMask = .option
        delete.isAlternate = true
        menu.addItem(delete)
    }

    private func item(_ title: String, icon: String? = nil, action: Selector?, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if let icon { item.image = Self.menuIcon(icon) }
        return item
    }

    /// A Hugeicons stroke-rounded icon (Resources/MenuIcons), tinted like a system symbol.
    private static var icons: [String: NSImage] = [:]
    private static func menuIcon(_ name: String) -> NSImage? {
        if let cached = icons[name] { return cached }
        guard let url = Bundle.main.url(forResource: name, withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = true
        icons[name] = image
        return image
    }

    private func preview(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard flat.count > 32 else { return flat }
        var cut = flat.prefix(32)
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > 16 {
            cut = cut[..<space]   // end on a whole word
        }
        return cut.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "…"
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    @objc private func dictateFromMenu() {
        // Let the menu close and focus return to the previous app first, so the text lands there.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.toggle() }
    }

    @objc private func copyEntry(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let entry = history.entries.first(where: { $0.id == id }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
        overlay.flash(.copied)
    }

    @objc private func deleteEntry(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let entry = history.entries.first(where: { $0.id == id }) else { return }
        history.delete(entry)
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "Delete all history?"
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { history.clear() }
    }

    @objc private func showAbout() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func openSettings() { settingsWindow.show() }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: - Test hooks (local.murmur.showHistory / local.murmur.showSettings)

    private func openMenuForTesting() {
        // Opening a menu blocks in its tracking loop; close it again after a few seconds.
        let timer = Timer(timeInterval: 4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.menu.cancelTracking() }
        }
        RunLoop.main.add(timer, forMode: .common)
        statusItem.button?.performClick(nil)
    }

    private func toggleSettingsForTesting() {
        if settingsWindow.isVisible { settingsWindow.close() } else { settingsWindow.show() }
    }

    // MARK: - Settings actions

    private var settingsActions: SettingsActions {
        SettingsActions(
            setHoldKey: { [weak self] key in
                guard let self, key != .none || shortcuts.combo != nil else { return }
                shortcuts.holdKey = key
                hotkeys.holdKey = key
            },
            setCombo: { [weak self] combo in
                guard let self, hotkeys.register(combo) else { return false }
                shortcuts.combo = combo
                return true
            },
            clearCombo: { [weak self] in
                guard let self, shortcuts.holdKey != .none else { return }
                hotkeys.register(nil)
                shortcuts.combo = nil
            },
            recordingChanged: { [weak self] listening in
                guard let self else { return }
                if listening {
                    cancel()
                    hotkeys.paused = true
                    hotkeys.register(nil)   // so the current combination can be pressed and recorded
                } else {
                    hotkeys.register(shortcuts.combo)
                    hotkeys.paused = false
                }
            },
            clearHistory: { [weak self] in self?.history.clear() },
            openAccessibility: {
                AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
        )
    }
}

extension AppDelegate: NSMenuDelegate {
    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            if menu === self.menu { buildMenu() }
        }
    }
}
