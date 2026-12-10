import CoreGraphics
import CoreImage
import Foundation
import Testing

@testable import ViewfinderPicture

/// An 8-bit RGB picture, rows top first, for building sources and reading results.
struct Bitmap: Equatable {
    var width: Int
    var height: Int
    var rgba: [UInt8]

    init(width: Int, height: Int, fill: (Int, Int) -> (UInt8, UInt8, UInt8)) {
        self.width = width
        self.height = height
        rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = fill(x, y)
                let i = (y * width + x) * 4
                rgba[i] = c.0
                rgba[i + 1] = c.1
                rgba[i + 2] = c.2
            }
        }
    }

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        let data = image.dataProvider!.data! as Data
        rgba = []
        rgba.reserveCapacity(width * height * 4)
        for y in 0..<height {
            let row = data.subdata(in: (y * image.bytesPerRow)..<(y * image.bytesPerRow + width * 4))
            rgba += [UInt8](row)
        }
    }

    /// Camera codes, unmanaged.
    var image: CIImage {
        CIImage(
            bitmapData: Data(rgba), bytesPerRow: width * 4,
            size: CGSize(width: width, height: height), format: .RGBA8, colorSpace: nil)
    }

    func pixel(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        let i = (y * width + x) * 4
        return (rgba[i], rgba[i + 1], rgba[i + 2])
    }

    /// Pixels in `xs × ys` that differ from `other`.
    func changed(from other: Bitmap, xs: Range<Int>, ys: Range<Int>) -> Int {
        var count = 0
        for y in ys {
            for x in xs where pixel(x, y) != other.pixel(x, y) { count += 1 }
        }
        return count
    }
}

/// One renderer for the suite, on the production context options.
let testRenderer = PictureRenderer()

func render(_ source: Bitmap, _ effects: PictureEffects) -> Bitmap {
    Bitmap(testRenderer.render(source.image, effects: effects)!)
}

func matches(_ a: (UInt8, UInt8, UInt8), _ b: (Double, Double, Double), tolerance: Int = 3) -> Bool {
    func near(_ x: UInt8, _ y: Double) -> Bool { abs(Int(x) - Int((y * 255).rounded())) <= tolerance }
    return near(a.0, b.0) && near(a.1, b.1) && near(a.2, b.2)
}

@Suite("Picture graph")
struct PixelTests {
    @Test func renderKeepsCodes() throws {
        // Codes stay well under the 99 % zebra ramp: nothing paints, every code survives the
        // unmanaged graph and the sRGB tag byte for byte.
        let source = Bitmap(width: 231, height: 8) { x, y in
            (UInt8(x), UInt8((x * 7 + y) % 231), UInt8((x * 13 + 3 * y) % 231))
        }
        var effects = PictureEffects()
        effects.zebra = true
        effects.zebraHighlightIRE = 99
        let image = try #require(testRenderer.render(source.image, effects: effects))
        #expect(image.colorSpace?.name == CGColorSpace.sRGB)
        #expect(Bitmap(image) == source)
    }

    @Test func zebrasOnlyAboveTheLevel() {
        // Strips: 200 (under 95), 250 (over), a red at 252 whose luma is low (max channel is what
        // counts), 140 (mid-tone band 50–60 %), 100 (under the band).
        let strips: [(UInt8, UInt8, UInt8)] = [
            (200, 200, 200), (250, 250, 250), (252, 30, 30), (140, 140, 140), (100, 100, 100),
        ]
        let source = Bitmap(width: 200, height: 60) { x, _ in strips[x / 40] }
        var effects = PictureEffects()
        effects.zebra = true
        effects.zebraHighlightIRE = 95
        let out = render(source, effects)
        func strip(_ i: Int) -> Int { out.changed(from: source, xs: (i * 40 + 2)..<(i * 40 + 38), ys: 0..<60) }
        #expect(strip(0) == 0)
        #expect(strip(1) > 300)
        #expect(strip(2) > 300)
        #expect(strip(3) == 0)
        #expect(strip(4) == 0)
        // Stripes, not a fill: some pixels keep the picture, painted ones are white.
        #expect(strip(1) < 36 * 60)
        var white = false
        for y in 0..<60 { for x in 42..<78 where out.pixel(x, y) == (255, 255, 255) { white = true } }
        #expect(white)

        effects.zebraMidtone = true
        let banded = render(source, effects)
        let mid = banded.changed(from: source, xs: 122..<158, ys: 0..<60)
        #expect(mid > 300)
        #expect(banded.changed(from: source, xs: 162..<198, ys: 0..<60) == 0)
        #expect(banded.changed(from: source, xs: 2..<38, ys: 0..<60) == 0)
        // Amber stripes in the band.
        var amber = false
        for y in 0..<60 { for x in 122..<158 where matches(banded.pixel(x, y), (1, 0.72, 0.2), tolerance: 1) { amber = true } }
        #expect(amber)
    }

