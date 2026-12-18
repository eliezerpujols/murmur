import AppKit
import SwiftUI

/// Which page the panel shows.
@MainActor
final class PanelModel: ObservableObject {
    enum Page { case history, settings }
    @Published var page: Page = .history
}

/// The panel content: history, or settings, sliding between them.
struct PanelView: View {
    @ObservedObject var model: PanelModel
    let store: HistoryStore
    let shortcuts: ShortcutSettings
    let prefs: Preferences
    let actions: SettingsActions

    var body: some View {
        ZStack {
            switch model.page {
            case .history:
                HistoryView(store: store) { go(.settings) }
                    .transition(.move(edge: .leading))
            case .settings:
                SettingsView(shortcuts: shortcuts, prefs: prefs, actions: actions) { go(.history) }
                    .transition(.move(edge: .trailing))
            }
        }
        .frame(width: 360, height: 460)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipped()
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
    }

    private func go(_ page: PanelModel.Page) {
        withAnimation(.snappy(duration: 0.25)) { model.page = page }
    }
}

/// The window that drops down under the menu bar icon.
/// A custom panel instead of NSPopover so its size and position are fixed and predictable.
@MainActor
final class HistoryPanel: NSObject, NSWindowDelegate {
    private let size = NSSize(width: 360, height: 460)
    private let panel: KeyPanel
    private var clickMonitor: Any?
    private let model = PanelModel()
    private let prefs: Preferences

    var isVisible: Bool { panel.isVisible }

    init(store: HistoryStore, shortcuts: ShortcutSettings, prefs: Preferences, actions: SettingsActions) {
        self.prefs = prefs
        panel = KeyPanel(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.hide() }

        // Rounded corners come from this view's mask.
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .windowBackground
        background.blendingMode = .behindWindow
        background.state = .active
        background.maskImage = Self.roundedMask(radius: 16)
        background.autoresizingMask = [.width, .height]

        let host = NSHostingView(rootView: PanelView(model: model, store: store, shortcuts: shortcuts,
                                                     prefs: prefs, actions: actions))
        host.frame = background.bounds
        host.autoresizingMask = [.width, .height]
        background.addSubview(host)
        panel.contentView = background
    }

    var page: PanelModel.Page { model.page }

    func show(below button: NSStatusBarButton, page: PanelModel.Page) {
        guard let buttonWindow = button.window else { return }
        prefs.refresh()
        if panel.isVisible {
            withAnimation(.snappy(duration: 0.25)) { model.page = page }
            return
        }
        model.page = page
        let anchor = buttonWindow.frame
        let screen = buttonWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor
        var x = anchor.midX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        let y = anchor.minY - size.height - 6
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 1
        }

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    func hide() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.panel.orderOut(nil)
                self?.model.page = .history   // also stops a combination recorder that was listening
            }
        })
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        MainActor.assumeIsolated { hide() }
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// A borderless panel that can still take keyboard focus (for the search field) and closes on Esc.
final class KeyPanel: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }
}
