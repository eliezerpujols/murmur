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
    private lazy var panel = HistoryPanel(store: history, shortcuts: shortcuts, prefs: prefs,
                                          actions: settingsActions)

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
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        // Test hooks: open a page from the command line (see README).
        DistributedNotificationCenter.default().addObserver(forName: .init("local.murmur.showHistory"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPanel(.history) }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("local.murmur.showSettings"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPanel(.settings) }
        }

        hotkeys.onTrigger = { [weak self] in self?.toggle() }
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

    // MARK: - Status item

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let wantsSettings = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        showPanel(wantsSettings ? .settings : .history)
    }

    /// Opens the panel on a page, or closes it if that page is already showing.
    private func showPanel(_ page: PanelModel.Page) {
        guard let button = statusItem.button else { return }
        if panel.isVisible && panel.page == page {
            panel.hide()
        } else {
            history.prune()
            panel.show(below: button, page: page)
        }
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
            },
            quit: { NSApp.terminate(nil) }
        )
    }
}
