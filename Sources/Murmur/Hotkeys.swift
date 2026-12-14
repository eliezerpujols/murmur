import AppKit
import Carbon.HIToolbox

/// Two triggers feeding the same press/release callbacks:
/// - Right Option on its own (needs Accessibility permission)
/// - Control+Option+Space via Carbon (works without any permission)
@MainActor
final class Hotkeys {
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    /// Another key was pressed while Right Option was held (it was a chord, not dictation).
    var onChord: () -> Void = {}
    var onEscape: () -> Void = {}

    private var monitors: [Any] = []
    private var rightOptionDown = false
    private var carbonDown = false
    private var hotKeyRef: EventHotKeyRef?
    private var permissionTimer: Timer?

    fileprivate static weak var shared: Hotkeys?

    func start() {
        Hotkeys.shared = self
        registerCarbon()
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
    }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(m) }
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            if event.keyCode == UInt16(kVK_Escape) { onEscape(); return }
            if rightOptionDown { onChord() }
        case .flagsChanged:
            let raw = event.modifierFlags.rawValue
            let rightOptionBit: UInt = 0x40   // NX_DEVICERALTKEYMASK
            if event.keyCode == UInt16(kVK_RightOption) {
                let down = raw & rightOptionBit != 0
                let others = event.modifierFlags.intersection([.command, .control, .shift, .function])
                if down && !rightOptionDown && others.isEmpty {
                    rightOptionDown = true
                    onPress()
                } else if !down && rightOptionDown {
                    rightOptionDown = false
                    onRelease()
                }
            } else if rightOptionDown {
                // Another modifier joined in: treat as a shortcut, not dictation.
                onChord()
            }
        default:
            break
        }
    }

    private func registerCarbon() {
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            let kind = GetEventKind(event)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let hk = Hotkeys.shared else { return }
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
        let id = EventHotKeyID(signature: OSType(0x4D524D52), id: 1)   // 'MRMR'
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), id,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}
