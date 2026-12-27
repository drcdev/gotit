// Draws the GotIt app icon: a checkmark built from audio-waveform bars
// ("heard it, done"). Usage: swift Scripts/make-icon.swift <output.png>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

// Work in top-left-origin coordinates.
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

func color(_ hex: UInt32) -> CGColor {
    CGColor(
        colorSpace: space,
        components: [
            CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
            CGFloat(hex & 0xFF) / 255, 1,
        ])!
}

// Background: indigo to teal, top-left to bottom-right.
let gradient = CGGradient(
    colorsSpace: space,
    colors: [color(0x4B2FE0), color(0x2467D6), color(0x10B8A6)] as CFArray,
    locations: [0, 0.5, 1])!
ctx.drawLinearGradient(
    gradient, start: .zero, end: CGPoint(x: size, y: size), options: [])

// Waveform bars whose centres trace a checkmark.
let barWidth: CGFloat = 76
let firstX: CGFloat = 226
let step: CGFloat = 95.5
let vertexIndex = 2
let vertexY: CGFloat = 690
let heights: [CGFloat] = [150, 200, 250, 205, 165, 215, 150]

ctx.setShadow(
    offset: CGSize(width: 0, height: -14), blur: 36,
    color: CGColor(colorSpace: space, components: [0, 0, 0.2, 0.28]))
ctx.setFillColor(color(0xFFFFFF))
for (i, height) in heights.enumerated() {
    let x = firstX + CGFloat(i) * step
    let y = vertexY - CGFloat(abs(i - vertexIndex)) * step
    let rect = CGRect(x: x - barWidth / 2, y: y - height / 2, width: barWidth, height: height)
    ctx.addPath(
        CGPath(roundedRect: rect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
}
ctx.fillPath()

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(url.path)") }