    @Test func peakingOnlyNearEdges() {
        // A sharp vertical edge at x = 100 (40 → 200), and a defocused one: a 40 px ramp from 200
        // back down to 40 between x = 240 and 280.
        let source = Bitmap(width: 360, height: 120) { x, _ in
            if x < 100 { return (40, 40, 40) }
            let t = min(1, max(0, Double(x - 240) / 40))
            let v = UInt8(200 - 160 * t)
            return (v, v, v)
        }
        for sensitivity in PeakingSensitivity.allCases {
            var effects = PictureEffects()
            effects.peaking = true
            effects.peakingSensitivity = sensitivity
            effects.peakingColour = .green
            let out = render(source, effects)
            #expect(out.changed(from: source, xs: 96..<104, ys: 10..<110) > 50, "\(sensitivity)")
            #expect(out.changed(from: source, xs: 0..<94, ys: 0..<120) == 0, "\(sensitivity)")
            #expect(out.changed(from: source, xs: 106..<360, ys: 0..<120) == 0, "\(sensitivity)")
            // Never within 6 px of the border.
            #expect(out.changed(from: source, xs: 0..<360, ys: 0..<6) == 0)
            var green = false
            for y in 10..<110 { for x in 96..<104 where out.pixel(x, y) == (74, 220, 132) { green = true } }
            #expect(green, "\(sensitivity)")
        }
    }

    @Test func falseColourBandAtChosenIRE() {
        func patch(_ codes: [UInt8]) -> Bitmap {
            Bitmap(width: codes.count * 20, height: 20) { x, _ in
                let c = codes[x / 20]
                return (c, c, c)
            }
        }
        func centre(_ out: Bitmap, _ i: Int) -> (UInt8, UInt8, UInt8) { out.pixel(i * 20 + 10, 10) }
        var effects = PictureEffects()
        effects.falseColour = true

        // IRE on Rec.709 (monitor percent = code / 255 here): 40 → 18 %MG, 65 → grey gap,
        // 97 → 95 %WC, 5 → NBDL.
        effects.falseColourScale = .ire
        var out = render(patch([102, 166, 247, 13]), effects)
        #expect(matches(centre(out, 0), (123.0 / 255, 207.0 / 255, 87.0 / 255)))
        #expect(matches(centre(out, 1), (166.0 / 255, 166.0 / 255, 166.0 / 255)))
        #expect(matches(centre(out, 2), (220.0 / 255, 51.0 / 255, 33.0 / 255)))
        #expect(matches(centre(out, 3), (29.0 / 255, 2.0 / 255, 221.0 / 255)))

        // Stops (CineStop video bands): 45 → 41–48 green, 65 → 61–70 pink.
        effects.falseColourScale = .stops
        out = render(patch([115, 166]), effects)
        #expect(matches(centre(out, 0), (0.38, 0.63, 0.35)))
        #expect(matches(centre(out, 1), (0.83, 0.53, 0.71)))

        // Scene stops on N-Log: grey, +1 and −2 stops.
        effects.transfer = .nlog
        effects.falseColourScale = .sceneStops
        let nlog = PictureTransfer.nlog
        let codes = [0.18, 0.36, 0.045].map { UInt8((nlog.encode(linear: $0) * 255).rounded()) }
        out = render(patch(codes), effects)
        #expect(matches(centre(out, 0), (127.0 / 255, 127.0 / 255, 127.0 / 255)))
        #expect(matches(centre(out, 1), (221.0 / 255, 174.0 / 255, 180.0 / 255)))
        #expect(matches(centre(out, 2), (39.0 / 255, 76.0 / 255, 0)))

        // Limits paints warnings only: 2 % → 0–4 violet; 50 % shows the picture.
        effects.transfer = .rec709
        effects.falseColourScale = .limits
        let limits = patch([5, 128])
        out = render(limits, effects)
        #expect(matches(centre(out, 0), (0.44, 0.22, 0.76)))
        #expect(centre(out, 1) == (128, 128, 128))
    }

