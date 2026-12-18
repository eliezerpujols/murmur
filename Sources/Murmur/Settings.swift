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

/// What the settings page asks the app to do.
struct SettingsActions {
    var setHoldKey: (HoldKey) -> Void
    /// Returns false if the combination couldn't be registered.
    var setCombo: (KeyCombo) -> Bool
    var clearCombo: () -> Void
    /// The combination recorder started or stopped listening.
    var recordingChanged: (Bool) -> Void
    var clearHistory: () -> Void
    var openAccessibility: () -> Void
    var quit: () -> Void
}

struct SettingsView: View {
    @ObservedObject var shortcuts: ShortcutSettings
    @ObservedObject var prefs: Preferences
    let actions: SettingsActions
    var onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text("Settings").font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            .padding(12)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    CardSection("Shortcut") {
                        SettingsRow("Key") {
                            Picker("", selection: Binding(get: { shortcuts.holdKey }, set: actions.setHoldKey)) {
                                ForEach(HoldKey.allCases, id: \.self) { key in
                                    Text(key.title).tag(key)
                                        .disabled(key == .none && shortcuts.combo == nil)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                        }
                        Divider().padding(.leading, 12)
                        SettingsRow("Combination") {
                            ComboRecorder(combo: shortcuts.combo,
                                          canClear: shortcuts.holdKey != .none,
                                          onRecord: actions.setCombo,
                                          onClear: actions.clearCombo,
                                          onRecordingChanged: actions.recordingChanged)
                        }
                    }

                    CardSection("Clean up") {
                        FillSegments(selection: $prefs.engine,
                                     options: [(.off, "Off"), (.claude, "Claude"), (.codex, "Codex")])
                            .padding(10)
                    }

                    CardSection("General") {
                        SettingsRow("Open at login") {
                            Toggle("", isOn: Binding(get: { prefs.openAtLogin }, set: prefs.setOpenAtLogin))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .labelsHidden()
                        }
                        if !prefs.accessibilityGranted {
                            Divider().padding(.leading, 12)
                            SettingsRow("Accessibility") {
                                Button("Grant", action: actions.openAccessibility).controlSize(.small)
                            }
                        }
                        Divider().padding(.leading, 12)
                        ClearHistoryRow(onClear: actions.clearHistory)
                    }

                    Button(action: actions.quit) {
                        Text("Quit Murmur")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
        }
    }
}

// MARK: - Building blocks shared with the history page

struct CardSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06)))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

/// A segmented control that fills its row, with the selection sliding between options.
private struct FillSegments<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                let selected = value == selection
                Button {
                    withAnimation(.snappy(duration: 0.2)) { selection = value }
                } label: {
                    Text(title)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
    }
}

private struct SettingsRow<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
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
            Button(action: { recording ? stop() : start() }) {
                Text(label)
                    .font(.system(size: 12, weight: recording ? .regular : .medium))
                    .foregroundStyle(rejected ? Color.red : (recording ? Color.secondary : Color.primary))
                    .padding(.horizontal, 10)
                    .frame(minWidth: 96, minHeight: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(recording ? Color.accentColor : .clear, lineWidth: 1.5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if combo != nil && canClear && !recording {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Remove")
            }
        }
        .onDisappear(perform: stop)
    }

    private var label: String {
        if rejected { return "Not available" }
        if recording { return "Press keys…" }
        return combo?.display ?? "Record"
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

private struct ClearHistoryRow: View {
    let onClear: () -> Void
    @State private var confirming = false

    var body: some View {
        HStack {
            if confirming {
                Text("Delete all history?").font(.system(size: 13))
                Spacer()
                Button("Cancel") { confirming = false }.controlSize(.small)
                Button("Delete") { onClear(); confirming = false }
                    .controlSize(.small)
                    .tint(.red)
                    .buttonStyle(.borderedProminent)
            } else {
                Button { confirming = true } label: {
                    Text("Clear History…")
                        .font(.system(size: 13))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
    }
}
