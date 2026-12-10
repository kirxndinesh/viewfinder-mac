// Draws Viewfinder's brand from one set of numbers: the app icon, the mark, the lockups, the
// colour sheet and the GitHub social preview. BRANDING.md explains each of them.
//
//   swift Tools/make_brand.swift          # app icon on the dark tile (the owner's choice)
//   swift Tools/make_brand.swift orange   # app icon on the orange tile instead
//
// Run it from the project root. It writes:
//   Resources/AppIcon.icns                       the icon inside the app bundle
//   brand/icon/viewfinder-icon-<px>.png          dark-tile icon, 16 to 1024 px
//   brand/icon/viewfinder-icon-orange-<px>.png   orange-tile alternate, 256 to 1024 px
//   brand/icon/viewfinder-icon.svg               dark-tile icon as vectors (no drop shadow)
//   brand/mark/viewfinder-mark-<colour>.svg|png  the mark alone: film, ink, white, black
//   brand/mark/viewfinder-mark-construction.svg  how the mark is built, with its clear space
//   brand/lockup/viewfinder-lockup-on-<ground>.png  mark and wordmark, transparent background
//   brand/palette.png                            the colour sheet
//   brand/social-preview.png                     1280 x 640, for GitHub's social preview
//
// To rebrand a fork: change `Brand` and `Palette` below, draw your own mark in `markPath`, run
// this, then follow "Make it your own" in README.md.
import AppKit
import CoreGraphics
import CoreText
import Foundation
import SwiftUI

// MARK: - The brand's facts

enum Brand {
    static let name = "Viewfinder"
    static let fileStem = "viewfinder"
    static let tagline = "Live view and remote for the Nikon ZR"
}

/// The colours, from the OpenDesigner tokens (opendesigner/tokens, dark theme). The icon's
/// gradient stops are the only values that are not tokens: they light the tile and the mark.
enum Palette {
    static let picture: UInt32 = 0x0A0A0A  // color.surface.picture
    static let strip: UInt32 = 0x151515  // color.surface.sunken
    static let panel: UInt32 = 0x1D1D1D  // color.surface.base
    static let cell: UInt32 = 0x252525  // color.surface.raised
    static let overlay: UInt32 = 0x2D2D2D  // color.surface.overlay
    static let seam: UInt32 = 0x363636  // color.border.separator
    static let edge: UInt32 = 0x3F3F3F  // color.border.subtle
    static let strongEdge: UInt32 = 0x808080  // color.border.strong
    static let ink: UInt32 = 0xE9E9E9  // color.text.primary
    static let inkSecondary: UInt32 = 0xABABAB  // color.text.secondary
    static let edgeInk: UInt32 = 0xE79B5A  // color.text.accent
    static let filmBase: UInt32 = 0xD9822B  // color.bg.brand
    static let onFilmBase: UInt32 = 0x151515  // color.text.on-brand
    static let tally: UInt32 = 0xFF3B30  // color.bg.recording
    static let focus: UInt32 = 0x34C759  // color.border.focus-confirmed
    static let warning: UInt32 = 0xFCCF83  // color.text.warning
    static let scopeTrace: UInt32 = 0x99FFA6  // color.chart.scope-trace
    static let scopeRed: UInt32 = 0xFF594D  // color.chart.scope-red
    static let scopeGreen: UInt32 = 0x59FF66  // color.chart.scope-green
    static let scopeBlue: UInt32 = 0x668CFF  // color.chart.scope-blue

    // Icon only: light falling from above on the tile and on the mark.
    static let darkTile: [UInt32] = [0x262626, 0x181818, 0x0E0E0E]
    static let orangeTile: [UInt32] = [0xE6923C, 0xD9822B, 0xBF6A1D]
    static let filmMark: [UInt32] = [0xEDA466, 0xE08A35, 0xD07A26]
    static let inkMark: [UInt32] = [0x1C1C1C, 0x151515, 0x0E0E0E]
}