    @Test func broadcastSafeMarksOnlyOutOfRange() {
        func marked(_ patches: [(UInt8, UInt8, UInt8)], rule: BroadcastSafeRule) -> [Bool] {
            let source = Bitmap(width: patches.count * 40, height: 40) { x, _ in patches[x / 40] }
            var effects = PictureEffects()
            effects.broadcastSafe = true
            effects.broadcastSafeRule = rule
            let out = render(source, effects)
            return patches.indices.map { i in
                let changed = out.changed(from: source, xs: (i * 40 + 2)..<(i * 40 + 38), ys: 2..<38)
                if changed > 0 { #expect(changed > 100, "patch \(i) half-marked") }
                return changed > 0
            }
        }
        // 100 % yellow peaks at 139 IRE and 75 % blue dips to −29 IRE; 75 % yellow, grey and a
        // skin tone stay inside −20…120.
        let composite: [(UInt8, UInt8, UInt8)] = [
            (255, 255, 0), (0, 0, 191), (191, 191, 0), (128, 128, 128), (217, 153, 128),
        ]
        #expect(marked(composite, rule: .composite120) == [true, true, false, false, false])
        // −10…110 marks exactly the patches its formula puts outside.
        let tight = composite.map {
            BroadcastSafe.isOutside(
                red: Double($0.0) / 255, green: Double($0.1) / 255, blue: Double($0.2) / 255,
                rule: .composite110)
        }
        #expect(marked(composite, rule: .composite110) == tight)
        // Video levels: 250 and 2 are outside R103 on a narrow-range reading; 128 and 20 inside.
        let levels: [(UInt8, UInt8, UInt8)] = [(250, 250, 250), (128, 128, 128), (2, 2, 2), (20, 20, 20)]
        #expect(marked(levels, rule: .videoLevels) == [true, false, true, false])
    }

    @Test func broadcastSafeMeasuresLogThroughItsLook() {
        let maps = PictureMapCache()
        let plain = maps.broadcastSafeCube(rule: .composite120, measuring: .rec709, hasLUT: false)
        let nlog = maps.broadcastSafeCube(rule: .composite120, measuring: .nlog, hasLUT: false)
        let nlogWithLUT = maps.broadcastSafeCube(rule: .composite120, measuring: .nlog, hasLUT: true)
        #expect(plain != nlog)
        #expect(plain == nlogWithLUT)
        #expect(BroadcastSafe.excess(red: 1, green: 1, blue: 0, rule: .composite120) > 0.18)
        #expect(BroadcastSafe.excess(red: 0.5, green: 0.5, blue: 0.5, rule: .composite120) < 0)
    }

    @Test func lutReplacesThePicture() throws {
        var effects = PictureEffects()
        effects.lut = try #require(CreativeLook.mono.cube(size: 33).packed)
        let source = Bitmap(width: 40, height: 20) { _, _ in (200, 40, 40) }
        let out = render(source, effects)
        let y = 0.2126 * 200 + 0.7152 * 40 + 0.0722 * 40
        let p = out.pixel(20, 10)
        #expect(abs(Int(p.0) - Int(y.rounded())) <= 1 && p.0 == p.1 && p.1 == p.2)
    }
}

@Suite("Geometry")
struct GeometryTests {
    static let halves = Bitmap(width: 64, height: 32) { x, y in
        y < 16 ? (x < 32 ? (200, 0, 0) : (0, 0, 200)) : (x < 32 ? (0, 200, 0) : (90, 90, 90))
    }

