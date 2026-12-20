import AppKit
import SwiftUI

enum PillState: Equatable {
    case listening, processing, copied, message(String)
}

@MainActor
final class OverlayModel: ObservableObject {
    @Published var visible = false
    @Published var state: PillState = .listening
    @Published var bars: [CGFloat] = Array(repeating: 0, count: 6)
    /// The pointer is over the pill while it's listening: show the stop button.
    @Published var hovering = false
}

/// The black pill at the bottom center of the screen.
@MainActor
final class OverlayController {
    private let model = OverlayModel()
    private let panel: NSPanel
    private var hideWork: DispatchWorkItem?
    private let weights: [CGFloat] = [0.55, 0.8, 1.0, 0.9, 0.7, 0.5]
    private var hoverTimer: Timer?
    /// Size of the pill while listening, and its gap from the bottom of the panel (see PillView).
    private let pillSize = NSSize(width: 72, height: 30)
    private let pillBottom: CGFloat = 18

    /// Called when the stop button on the pill is clicked.
    var onStop: (() -> Void)?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 80),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: PillView(model: model))
        host.frame = panel.contentView!.bounds
        host.autoresizingMask = [.width, .height]
        let click = ClickView(frame: panel.contentView!.bounds)
        click.autoresizingMask = [.width, .height]
        click.onClick = { [weak self] in self?.stopClicked() }
        host.addSubview(click)
        panel.contentView = host

        // Follow the user to another desktop or screen while the pill is showing.
        let follow: (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.followActiveSpace() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: follow)
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: follow)
    }

    /// The panel joins every desktop, but after desktops are rebuilt (a display was plugged in or
    /// removed) a window can stay attached to one of them only. Put it back on the current one.
    private func bringToActiveSpace() {
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        if !panel.isOnActiveSpace {
            panel.orderOut(nil)
        }
        panel.orderFrontRegardless()
    }

    private func followActiveSpace() {
        guard model.visible else { return }
        position()
        bringToActiveSpace()
    }

    func show(_ state: PillState) {
        hideWork?.cancel()
        model.state = state
        model.bars = Array(repeating: 0, count: weights.count)
        if !model.visible {
            position()
            bringToActiveSpace()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) { model.visible = true }
        }
        updateHoverTracking()
    }

    func set(_ state: PillState) {
        withAnimation(.easeInOut(duration: 0.18)) { model.state = state }
        updateHoverTracking()
    }

    func flash(_ state: PillState, for seconds: Double = 1.2) {
        show(state)
        set(state)
        scheduleHide(after: seconds)
    }

    func hide() { scheduleHide(after: 0) }

    func push(level: Float) {
        guard model.visible, model.state == .listening else { return }
        let l = CGFloat(level)
        withAnimation(.easeOut(duration: 0.09)) {
            model.bars = weights.map { w in min(1, l * w * CGFloat.random(in: 0.65...1.25)) }
        }
    }

    private func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.easeIn(duration: 0.16)) { self.model.visible = false }
            self.updateHoverTracking()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, !self.model.visible else { return }
                self.panel.orderOut(nil)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: - Stop button on hover

    /// While listening, watch the pointer: over the pill, show the stop button and take clicks;
    /// anywhere else, let clicks pass through to the windows underneath.
    private func updateHoverTracking() {
        let listening = model.visible && model.state == .listening
        if listening, hoverTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkHover() }
            }
            RunLoop.main.add(timer, forMode: .common)
            hoverTimer = timer
            checkHover()
        } else if !listening {
            hoverTimer?.invalidate()
            hoverTimer = nil
            setHovering(false)
        }
    }

    private func checkHover() {
        let f = panel.frame
        let pill = NSRect(x: f.midX - pillSize.width / 2, y: f.minY + pillBottom,
                          width: pillSize.width, height: pillSize.height)
        setHovering(NSMouseInRect(NSEvent.mouseLocation, pill.insetBy(dx: -4, dy: -4), false))
    }

    private func setHovering(_ on: Bool) {
        panel.ignoresMouseEvents = !on
        guard model.hovering != on else { return }
        withAnimation(.easeInOut(duration: 0.2)) { model.hovering = on }
    }

    private func stopClicked() {
        guard model.hovering, model.state == .listening else { return }
        onStop?()
    }

    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.minY + 14))
    }
}

struct PillView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        ZStack {
            Capsule()
                .fill(Color.black)
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            content
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
                .id(contentID)
        }
        .frame(width: width, height: 30)
        .scaleEffect(model.visible ? 1 : 0.5)
        .opacity(model.visible ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 18)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: width)
    }

    private var width: CGFloat {
        switch model.state {
        case .listening, .processing: 72
        case .copied: 96
        case .message(let text): min(200, CGFloat(text.count) * 6.5 + 32)
        }
    }

    private var contentID: String {
        switch model.state {
        case .listening: "l"
        case .processing: "p"
        case .copied: "c"
        case .message(let t): "m" + t
        }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .listening:
            ZStack {
                HStack(spacing: 3) {
                    ForEach(model.bars.indices, id: \.self) { i in
                        Capsule()
                            .fill(Color.white)
                            .frame(width: 2.5, height: 3.5 + model.bars[i] * 13)
                    }
                }
                .opacity(model.hovering ? 0 : 1)
                .blur(radius: model.hovering ? 3 : 0)
                .scaleEffect(model.hovering ? 0.7 : 1)

                StopIcon()
                    .opacity(model.hovering ? 1 : 0)
                    .blur(radius: model.hovering ? 0 : 3)
                    .scaleEffect(model.hovering ? 1 : 0.6)
            }
        case .processing:
            Spinner()
        case .copied:
            Label("Copied", systemImage: "doc.on.clipboard")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
        case .message(let text):
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }
}

/// Hugeicons "Stop", filled (Resources/MenuIcons/pill-stop.svg).
private struct StopIcon: View {
    private static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "pill-stop", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        return image
    }()

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image)
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(.white)
                .frame(width: 15, height: 15)
        } else {
            RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 11, height: 11)
        }
    }
}

/// Takes clicks on the pill without activating Murmur, so the app you're typing in keeps focus.
private final class ClickView: NSView {
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

struct Spinner: View {
    @State private var spin = false
    var body: some View {
        Circle()
            .trim(from: 0.12, to: 1)
            .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            .frame(width: 13, height: 13)
            .rotationEffect(.degrees(spin ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { spin = true }
            }
    }
}