enum Variant: String { case orange, dark }
let iconVariant = Variant(rawValue: CommandLine.arguments.dropFirst().first ?? "dark") ?? .dark

// MARK: - Geometry

/// Apple's macOS icon grid: an 824 pt body centred on a 1024 canvas, continuous corners.
let canvas: CGFloat = 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let corner: CGFloat = 185

/// The mark, in units of the circle's radius r: a circle (the lens) and a triangle (the view)
/// whose point sits at the circle's centre, its upright edge 1.5 r to the right, as tall as the
/// circle. Filled even-odd, so the overlap is cut out of both. It is 2.5 r wide and 2 r tall.
let iconR: CGFloat = 180
let markWidthInR: CGFloat = 2.5
let markHeightInR: CGFloat = 2
/// The triangle's corners are softened by this fraction of r (7 px at r = 180).
let cornerInR: CGFloat = 7 / 180

func markPath(centre: CGPoint, r: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.addEllipse(in: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
    let edgeX = centre.x + 1.5 * r
    path.addPath(
        softTriangle(
            CGPoint(x: edgeX, y: centre.y + r), CGPoint(x: edgeX, y: centre.y - r), centre,
            radius: cornerInR * r))
    return path
}

/// A triangle with slightly softened corners, as in the owner's artwork.
func softTriangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
    path.addArc(tangent1End: b, tangent2End: c, radius: radius)
    path.addArc(tangent1End: c, tangent2End: a, radius: radius)
    path.addArc(tangent1End: a, tangent2End: b, radius: radius)
    path.closeSubpath()
    return path
}

/// The mark centred in a box: the circle's centre sits 0.25 r left of the box's centre.
func markCentre(in box: CGRect, r: CGFloat) -> CGPoint {
    CGPoint(x: box.midX - 0.25 * r, y: box.midY)
}

func squircle(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    // SwiftUI's continuous corner is the curve the system draws for app icons.
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

// MARK: - Drawing helpers

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func hexString(_ hex: UInt32) -> String { String(format: "#%06X", hex) }

func gradient(_ hexes: [UInt32]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: hexes.map { rgb($0) } as CFArray, locations: [0, 0.5, 1])!
}

func makeContext(width: Int, height: Int) -> CGContext {
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setShouldSmoothFonts(false)
    return ctx
}

func writePNG(_ image: CGImage, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "brand", code: 1)
    }
    try data.write(to: url)
}

func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
}

/// The system font (SF Pro on macOS), as the app sets it.
func systemFont(_ size: CGFloat, _ weight: NSFont.Weight, condensed: Bool = false) -> NSFont {
    condensed
        ? NSFont.systemFont(ofSize: size, weight: weight, width: .condensed)
        : NSFont.systemFont(ofSize: size, weight: weight)
}

struct TextLine {
    let line: CTLine
    let width: CGFloat
    let font: NSFont

