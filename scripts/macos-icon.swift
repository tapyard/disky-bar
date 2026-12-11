// Draws the app icon until real art exists (`scripts/macos.sh icon`): an AppIcon.iconset (every
// size iconutil wants) at the first argument's path. The icon is the status item's glyph — two
// vertical bars filled from the bottom — on a dark rounded tile, the fill in the accent orange.
// Plain CoreGraphics and ImageIO, so it runs headless.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: macos-icon.swift <out.iconset>\n".utf8))
    exit(2)
}
let iconsetURL = URL(fileURLWithPath: arguments[1])
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func drawIcon(pixels: Int) -> CGImage {
    let size = CGFloat(pixels)
    guard let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fatalError("cannot create a bitmap context") }
    // macOS's icon grid: an 824/1024 rounded square, centred.
    let inset = size * 100 / 1024
    let tile = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let radius = tile.width * 0.225
    context.saveGState()
    context.addPath(CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.clip()
    let colors = [CGColor(red: 0.20, green: 0.21, blue: 0.24, alpha: 1),
                  CGColor(red: 0.09, green: 0.10, blue: 0.12, alpha: 1)] as CFArray
    let gradient = CGGradient(colorsSpace: srgb, colors: colors, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
    context.restoreGState()

    // Two capsules, the left 45 % full, the right 80 % full, filled from the bottom.
    let barWidth = tile.width * 0.20, barHeight = tile.height * 0.58
    let gap = tile.width * 0.10
    let originX = tile.midX - barWidth - gap / 2
    let bottom = tile.midY - barHeight / 2
    for (index, fill) in [0.45, 0.80].enumerated() {
        let rect = CGRect(x: originX + CGFloat(index) * (barWidth + gap), y: bottom, width: barWidth, height: barHeight)
        let capsule = CGPath(roundedRect: rect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil)
        context.saveGState()
        context.addPath(capsule)
        context.clip()
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
        context.fill(rect)
        context.setFillColor(CGColor(red: 0.95, green: 0.55, blue: 0.16, alpha: 1))
        context.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * fill))
        context.restoreGState()
    }
    return context.makeImage()!
}

try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        let url = iconsetURL.appendingPathComponent(name)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fatalError("cannot write \(url.path)") }
        CGImageDestinationAddImage(destination, drawIcon(pixels: points * scale), nil)
        guard CGImageDestinationFinalize(destination) else { fatalError("cannot write \(url.path)") }
    }
}
