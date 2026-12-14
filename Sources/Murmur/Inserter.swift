import AppKit
import ApplicationServices

/// Pastes into the focused text field, or leaves the text on the clipboard.
@MainActor
enum Inserter {
    /// Apps whose text input isn't always exposed as a text element.
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "com.superlogical.rex",
    ]

    enum Outcome { case pasted, copied }

    static func deliver(_ text: String) -> Outcome {
        if AXIsProcessTrusted(), focusIsEditable() {
            paste(text)
            return .pasted
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        return .copied
    }

    static func focusIsEditable() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        if let id = app.bundleIdentifier, terminals.contains(id) { return true }

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        // Electron apps (Slack, VS Code, Cursor…) only expose their tree when asked.
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        var focused: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focused) != .success {
            let system = AXUIElementCreateSystemWide()
            guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success
            else { return false }
        }
        guard let ref = focused, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return false }
        let element = ref as! AXUIElement

        var roleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)
        let role = roleRef as? String ?? ""
        if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) { return true }

        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
           settable.boolValue, role != "AXSlider", role != "AXCheckBox" { return true }

        var names: CFArray?
        if AXUIElementCopyAttributeNames(element, &names) == .success, let list = names as? [String] {
            // Web content: contenteditable regions expose these.
            if list.contains("AXEditableAncestor") || list.contains(kAXSelectedTextRangeAttribute) { return true }
        }
        return false
    }

    private static func paste(_ text: String) {
        let pb = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types { if let d = item.data(forType: type) { entry[type] = d } }
            return entry
        }

        pb.clearContents()
        pb.setString(text, forType: .string)
        // Tell clipboard managers not to record this.
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let ours = pb.changeCount

        let source = CGEventSource(stateID: .combinedSessionState)
        let vKey: CGKeyCode = 0x09   // "v"
        let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard pb.changeCount == ours, !saved.isEmpty else { return }
            pb.clearContents()
            let items = saved.map { entry -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in entry { item.setData(data, forType: type) }
                return item
            }
            pb.writeObjects(items)
        }
    }
}