    init(_ string: String, font: NSFont, color: UInt32, kern: CGFloat = 0) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): rgb(color),
            .kern: kern,
        ]
        line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        self.font = font
    }

    /// Draws with the baseline at `baseline` (CoreGraphics coordinates, y up).
    func draw(in ctx: CGContext, x: CGFloat, baseline: CGFloat) {
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

/// Edge print: small condensed capitals with open tracking, like the numbers on a film's margin.
/// macOS keeps its own spelling.
func edgePrint(_ string: String, size: CGFloat, color: UInt32 = Palette.edgeInk) -> TextLine {
    TextLine(string.uppercased().replacingOccurrences(of: "MACOS", with: "macOS"), font: systemFont(size, .semibold, condensed: true), color: color, kern: size * 0.12)
}

// MARK: - The app icon

func drawIcon(in ctx: CGContext, variant: Variant, shadow: Bool = true) {
    let tile = gradient(variant == .dark ? Palette.darkTile : Palette.orangeTile)
    let mark = gradient(variant == .dark ? Palette.filmMark : Palette.inkMark)

    if shadow {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: rgb(0x000000, 0.4))
        ctx.addPath(squircle(body, corner))
        ctx.setFillColor(rgb(Palette.strip))
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(squircle(body, corner))
    ctx.clip()
    ctx.drawLinearGradient(
        tile, start: CGPoint(x: body.midX, y: body.maxY), end: CGPoint(x: body.midX, y: body.minY), options: [])

    let centre = markCentre(in: body, r: iconR)
    ctx.saveGState()
    ctx.addPath(markPath(centre: centre, r: iconR))
    ctx.clip(using: .evenOdd)
    ctx.drawLinearGradient(
        mark, start: CGPoint(x: centre.x, y: centre.y + iconR), end: CGPoint(x: centre.x, y: centre.y - iconR),
        options: [])
    ctx.restoreGState()
    ctx.restoreGState()

    // A hairline of light along the edge of the body.
    ctx.addPath(squircle(body.insetBy(dx: 1.5, dy: 1.5), corner - 1.5))
    ctx.setStrokeColor(rgb(0xFFFFFF, variant == .dark ? 0.10 : 0.18))
    ctx.setLineWidth(3)
    ctx.strokePath()
}

func renderIcon(size: Int, variant: Variant) -> CGImage {
    let ctx = makeContext(width: size, height: size)
    ctx.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    drawIcon(in: ctx, variant: variant)
    return ctx.makeImage()!
}

// MARK: - SVG

/// A CGPath as SVG path data, flipped so y runs down as SVG expects.
func svgPathData(_ path: CGPath, height: CGFloat) -> String {
    func n(_ v: CGFloat) -> String {
        let s = String(format: "%.2f", v)
        return s.hasSuffix(".00") ? String(s.dropLast(3)) : s
    }
    func p(_ point: CGPoint) -> String { "\(n(point.x)) \(n(height - point.y))" }
    var parts: [String] = []
    path.applyWithBlock { element in
        let e = element.pointee
        switch e.type {
        case .moveToPoint: parts.append("M\(p(e.points[0]))")
        case .addLineToPoint: parts.append("L\(p(e.points[0]))")
        case .addQuadCurveToPoint: parts.append("Q\(p(e.points[0])) \(p(e.points[1]))")
        case .addCurveToPoint: parts.append("C\(p(e.points[0])) \(p(e.points[1])) \(p(e.points[2]))")
        case .closeSubpath: parts.append("Z")
        @unknown default: break
        }
    }
    return parts.joined(separator: " ")
}

func svgGradient(id: String, _ hexes: [UInt32]) -> String {
    """
        <linearGradient id="\(id)" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stop-color="\(hexString(hexes[0]))"/>
          <stop offset="0.5" stop-color="\(hexString(hexes[1]))"/>
          <stop offset="1" stop-color="\(hexString(hexes[2]))"/>
        </linearGradient>
    """
}

func iconSVG() -> String {
    let centre = markCentre(in: body, r: iconR)
    let hairline = squircle(body.insetBy(dx: 1.5, dy: 1.5), corner - 1.5)
    return """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
          <title>\(Brand.name) app icon</title>
          <defs>
        \(svgGradient(id: "tile", Palette.darkTile))
        \(svgGradient(id: "mark", Palette.filmMark))
          </defs>
          <path d="\(svgPathData(squircle(body, corner), height: canvas))" fill="url(#tile)"/>
          <path d="\(svgPathData(markPath(centre: centre, r: iconR), height: canvas))" fill="url(#mark)" fill-rule="evenodd"/>
          <path d="\(svgPathData(hairline, height: canvas))" fill="none" stroke="#FFFFFF" stroke-opacity="0.1" stroke-width="3"/>
        </svg>

        """
}

/// The mark alone, in a box exactly its size: 2.5 r wide, 2 r tall, with r = 180.
func markSVG(colour: UInt32, name: String) -> String {
    let r = iconR
    let w = markWidthInR * r
    let h = markHeightInR * r
    let path = markPath(centre: CGPoint(x: r, y: r), r: r)
    return """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(Int(w)) \(Int(h))" width="\(Int(w))" height="\(Int(h))">
          <title>\(Brand.name) mark (\(name))</title>
          <path d="\(svgPathData(path, height: h))" fill="\(hexString(colour))" fill-rule="evenodd"/>
        </svg>

        """
}

/// How the mark is built: its measures in r, and the clear space around it.
func constructionSVG() -> String {
    let r: CGFloat = 100
    let w: CGFloat = 600
    let h: CGFloat = 540
    let c = CGPoint(x: 270, y: 270)  // the circle's centre; the canvas is symmetric top to bottom
    let left = c.x - r
    let right = c.x + 1.5 * r
    let top = c.y - r
    let bottom = c.y + r
    let clear = r / 2
    let guide = hexString(Palette.strongEdge)
    let label = hexString(Palette.edgeInk)
    func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, dashed: Bool = false) -> String {
        "  <line x1=\"\(Int(x1))\" y1=\"\(Int(y1))\" x2=\"\(Int(x2))\" y2=\"\(Int(y2))\" stroke=\"\(guide)\" stroke-width=\"1.5\"\(dashed ? " stroke-dasharray=\"6 6\"" : "")/>"
    }
    func text(_ s: String, _ x: CGFloat, _ y: CGFloat, anchor: String = "middle") -> String {
        "  <text x=\"\(Int(x))\" y=\"\(Int(y))\" fill=\"\(label)\" text-anchor=\"\(anchor)\">\(s)</text>"
    }
    return """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(Int(w)) \(Int(h))" width="\(Int(w))" height="\(Int(h))" font-family="-apple-system, system-ui, 'Helvetica Neue', sans-serif" font-size="17" font-weight="600">
          <title>\(Brand.name) mark construction</title>
          <rect width="\(Int(w))" height="\(Int(h))" fill="\(hexString(Palette.strip))"/>
          <rect x="\(Int(left - clear))" y="\(Int(top - clear))" width="\(Int(2.5 * r + 2 * clear))" height="\(Int(2 * r + 2 * clear))" fill="none" stroke="\(guide)" stroke-width="1" stroke-dasharray="3 5"/>
          <path d="\(svgPathData(markPath(centre: c, r: r), height: h))" fill="\(hexString(Palette.filmBase))" fill-opacity="0.85" fill-rule="evenodd"/>
          <circle cx="\(Int(c.x))" cy="\(Int(c.y))" r="\(Int(r))" fill="none" stroke="\(guide)" stroke-width="1.5"/>
        \(line(left - clear - 30, c.y, right + clear + 30, c.y, dashed: true))
        \(line(c.x, top - clear - 10, c.x, bottom + clear + 10, dashed: true))
        \(line(right, top - clear - 10, right, bottom + clear + 10, dashed: true))
        \(line(left, 95, right, 95))
        \(line(left, 87, left, 103))
        \(line(right, 87, right, 103))
        \(text("2.5 r", (left + right) / 2, 82))
        \(line(right + clear + 30, top, right + clear + 30, bottom))
        \(line(right + clear + 22, top, right + clear + 38, top))
        \(line(right + clear + 22, bottom, right + clear + 38, bottom))
        \(text("2 r", right + clear + 48, c.y - 8, anchor: "start"))
        \(text("r", c.x - r / 2, c.y - 10))
        \(line(c.x, bottom + clear + 25, right, bottom + clear + 25))
        \(line(c.x, bottom + clear + 17, c.x, bottom + clear + 33))
        \(line(right, bottom + clear + 17, right, bottom + clear + 33))
        \(text("1.5 r", (c.x + right) / 2, bottom + clear + 50))
          <circle cx="\(Int(c.x))" cy="\(Int(c.y))" r="4" fill="\(label)"/>
        \(text("clear space r / 2", left - clear, bottom + clear + 105, anchor: "start"))
        </svg>

        """
}

