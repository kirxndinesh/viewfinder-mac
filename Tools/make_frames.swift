// Renders the test-pattern JPEG frames the simulated camera streams as live view.
// Usage: swift Tools/make_frames.swift <output-dir> [count]
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: make_frames.swift <output-dir> [count]\n".data(using: .utf8)!)
    exit(2)
}
let outDir = URL(fileURLWithPath: args[1], isDirectory: true)
let count = args.count >= 3 ? Int(args[2]) ?? 48 : 48
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let width = 1024
let height = 576
let space = CGColorSpaceCreateDeviceRGB()

func drawText(_ ctx: CGContext, _ text: String, size: CGFloat, x: CGFloat, y: CGFloat, alpha: CGFloat = 1) {
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String):
            CGColor(red: 1, green: 1, blue: 1, alpha: alpha),
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, ctx)
}

for index in 0..<count {
    guard
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { fatalError("no context") }

    // Background gradient: a dark blue-grey studio wall.
    let gradient = CGGradient(
        colorsSpace: space,
        colors: [
            CGColor(red: 0.10, green: 0.13, blue: 0.18, alpha: 1),
            CGColor(red: 0.22, green: 0.27, blue: 0.33, alpha: 1),
        ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(
        gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: height), options: [])

    // SMPTE-ish colour bars across the bottom third.
    let bars: [(CGFloat, CGFloat, CGFloat)] = [
        (0.75, 0.75, 0.75), (0.75, 0.75, 0), (0, 0.75, 0.75), (0, 0.75, 0),
        (0.75, 0, 0.75), (0.75, 0, 0), (0, 0, 0.75),
    ]
    let barWidth = CGFloat(width) / CGFloat(bars.count)
    for (i, c) in bars.enumerated() {
        ctx.setFillColor(CGColor(red: c.0, green: c.1, blue: c.2, alpha: 1))
        ctx.fill(CGRect(x: CGFloat(i) * barWidth, y: 0, width: barWidth + 1, height: 150))
    }

    // A moving sweep so the stream visibly updates.
    let phase = CGFloat(index) / CGFloat(count)
    let sweepX = phase * CGFloat(width)
    ctx.setFillColor(CGColor(red: 1, green: 0.55, blue: 0.1, alpha: 0.85))
    ctx.fill(CGRect(x: sweepX - 6, y: 150, width: 12, height: CGFloat(height) - 150))

    // A rotating "subject" disc.
    let angle = phase * 2 * .pi
    let cx = CGFloat(width) * 0.5 + cos(angle) * 180
    let cy = CGFloat(height) * 0.62 + sin(angle) * 90
    ctx.setFillColor(CGColor(red: 0.95, green: 0.85, blue: 0.7, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: cx - 40, y: cy - 40, width: 80, height: 80))

    drawText(ctx, "SIMULATED NIKON ZR", size: 44, x: 40, y: CGFloat(height) - 80)
    drawText(ctx, "test pattern · frame \(index + 1)/\(count)", size: 22, x: 42,
             y: CGFloat(height) - 115, alpha: 0.7)

    guard let image = ctx.makeImage() else { fatalError("no image") }
    let url = outDir.appendingPathComponent(String(format: "frame_%03d.jpg", index))
    guard
        let dest = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
    else { fatalError("no destination") }
    CGImageDestinationAddImage(
        dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { fatalError("write failed") }
}
print("wrote \(count) frames to \(outDir.path)")
