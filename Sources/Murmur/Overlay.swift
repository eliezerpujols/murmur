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
}

/// The black pill at the bottom center of the screen.
@MainActor
final class OverlayController {
    private let model = OverlayModel()
    private let panel: NSPanel
    private var hideWork: DispatchWorkItem?
    private let weights: [CGFloat] = [0.55, 0.8, 1.0, 0.9, 0.7, 0.5]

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
        panel.contentView = host
    }

    func show(_ state: PillState) {
        hideWork?.cancel()
        model.state = state
        model.bars = Array(repeating: 0, count: weights.count)
        if !model.visible {
            position()
            panel.orderFrontRegardless()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) { model.visible = true }
        }
    }

    func set(_ state: PillState) {
        withAnimation(.easeInOut(duration: 0.18)) { model.state = state }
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, !self.model.visible else { return }
                self.panel.orderOut(nil)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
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
            HStack(spacing: 3) {
                ForEach(model.bars.indices, id: \.self) { i in
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 2.5, height: 3.5 + model.bars[i] * 13)
                }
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