func renderMark(colour: UInt32, height: Int) -> CGImage {
    let r = CGFloat(height) / markHeightInR
    let ctx = makeContext(width: Int(markWidthInR * r), height: height)
    ctx.addPath(markPath(centre: CGPoint(x: r, y: r), r: r))
    ctx.setFillColor(rgb(colour))
    ctx.fillPath(using: .evenOdd)
    return ctx.makeImage()!
}

// MARK: - Lockup

/// Mark and wordmark side by side. The mark is as tall as 1.5 times the wordmark's capitals, the
/// gap between them is r, and the clear space around both is r / 2 (r: the mark's circle radius).
func renderLockup(markColour: UInt32, wordColour: UInt32, r: CGFloat) -> CGImage {
    let capHeightWanted = markHeightInR * r / 1.5
    let probe = systemFont(100, .bold)
    let fontSize = 100 * capHeightWanted / probe.capHeight
    let word = TextLine(Brand.name, font: systemFont(fontSize, .bold), color: wordColour, kern: -fontSize * 0.01)
    let clear = r / 2
    let width = clear + markWidthInR * r + r + word.width + clear
    let height = clear + markHeightInR * r + clear
    let ctx = makeContext(width: Int(width.rounded(.up)), height: Int(height.rounded(.up)))

    let centre = CGPoint(x: clear + r, y: height / 2)
    ctx.addPath(markPath(centre: centre, r: r))
    ctx.setFillColor(rgb(markColour))
    ctx.fillPath(using: .evenOdd)

    word.draw(in: ctx, x: clear + markWidthInR * r + r, baseline: centre.y - word.font.capHeight / 2)
    return ctx.makeImage()!
}