    @Test func flipMirrorsPixels() {
        var effects = PictureEffects()
        effects.geometry.flipHorizontal = true
        var out = render(Self.halves, effects)
        #expect(out.width == 64 && out.height == 32)
        #expect(out.pixel(5, 5) == (0, 0, 200))
        #expect(out.pixel(60, 5) == (200, 0, 0))
        // Pixel-exact mirror.
        #expect((0..<64).allSatisfy { out.pixel($0, 20) == Self.halves.pixel(63 - $0, 20) })

        effects.geometry = PictureGeometry(flipVertical: true)
        out = render(Self.halves, effects)
        #expect(out.pixel(5, 5) == (0, 200, 0))
        #expect(out.pixel(5, 28) == (200, 0, 0))
        #expect((0..<32).allSatisfy { out.pixel(10, $0) == Self.halves.pixel(10, 31 - $0) })
    }

    @Test func desqueezeWidensPicture() {
        var effects = PictureEffects()
        effects.geometry.desqueeze = 2
        let out = render(Self.halves, effects)
        #expect(out.width == 128 && out.height == 32)
        #expect(out.pixel(2, 5) == (200, 0, 0))
        #expect(out.pixel(60, 5) == (200, 0, 0))
        #expect(out.pixel(68, 5) == (0, 0, 200))
        #expect(out.pixel(125, 28) == (90, 90, 90))
        // 1.001 and under is off.
        effects.geometry.desqueeze = 1.0005
        #expect(!effects.geometry.desqueezes)
        #expect(!effects.isActive)
    }

    @Test func magnifyFillsWithRect() {
        let quadrants = Bitmap(width: 64, height: 64) { x, y in
            y < 32 ? (x < 32 ? (200, 0, 0) : (0, 200, 0)) : (x < 32 ? (0, 0, 200) : (220, 220, 220))
        }
        var effects = PictureEffects()
        effects.geometry.magnify = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        var out = render(quadrants, effects)
        #expect(out.width == 64 && out.height == 64)
        for (x, y) in [(2, 2), (32, 32), (60, 3), (3, 60), (58, 58)] {
            #expect(out.pixel(x, y) == (200, 0, 0), "\(x),\(y)")
        }
        // Bottom-right quadrant.
        effects.geometry.magnify = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        out = render(quadrants, effects)
        #expect(out.pixel(32, 32) == (220, 220, 220))
        // Flips come first: the rect names the picture as shown.
        effects.geometry = PictureGeometry(flipHorizontal: true, magnify: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        out = render(quadrants, effects)
        #expect(out.pixel(32, 32) == (0, 200, 0))
        // A wide rect fills by height and crops its sides (aspect fill, centred).
        effects.geometry = PictureGeometry(magnify: CGRect(x: 0, y: 0, width: 1, height: 0.5))
        out = render(quadrants, effects)
        #expect(out.pixel(20, 32) == (200, 0, 0) && out.pixel(44, 32) == (0, 200, 0))
    }

    @Test func scopeTapIgnoresGeometry() throws {
        let source = Self.halves.image
        let before = try #require(testRenderer.scopeTap(source))
        var effects = PictureEffects()
        effects.geometry = PictureGeometry(flipHorizontal: true, flipVertical: true, desqueeze: 1.5,
            magnify: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        effects.zebra = true
        _ = testRenderer.render(source, effects: effects)
        let after = try #require(testRenderer.scopeTap(source))
        #expect(before == after)
        // The tap is the source as it is: red top-left, grey bottom-right (BGRA).
        #expect(Array(after.bytes[0..<3]) == [0, 0, 200])
        let last = (after.height - 1) * after.bytesPerRow + (after.width - 1) * 4
        #expect(Array(after.bytes[last..<(last + 3)]) == [90, 90, 90])
    }
}
