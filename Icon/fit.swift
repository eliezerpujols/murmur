// Fits icon artwork to the exact macOS app icon shape so macOS 26 shows it full size
// (otherwise it shrinks non-conforming icons into a gray tile).
// usage: swift Icon/fit.swift <artwork-1024.png> <out-1024.png>
import SwiftUI
import AppKit

let args = CommandLine.arguments
let art = NSImage(contentsOfFile: args[1])!

struct Fitted: View {
    let art: NSImage
    var body: some View {
        ZStack {
            // Base in the object's edge color fills any gap where the artwork's corners are rounder.
            LinearGradient(colors: [Color(red: 0.67, green: 0.68, blue: 0.72), Color(red: 0.58, green: 0.58, blue: 0.62)],
                           startPoint: .top, endPoint: .bottom)
            Image(nsImage: art).resizable().frame(width: 1024, height: 1024)
        }
        .frame(width: 1024, height: 1024)
        .mask(RoundedRectangle(cornerRadius: 185, style: .continuous).frame(width: 824, height: 824))
    }
}

MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: Fitted(art: art))
    renderer.scale = 1
    let rep = NSBitmapImageRep(cgImage: renderer.cgImage!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
}