// MARK: - Perforated strip (the film edge)

/// A band of film edge: sprocket holes along its outer side, edge print along its inner side.
func drawFilmEdge(in ctx: CGContext, band: CGRect, outerIsTop: Bool, print: String) {
    ctx.setFillColor(rgb(Palette.strip))
    ctx.fill(band)

    let hole = CGSize(width: 30, height: 22)
    let pitch: CGFloat = 52
    let holeY = outerIsTop ? band.maxY - 16 - hole.height : band.minY + 16
    var x = band.minX + (band.width.truncatingRemainder(dividingBy: pitch) + pitch - hole.width) / 2
    while x + hole.width <= band.maxX {
        let rect = CGRect(x: x, y: holeY, width: hole.width, height: hole.height)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.setFillColor(rgb(Palette.picture))
        ctx.fillPath()
        x += pitch
    }

    let text = edgePrint(print, size: 15)
    let baseline = outerIsTop ? band.minY + 15 : band.maxY - 15 - text.font.capHeight
    text.draw(in: ctx, x: band.midX - text.width / 2, baseline: baseline)

    // The seam where the band meets the picture.
    ctx.setFillColor(rgb(Palette.seam))
    ctx.fill(CGRect(x: band.minX, y: outerIsTop ? band.minY : band.maxY - 1, width: band.width, height: 1))
}

// MARK: - Social preview

