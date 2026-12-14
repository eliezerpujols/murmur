import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A modifier key that starts dictation when pressed on its own.
enum HoldKey: String, CaseIterable {
    case rightOption, rightCommand, rightControl, rightShift, fn, none

    var title: String {
        switch self {
        case .rightOption: "Right ⌥ Option"
        case .rightCommand: "Right ⌘ Command"
        case .rightControl: "Right ⌃ Control"
        case .rightShift: "Right ⇧ Shift"
        case .fn: "fn / 🌐 Globe"
        case .none: "None"
        }
    }

    var short: String {
        switch self {
        case .rightOption: "right ⌥"
        case .rightCommand: "right ⌘"
        case .rightControl: "right ⌃"
        case .rightShift: "right ⇧"
        case .fn: "fn"
        case .none: ""
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption: UInt16(kVK_RightOption)
        case .rightCommand: UInt16(kVK_RightCommand)
        case .rightControl: UInt16(kVK_RightControl)
        case .rightShift: UInt16(kVK_RightShift)
        case .fn: UInt16(kVK_Function)
        case .none: 0xFFFF
        }
    }

    /// The generic modifier flag this key sets.
    var flag: NSEvent.ModifierFlags {
        switch self {
        case .rightOption: .option
        case .rightCommand: .command
        case .rightControl: .control
        case .rightShift: .shift
        case .fn: .function
        case .none: []
        }
    }

    /// Device-dependent bit telling the right-hand key apart from the left one (IOKit NX_DEVICER*KEYMASK).
    var deviceMask: UInt? {
        switch self {
        case .rightOption: 0x40
        case .rightCommand: 0x10
        case .rightControl: 0x2000
        case .rightShift: 0x04
        case .fn, .none: nil
        }
    }

    func isDown(_ flags: NSEvent.ModifierFlags) -> Bool {
        if let mask = deviceMask { return flags.rawValue & mask != 0 }
        return flags.contains(flag)
    }
}

/// A regular key combination, registered as a Carbon hot key.
struct KeyCombo: Codable, Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
    var display: String

    static let standard = KeyCombo(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(controlKey | optionKey),
                                   display: "⌃⌥Space")

    /// Builds a combo from a key press, or nil if it needs a modifier.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(event.keyCode)
        let isFunctionKey = Self.functionKeys[code] != nil
        guard isFunctionKey || !flags.intersection([.command, .control, .option]).isEmpty else { return nil }

        var mods = 0
        var symbols = ""
        if flags.contains(.control) { mods |= controlKey; symbols += "⌃" }
        if flags.contains(.option) { mods |= optionKey; symbols += "⌥" }
        if flags.contains(.shift) { mods |= shiftKey; symbols += "⇧" }
        if flags.contains(.command) { mods |= cmdKey; symbols += "⌘" }

        let name = Self.specialKeys[code] ?? Self.functionKeys[code]
            ?? (event.charactersIgnoringModifiers ?? "?").uppercased()
        self.init(keyCode: UInt32(code), carbonModifiers: UInt32(mods), display: symbols + name)
    }

    init(keyCode: UInt32, carbonModifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.display = display
    }

    private static let specialKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_DownArrow: "↓", kVK_UpArrow: "↑",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]
    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
        kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
        kVK_F20: "F20",
    ]
}

/// The user's chosen shortcuts, persisted in UserDefaults.
@MainActor
final class ShortcutSettings: ObservableObject {
    @Published var holdKey: HoldKey {
        didSet { UserDefaults.standard.set(holdKey.rawValue, forKey: "holdKey") }
    }
    @Published var combo: KeyCombo? {
        didSet {
            if let combo, let data = try? JSONEncoder().encode(combo) {
                UserDefaults.standard.set(data, forKey: "combo")
                UserDefaults.standard.set(false, forKey: "comboOff")
            } else {
                UserDefaults.standard.set(true, forKey: "comboOff")
            }
        }
    }

    init() {
        let defaults = UserDefaults.standard
        holdKey = HoldKey(rawValue: defaults.string(forKey: "holdKey") ?? "") ?? .rightOption
        if defaults.bool(forKey: "comboOff") {
            combo = nil
        } else if let data = defaults.data(forKey: "combo"), let saved = try? JSONDecoder().decode(KeyCombo.self, from: data) {
            combo = saved
        } else {
            combo = .standard
        }
    }

    /// e.g. "Hold right ⌥ to talk" or "Hold ⌃⌥Space to talk".
    var hint: String {
        if holdKey != .none { return "Hold \(holdKey.short) and talk." }
        if let combo { return "Hold \(combo.display) and talk." }
        return "Set a shortcut in Settings."
    }
}

// MARK: - Recorder window

/// A small window that captures the next key combination the user presses.
@MainActor
final class ShortcutRecorder: NSObject, NSWindowDelegate {
    private var window: NSPanel?
    private var monitor: Any?
    private let model = RecorderModel()

    /// Called with the new combo; return false if it couldn't be registered.
    var onRecord: (KeyCombo) -> Bool = { _ in true }
    var onOpen: () -> Void = {}
    var onClose: () -> Void = {}

    func show(current: KeyCombo?) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        model.current = current?.display
        model.error = nil

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 170),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Murmur Shortcut"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: RecorderView(model: model,
            onReset: { [weak self] in self?.record(.standard) },
            onCancel: { [weak self] in self?.close() }))
        panel.center()
        window = panel

        onOpen()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return nil
        }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func handle(_ event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        if event.keyCode == UInt16(kVK_Escape) && plain { close(); return }
        guard let combo = KeyCombo(event: event) else {
            model.error = "Include ⌘, ⌃ or ⌥ (or use an F-key)."
            return
        }
        record(combo)
    }

    private func record(_ combo: KeyCombo) {
        if onRecord(combo) {
            close()
        } else {
            model.error = "\(combo.display) is taken by another app."
        }
    }

    private func close() {
        window?.close()
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            window = nil
            onClose()
        }
    }
}

@MainActor
private final class RecorderModel: ObservableObject {
    @Published var current: String?
    @Published var error: String?
}

private struct RecorderView: View {
    @ObservedObject var model: RecorderModel
    var onReset: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Press the new shortcut").font(.system(size: 13, weight: .semibold))
            HStack(spacing: 6) {
                Circle().fill(Color.red).frame(width: 7, height: 7)
                Text("Listening…").foregroundStyle(.secondary)
                if let current = model.current {
                    Text("Current: \(current)").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))

            Text(model.error ?? "Esc cancels.")
                .font(.system(size: 11))
                .foregroundStyle(model.error == nil ? Color.secondary : Color.red)

            HStack {
                Button("Reset to ⌃⌥Space", action: onReset)
                Spacer()
                Button("Cancel", action: onCancel)
            }
            .controlSize(.small)
        }
        .padding(16)
        .frame(width: 340)
    }
}
