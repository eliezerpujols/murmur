import AppKit
import Carbon.HIToolbox

/// Two configurable triggers feeding the same press/release callbacks:
/// - a modifier key pressed on its own, e.g. right ⌥ (needs Accessibility permission)
/// - a key combination via Carbon, e.g. ⌃⌥Space (works without any permission)
@MainActor
final class Hotkeys {
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    /// Another key was pressed while the hold key was down (it was a shortcut, not dictation).
    var onChord: () -> Void = {}
    var onEscape: () -> Void = {}

    var holdKey: HoldKey = .rightOption {
        didSet { holdDown = false }
    }
    /// Ignore all triggers, e.g. while recording a new shortcut.
    var paused = false {
        didSet { holdDown = false; carbonDown = false }
    }

    private var monitors: [Any] = []
    private var holdDown = false
    private var carbonDown = false
    private var hotKeyRef: EventHotKeyRef?
    private var handlerInstalled = false
    private var permissionTimer: Timer?

    fileprivate static weak var shared: Hotkeys?

    /// Returns false if the key combination couldn't be registered.
    @discardableResult
    func start(combo: KeyCombo?) -> Bool {
        Hotkeys.shared = self
        installCarbonHandler()
        let registered = register(combo)
        if AXIsProcessTrusted() {
            installMonitors()
        } else {
            // Global key monitors only deliver events once Accessibility is granted.
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard AXIsProcessTrusted() else { return }
                    timer.invalidate()
                    self?.installMonitors()
                }
            }
        }
        return registered
    }

    /// Registers a key combination (or removes it when nil). Returns false if the system refused it.
    @discardableResult
    func register(_ combo: KeyCombo?) -> Bool {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        carbonDown = false
        guard let combo else { return true }
        let id = EventHotKeyID(signature: OSType(0x4D524D52), id: 1)   // 'MRMR'
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, id,
                                         GetApplicationEventTarget(), 0, &hotKeyRef)
        return status == noErr
    }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(m) }
    }

    private func handle(_ event: NSEvent) {
        guard !paused else { return }
        switch event.type {
        case .keyDown:
            if event.keyCode == UInt16(kVK_Escape) { onEscape(); return }
            if holdDown { onChord() }
        case .flagsChanged:
            guard holdKey != .none else { return }
            if event.keyCode == holdKey.keyCode {
                let down = holdKey.isDown(event.modifierFlags)
                let others = event.modifierFlags
                    .intersection([.command, .control, .option, .shift, .function])
                    .subtracting(holdKey.flag)
                if down && !holdDown && others.isEmpty {
                    holdDown = true
                    onPress()
                } else if !down && holdDown {
                    holdDown = false
                    onRelease()
                }
            } else if holdDown {
                // Another modifier joined in: treat it as a shortcut, not dictation.
                onChord()
            }
        default:
            break
        }
    }

    private func installCarbonHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            let kind = GetEventKind(event)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let hk = Hotkeys.shared, !hk.paused else { return }
                    if kind == UInt32(kEventHotKeyPressed), !hk.carbonDown {
                        hk.carbonDown = true
                        hk.onPress()
                    } else if kind == UInt32(kEventHotKeyReleased), hk.carbonDown {
                        hk.carbonDown = false
                        hk.onRelease()
                    }
                }
            }
            return noErr
        }, types.count, &types, nil, nil)
    }
}