func renderSocialPreview() -> CGImage {
    let size = CGSize(width: 1280, height: 640)
    let ctx = makeContext(width: Int(size.width), height: Int(size.height))
    ctx.setFillColor(rgb(Palette.picture))
    ctx.fill(CGRect(origin: .zero, size: size))

    let bandHeight: CGFloat = 80
    drawFilmEdge(
        in: ctx, band: CGRect(x: 0, y: size.height - bandHeight, width: size.width, height: bandHeight),
        outerIsTop: true, print: "\(Brand.name)   ▸ 01   live view · remote · monitoring   ▸ 02   wi-fi and usb-c")
    drawFilmEdge(
        in: ctx, band: CGRect(x: 0, y: 0, width: size.width, height: bandHeight), outerIsTop: false,
        print: "open source · apache-2.0   ▸ 03   native mac app   ▸ 04   macOS 14 and later")

    // The icon, and beside it the wordmark, tagline and a line of edge print, centred on it.
    let iconSize: CGFloat = 288
    ctx.saveGState()
    ctx.translateBy(x: 112, y: size.height / 2 - iconSize / 2)
    ctx.scaleBy(x: iconSize / canvas, y: iconSize / canvas)
    drawIcon(in: ctx, variant: .dark)
    ctx.restoreGState()

    let left: CGFloat = 112 + iconSize + 40
    let word = TextLine(Brand.name, font: systemFont(124, .bold), color: Palette.ink, kern: -1.2)
    let tag = TextLine(Brand.tagline, font: systemFont(34, .regular), color: Palette.inkSecondary)
    let small = edgePrint("for macOS  ▸  wireless monitor and remote", size: 20)
    word.draw(in: ctx, x: left - 4, baseline: 334)
    tag.draw(in: ctx, x: left, baseline: 270)
    small.draw(in: ctx, x: left, baseline: 218)
    return ctx.makeImage()!
}

// MARK: - Colour sheet

struct Swatch {
    let name: String
    let hex: UInt32
    let token: String
}

let swatchRows: [(String, [Swatch])] = [
    (
        "Grounds",
        [
            Swatch(name: "Picture surround", hex: Palette.picture, token: "color.surface.picture"),
            Swatch(name: "Strip", hex: Palette.strip, token: "color.surface.sunken"),
            Swatch(name: "Panel", hex: Palette.panel, token: "color.surface.base"),
            Swatch(name: "Cell", hex: Palette.cell, token: "color.surface.raised"),
            Swatch(name: "Overlay", hex: Palette.overlay, token: "color.surface.overlay"),
        ]
    ),
    (
        "Lines",
        [
            Swatch(name: "Seam", hex: Palette.seam, token: "color.border.separator"),
            Swatch(name: "Edge", hex: Palette.edge, token: "color.border.subtle"),
            Swatch(name: "Strong edge", hex: Palette.strongEdge, token: "color.border.strong"),
        ]
    ),
    (
        "Ink",
        [
            Swatch(name: "Ink", hex: Palette.ink, token: "color.text.primary"),
            Swatch(name: "Secondary ink", hex: Palette.inkSecondary, token: "color.text.secondary"),
            Swatch(name: "Edge ink", hex: Palette.edgeInk, token: "color.text.accent"),
        ]
    ),
    (
        "Film",
        [
            Swatch(name: "Film base", hex: Palette.filmBase, token: "color.bg.brand"),
            Swatch(name: "On film base", hex: Palette.onFilmBase, token: "color.text.on-brand"),
        ]
    ),
    (
        "State",
        [
            Swatch(name: "Tally red", hex: Palette.tally, token: "color.bg.recording"),
            Swatch(name: "Focus green", hex: Palette.focus, token: "color.border.focus-confirmed"),
            Swatch(name: "Warning", hex: Palette.warning, token: "color.text.warning"),
        ]
    ),
    (
        "Scopes",
        [
            Swatch(name: "Trace", hex: Palette.scopeTrace, token: "color.chart.scope-trace"),
            Swatch(name: "Red", hex: Palette.scopeRed, token: "color.chart.scope-red"),
            Swatch(name: "Green", hex: Palette.scopeGreen, token: "color.chart.scope-green"),
            Swatch(name: "Blue", hex: Palette.scopeBlue, token: "color.chart.scope-blue"),
        ]
    ),
]

