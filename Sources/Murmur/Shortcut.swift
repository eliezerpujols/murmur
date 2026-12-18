import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A modifier key that toggles dictation when tapped on its own.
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
}

extension KeyCombo {
    /// The key equivalent and modifiers that display this combination in a menu, when it can be shown.
    var menuKey: (key: String, modifiers: NSEvent.ModifierFlags)? {
        var mods: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(controlKey) != 0 { mods.insert(.control) }
        if carbonModifiers & UInt32(optionKey) != 0 { mods.insert(.option) }
        if carbonModifiers & UInt32(shiftKey) != 0 { mods.insert(.shift) }
        if carbonModifiers & UInt32(cmdKey) != 0 { mods.insert(.command) }

        let code = Int(keyCode)
        var scalar: Int? = [
            kVK_Space: 0x20, kVK_Return: 0x0D, kVK_Tab: 0x09, kVK_Delete: 0x08, kVK_Escape: 0x1B,
            kVK_ForwardDelete: NSDeleteFunctionKey, kVK_LeftArrow: NSLeftArrowFunctionKey,
            kVK_RightArrow: NSRightArrowFunctionKey, kVK_UpArrow: NSUpArrowFunctionKey,
            kVK_DownArrow: NSDownArrowFunctionKey, kVK_Home: NSHomeFunctionKey, kVK_End: NSEndFunctionKey,
            kVK_PageUp: NSPageUpFunctionKey, kVK_PageDown: NSPageDownFunctionKey,
        ][code]
        if scalar == nil, let name = Self.functionKeys[code], let n = Int(name.dropFirst()) {
            scalar = NSF1FunctionKey + n - 1
        }
        if let scalar, let u = UnicodeScalar(scalar) { return (String(Character(u)), mods) }

        let name = display.drop { "⌃⌥⇧⌘".contains($0) }
        guard name.count == 1 else { return nil }
        return (name.lowercased(), mods)
    }
}
