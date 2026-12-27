// Draws the GotIt app icon: a checkmark built from audio-waveform bars
// ("heard it, done"), in the Drift & Convergence brand palette.
// Writes the default, dark and tinted variants into the given directory.
// Usage: swift Scripts/make-icon.swift GotIt/Assets.xcassets/AppIcon.appiconset
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32) -> CGColor {
    CGColor(
        colorSpace: space,
        components: [
            CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
            CGFloat(hex & 0xFF) / 255, 1,
        ])!
}

func gray(_ white: CGFloat) -> CGColor {
    CGColor(colorSpace: space, components: [white, white, white, 1])!
}

// Brand palette.
let dusk = color(0x1C1A29)
let lavender = color(0xB39DDB)  // Drift
let rust = color(0xD68844)  // accent
let sage = color(0xC9D198)  // Convergence

enum Variant: CaseIterable {
    case standard, dark, tinted

    var filename: String {
        switch self {
        case .standard: "AppIcon.png"
        case .dark: "AppIcon-Dark.png"
        case .tinted: "AppIcon-Tinted.png"
        }
    }

    /// The dark variant is transparent so the system's dark background shows through.
    var isTransparent: Bool { self == .dark }

    /// Colours for the falling (drift), vertex and rising (convergence) bars.
    /// The tinted variant is grayscale; the system applies the user's tint.
    var barColors: (drift: CGColor, vertex: CGColor, converge: CGColor) {
        switch self {
        case .standard, .dark: (lavender, rust, sage)
        case .tinted: (gray(0.62), gray(1), gray(0.85))
        }
    }
}

// Waveform bars whose centres trace a checkmark.
let barWidth: CGFloat = 76
let firstX: CGFloat = 226
let step: CGFloat = 95.5
let vertexIndex = 2
let vertexY: CGFloat = 690
let heights: [CGFloat] = [150, 200, 250, 205, 165, 215, 150]

func render(_ variant: Variant) -> CGImage {
    let alpha: CGImageAlphaInfo = variant.isTransparent ? .premultipliedLast : .noneSkipLast
    let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: alpha.rawValue)!

    // Work in top-left-origin coordinates.
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: 1, y: -1)

    switch variant {
    case .standard:
        // Dusk, lifted slightly towards the top-left.
        let gradient = CGGradient(
            colorsSpace: space, colors: [color(0x2E2A44), dusk] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(
            gradient, start: .zero, end: CGPoint(x: size, y: size), options: [])
        ctx.setShadow(
            offset: CGSize(width: 0, height: -14), blur: 36,
            color: CGColor(colorSpace: space, components: [0, 0, 0, 0.35]))
    case .dark:
        break
    case .tinted:
        ctx.setFillColor(gray(0))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    }

    let colors = variant.barColors
    for (i, height) in heights.enumerated() {
        let x = firstX + CGFloat(i) * step
        let y = vertexY - CGFloat(abs(i - vertexIndex)) * step
        let rect = CGRect(x: x - barWidth / 2, y: y - height / 2, width: barWidth, height: height)
        ctx.setFillColor(
            i < vertexIndex ? colors.drift : i == vertexIndex ? colors.vertex : colors.converge)
        ctx.addPath(
            CGPath(
                roundedRect: rect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2,
                transform: nil))
        ctx.fillPath()
    }
    return ctx.makeImage()!
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for variant in Variant.allCases {
    let url = directory.appendingPathComponent(variant.filename)
    let dest = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, render(variant), nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(url.path)") }
}