func renderPalette() -> CGImage {
    let margin: CGFloat = 64
    let swatch = CGSize(width: 240, height: 112)
    let gap: CGFloat = 24
    let rowHeight: CGFloat = 36 + swatch.height + 96
    let header: CGFloat = 150
    let width = margin * 2 + 5 * swatch.width + 4 * gap
    let height = header + CGFloat(swatchRows.count) * rowHeight + margin - 24
    let ctx = makeContext(width: Int(width), height: Int(height))
    ctx.setFillColor(rgb(Palette.panel))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    TextLine("\(Brand.name) colour", font: systemFont(40, .bold), color: Palette.ink)
        .draw(in: ctx, x: margin, baseline: height - margin - 30)
    TextLine(
        "Dark theme. The app is always dark, so the picture is judged against a neutral surround.",
        font: systemFont(19, .regular), color: Palette.inkSecondary
    ).draw(in: ctx, x: margin, baseline: height - margin - 66)

    var top = height - header
    for (title, swatches) in swatchRows {
        edgePrint(title, size: 17).draw(in: ctx, x: margin, baseline: top - 22)
        let swatchTop = top - 36
        for (index, s) in swatches.enumerated() {
            let x = margin + CGFloat(index) * (swatch.width + gap)
            let rect = CGRect(x: x, y: swatchTop - swatch.height, width: swatch.width, height: swatch.height)
            let shape = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.addPath(shape)
            ctx.setFillColor(rgb(s.hex))
            ctx.fillPath()
            ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.setStrokeColor(rgb(Palette.edge))
            ctx.setLineWidth(1)
            ctx.strokePath()

            TextLine(s.name, font: systemFont(19, .semibold), color: Palette.ink)
                .draw(in: ctx, x: x, baseline: rect.minY - 28)
            TextLine(hexString(s.hex), font: NSFont.monospacedSystemFont(ofSize: 17, weight: .regular), color: Palette.inkSecondary)
                .draw(in: ctx, x: x, baseline: rect.minY - 54)
            TextLine(s.token, font: systemFont(15, .regular, condensed: true), color: Palette.inkSecondary)
                .draw(in: ctx, x: x, baseline: rect.minY - 78)
        }
        top -= rowHeight
    }
    return ctx.makeImage()!
}

// MARK: - Write everything

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
func out(_ path: String) -> URL { root.appendingPathComponent(path) }
let stem = Brand.fileStem

// The app icon, through iconutil.
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try writePNG(renderIcon(size: base, variant: iconVariant), to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try writePNG(
        renderIcon(size: base * 2, variant: iconVariant), to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", out("Resources/AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }

// The icon as files, both variants, drawn at each size rather than scaled down.
for px in [16, 32, 64, 128, 256, 512, 1024] {
    try writePNG(renderIcon(size: px, variant: .dark), to: out("brand/icon/\(stem)-icon-\(px).png"))
}
for px in [256, 512, 1024] {
    try writePNG(renderIcon(size: px, variant: .orange), to: out("brand/icon/\(stem)-icon-orange-\(px).png"))
}
try write(iconSVG(), to: out("brand/icon/\(stem)-icon.svg"))

// The mark alone.
let markColours: [(String, UInt32)] = [
    ("film", Palette.filmBase), ("ink", Palette.onFilmBase), ("white", 0xFFFFFF), ("black", 0x000000),
]
for (name, colour) in markColours {
    try write(markSVG(colour: colour, name: name), to: out("brand/mark/\(stem)-mark-\(name).svg"))
    try writePNG(renderMark(colour: colour, height: 720), to: out("brand/mark/\(stem)-mark-\(name).png"))
}
try write(constructionSVG(), to: out("brand/mark/\(stem)-mark-construction.svg"))

// Lockups, sized so r = 100 px.
try writePNG(
    renderLockup(markColour: Palette.filmBase, wordColour: Palette.ink, r: 100),
    to: out("brand/lockup/\(stem)-lockup-on-dark.png"))
try writePNG(
    renderLockup(markColour: Palette.filmBase, wordColour: Palette.onFilmBase, r: 100),
    to: out("brand/lockup/\(stem)-lockup-on-light.png"))

try writePNG(renderPalette(), to: out("brand/palette.png"))
try writePNG(renderSocialPreview(), to: out("brand/social-preview.png"))

print("wrote Resources/AppIcon.icns (\(iconVariant.rawValue) tile) and brand/")
