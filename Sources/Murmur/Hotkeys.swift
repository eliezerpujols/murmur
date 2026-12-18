import AppKit
import Carbon.HIToolbox

/// Two configurable triggers that each toggle dictation:
/// - a modifier key tapped on its own, e.g. right ⌥ (needs Accessibility permission).
///   It fires on release, and only for a quick tap with nothing else pressed, so ⌥E or ⌘-click never trigger it.
/// - a key combination via Carbon, e.g. ⌃⌥Space (works without any permission). It fires on press.
@MainActor
final class Hotkeys {
    var onTrigger: () -> Void = {}

    var holdKey: HoldKey = .rightOption {
        didSet { tapStartedAt = nil }
    }
    /// Ignore all triggers, e.g. while recording a new shortcut.
    var paused = false {
        didSet { tapStartedAt = nil; carbonDown = false }
    }

    /// A tap is a press and release shorter than this.
    private let tapLimit: TimeInterval = 0.6
    private var monitors: [Any] = []
    /// When the single key went down, while it still could be a clean tap.
    private var tapStartedAt: Date?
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
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(m) }
    }

    private func handle(_ event: NSEvent) {
        guard !paused else { return }
        switch event.type {
        case .flagsChanged:
            guard holdKey != .none else { return }
            if event.keyCode == holdKey.keyCode {
                if holdKey.isDown(event.modifierFlags) {
                    let others = event.modifierFlags
                        .intersection([.command, .control, .option, .shift, .function])
                        .subtracting(holdKey.flag)
                    tapStartedAt = others.isEmpty ? Date() : nil
                } else if let start = tapStartedAt {
                    tapStartedAt = nil
                    if Date().timeIntervalSince(start) < tapLimit { onTrigger() }
                }
            } else {
                tapStartedAt = nil   // another modifier joined in: a shortcut, not a tap
            }
        default:
            tapStartedAt = nil       // a key or click while the key was down: a shortcut, not a tap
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
                        hk.onTrigger()
                    } else if kind == UInt32(kEventHotKeyReleased) {
                        hk.carbonDown = false
                    }
                }
            }
            return noErr
        }, types.count, &types, nil, nil)
    }
}
