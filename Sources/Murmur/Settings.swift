import AppKit
import ServiceManagement
import SwiftUI

/// Settings that aren't shortcuts.
@MainActor
final class Preferences: ObservableObject {
    @Published var engine: CleanupEngine {
        didSet { UserDefaults.standard.set(engine.rawValue, forKey: "cleanup") }
    }
    @Published private(set) var openAtLogin = false
    @Published private(set) var accessibilityGranted = false

    init() {
        engine = CleanupEngine(rawValue: UserDefaults.standard.string(forKey: "cleanup") ?? "") ?? .claude
        refresh()
    }

    func refresh() {
        openAtLogin = SMAppService.mainApp.status == .enabled
        accessibilityGranted = AXIsProcessTrusted()
    }

    func setOpenAtLogin(_ on: Bool) {
        let service = SMAppService.mainApp
        if on { try? service.register() } else { try? service.unregister() }
        refresh()
    }
}

/// What the settings window asks the app to do.
struct SettingsActions {
    var setHoldKey: (HoldKey) -> Void
    /// Returns false if the combination couldn't be registered.
    var setCombo: (KeyCombo) -> Bool
    var clearCombo: () -> Void
    /// The combination recorder started or stopped listening.
    var recordingChanged: (Bool) -> Void
    var clearHistory: () -> Void
    var openAccessibility: () -> Void
}

/// The standard macOS settings window.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let makeContent: () -> AnyView

    init<Content: View>(@ViewBuilder content: @escaping () -> Content) {
        makeContent = { AnyView(content()) }
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil {
            let controller = NSHostingController(rootView: makeContent())
            controller.sizingOptions = [.preferredContentSize]
            let w = NSWindow(contentViewController: controller)
            w.title = "Murmur Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            // Drop the content so a combination recorder that was listening stops.
            window?.contentViewController = nil
            window = nil
        }
    }
}

struct SettingsForm: View {
    @ObservedObject var shortcuts: ShortcutSettings
    @ObservedObject var prefs: Preferences
    let actions: SettingsActions
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section("Shortcut") {
                Picker("Key", selection: Binding(get: { shortcuts.holdKey }, set: actions.setHoldKey)) {
                    ForEach(HoldKey.allCases, id: \.self) { key in
                        Text(key.title).tag(key)
                            .disabled(key == .none && shortcuts.combo == nil)
                    }
                }
                LabeledContent("Combination") {
                    ComboRecorder(combo: shortcuts.combo,
                                  canClear: shortcuts.holdKey != .none,
                                  onRecord: actions.setCombo,
                                  onClear: actions.clearCombo,
                                  onRecordingChanged: actions.recordingChanged)
                }
            }

            Section("Transcript") {
                Picker("Clean up with", selection: $prefs.engine) {
                    Text("Off").tag(CleanupEngine.off)
                    Text("Claude Haiku").tag(CleanupEngine.claude)
                    Text("Codex").tag(CleanupEngine.codex)
                }
            }

            Section("General") {
                Toggle("Open at login", isOn: Binding(get: { prefs.openAtLogin }, set: prefs.setOpenAtLogin))
                if !prefs.accessibilityGranted {
                    LabeledContent("Accessibility") {
                        Button("Grant Access…", action: actions.openAccessibility)
                    }
                }
                LabeledContent("History") {
                    Button("Clear History…") { confirmClear = true }
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog("Delete all history?", isPresented: $confirmClear) {
            Button("Delete", role: .destructive, action: actions.clearHistory)
        }
        .onAppear { prefs.refresh() }
    }
}

/// Shows the key combination; click it, then press the new one. Esc stops listening.
private struct ComboRecorder: View {
    let combo: KeyCombo?
    let canClear: Bool
    let onRecord: (KeyCombo) -> Bool
    let onClear: () -> Void
    let onRecordingChanged: (Bool) -> Void

    @State private var recording = false
    @State private var rejected = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            if combo != nil && canClear && !recording {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.borderless)
                .help("Remove")
            }
            Button(action: { recording ? stop() : start() }) {
                Text(label)
                    .foregroundStyle(rejected ? Color.red : (recording ? Color.secondary : Color.primary))
                    .frame(minWidth: 90)
            }
        }
        .onDisappear(perform: stop)
    }

    private var label: String {
        if rejected { return "Not available" }
        if recording { return "Press keys…" }
        return combo?.display ?? "Record Shortcut"
    }

    private func start() {
        recording = true
        rejected = false
        onRecordingChanged(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            if event.keyCode == 53 && plain {   // Esc
                stop()
            } else if let combo = KeyCombo(event: event) {
                if onRecord(combo) { stop() } else { flashRejected() }
            } else {
                flashRejected()   // needs ⌘, ⌃ or ⌥ (or an F-key)
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording else { return }
        recording = false
        onRecordingChanged(false)
    }

    private func flashRejected() {
        rejected = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { rejected = false }
    }
}
