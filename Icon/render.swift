// Renders the Murmur app icon: swift Icon/render.swift <out.png>
import SwiftUI
import AppKit

struct IconView: View {
    // macOS icon grid: 1024 canvas, 824 squircle centered, 185 corner radius.
    let bars: [CGFloat] = [0.34, 0.62, 1.0, 0.78, 0.5, 0.28]
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(stops: [
                    .init(color: Color(red: 1.00, green: 0.62, blue: 0.36), location: 0),
                    .init(color: Color(red: 0.98, green: 0.31, blue: 0.47), location: 0.48),
                    .init(color: Color(red: 0.46, green: 0.32, blue: 0.98), location: 1),
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(
                    RoundedRectangle(cornerRadius: 185, style: .continuous)
                        .fill(RadialGradient(colors: [.white.opacity(0.2), .clear],
                                             center: UnitPoint(x: 0.3, y: 0.1), startRadius: 0, endRadius: 620))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 185, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.05)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 4)
                )
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.28), radius: 24, y: 14)

            // The pill
            ZStack {
                Capsule()
                    .fill(LinearGradient(colors: [Color(white: 0.13), Color(white: 0.02)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.04)],
                                                                   startPoint: .top, endPoint: .bottom), lineWidth: 3))
                    .shadow(color: Color(red: 0.25, green: 0.05, blue: 0.3).opacity(0.55), radius: 40, y: 22)
                HStack(spacing: 30) {
                    ForEach(bars.indices, id: \.self) { i in
                        Capsule().fill(Color.white).frame(width: 30, height: 34 + bars[i] * 150)
                    }
                }
            }
            .frame(width: 580, height: 270)
        }
        .frame(width: 1024, height: 1024)
    }
}

@MainActor func render() {
    let renderer = ImageRenderer(content: IconView())
    renderer.scale = 1
    guard let cg = renderer.cgImage else { fatalError("render failed") }
    let rep = NSBitmapImageRep(cgImage: cg)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
MainActor.assumeIsolated { render() }
