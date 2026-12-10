// ViewfinderPicture against OpenCine's recorded output.
//
// These are the parity checks that ran against vendored OpenCine (revision 80247e7, Apache-2.0)
// until it was removed. OpenCine's side of each check is in `OpenCineBaselines/` (see
// BaselineFormat.swift); ours is computed here. Tolerances are the ones the live checks used.
// What changed in freezing them is in docs/picture-parity.md, "Frozen baselines".

import CoreImage
import Foundation
import Testing
import ViewfinderPicture

// MARK: - Helpers

enum Recorded {
    static let signal = Result { try Baseline.load(SignalBaseline.self, Baseline.signalFile) }
    static let luts = Result { try Baseline.load(LUTBaseline.self, Baseline.lutFile) }
    static let picture = Result { try Baseline.load(PictureBaseline.self, Baseline.pictureFile) }
}

/// Relative difference, 0 when both are equal (infinities included) or both are NaN.
func relativeDifference(_ a: Double, _ b: Double) -> Double {
    if a == b || (a.isNaN && b.isNaN) { return 0 }
    if !a.isFinite || !b.isFinite { return .infinity }
    return abs(a - b) / max(1, abs(a), abs(b))
}

func floats(_ data: Data) -> [Float] {
    data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
}

/// Deterministic indices in `0..<count`: a linear congruential walk. The recorder used the same.
func sampleIndices(_ n: Int, below count: Int, seed: UInt64 = 0x9E37_79B9_7F4A_7C15) -> [Int] {
    var state = seed
    return (0..<n).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(count))
    }
}

/// The JPEGs in `Tools/frames`, and their scope taps.
enum Frames {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // ViewfinderPictureTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // package
        .appendingPathComponent("Tools/frames")

    static let jpegs: [Data] = {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".jpg") }.sorted().compactMap {
            try? Data(contentsOf: directory.appendingPathComponent($0))
        }
    }()

    static let taps: [TapBuffer] = {
        let renderer = PictureRenderer()
        return jpegs.compactMap { jpeg in PictureRenderer.sourceImage(jpeg: jpeg).flatMap(renderer.scopeTap) }
    }()
}

/// Renders an image's raw codes (RGBA8, no colour conversion) over `bounds`.
func rawRGBA(_ image: CIImage, bounds: CGRect, context: CIContext) -> [UInt8] {
    let width = Int(bounds.width)
    let height = Int(bounds.height)
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        context.render(
            image, toBitmap: buffer.baseAddress!, rowBytes: width * 4, bounds: bounds, format: .RGBA8,
            colorSpace: nil)
    }
    return bytes
}

/// The three suites below run one test at a time. They are synchronous and CPU-heavy, and run in
/// parallel they hold every Swift concurrency thread, which delays other suites' timers: the PTP-IP
/// timeout test measured 6.7 s for a 0.5 s timeout when they ran alongside it.
@Suite("OpenCine baselines", .serialized) enum OpenCineBaselines {}

// MARK: - Signal

extension OpenCineBaselines {
@Suite("signal, levels, zebras")
struct SignalBaselineTests {
    static func record() throws -> SignalBaseline { try Recorded.signal.get() }

    @Test(arguments: PictureTransfer.allCases)
    func transferCurvesMatch(_ transfer: PictureTransfer) throws {
        let all = try Self.record()
        #expect(all.transfers.count == PictureTransfer.allCases.count)
        let r = try #require(all.transfers.first { $0.transfer == transfer.rawValue })
        #expect(transfer.label == r.label)
        #expect(relativeDifference(transfer.peakLinear, r.peakLinear) <= 1e-12)
        #expect(relativeDifference(transfer.middleGrayEncoded, r.middleGrayEncoded) <= 1e-12)
        #expect(relativeDifference(transfer.middleGrayPaperIRE, r.middleGrayPaperIRE) <= 1e-12)
        let w = transfer.lumaWeights
        #expect([w.red, w.green, w.blue] == r.lumaWeights.values)

        for array in [r.decode, r.stopsEncoded, r.encode, r.stopsLinear] { #expect(array.values.count == 1001) }
        var worstDecode = 0.0
        var worstEncode = 0.0
        var worstStops = 0.0
        for i in 0...1000 {
            let code = Double(i) / 1000
            worstDecode = max(worstDecode, relativeDifference(transfer.decode(encoded: code), r.decode.values[i]))
            worstStops = max(worstStops, relativeDifference(transfer.stops(encoded: code), r.stopsEncoded.values[i]))
            let linear = i == 0 ? 0 : transfer.peakLinear * 1.25 * pow(10, -6 + 6 * Double(i) / 1000)
            worstEncode = max(worstEncode, relativeDifference(transfer.encode(linear: linear), r.encode.values[i]))
            worstStops = max(
                worstStops, relativeDifference(PictureTransfer.stops(linear: linear), r.stopsLinear.values[i]))
        }
        // Out-of-range and non-finite input clamps the same way.
        #expect(r.outOfRangeDecode.values.count == Baseline.outOfRange.count)
        #expect(r.outOfRangeEncode.values.count == Baseline.outOfRange.count)
        for (i, x) in Baseline.outOfRange.enumerated() {
            worstDecode = max(worstDecode, relativeDifference(transfer.decode(encoded: x), r.outOfRangeDecode.values[i]))
            worstEncode = max(worstEncode, relativeDifference(transfer.encode(linear: x), r.outOfRangeEncode.values[i]))
        }
        #expect(worstDecode <= 1e-12, "decode differs by \(worstDecode)")
        #expect(worstEncode <= 1e-12, "encode differs by \(worstEncode)")
        #expect(worstStops <= 1e-12, "stops differ by \(worstStops)")
    }

    @Test func sceneToneMapMatches() throws {
        let maps = try Self.record().toneMaps
        #expect(maps.map(\.sceneWhite) == [1.0, 4.0, 15.9, 184.3])
        for r in maps {
            let ours = SceneToneMap(sceneWhite: r.sceneWhite)
            #expect(ours.whitePoint == r.whitePoint)
            #expect(r.displayCodes.values.count == 1001)
            for i in 0...1000 {
                #expect(ours.displayCode(sceneLinear: r.sceneWhite * Double(i) / 1000) == r.displayCodes.values[i])
            }
        }
    }

    @Test(arguments: PictureTransfer.allCases)
    func levelTablesMatch(_ transfer: PictureTransfer) throws {
        let levels = try Self.record().levels.filter { $0.transfer == transfer.rawValue }
        #expect(levels.map(\.clipByte) == Baseline.clipBytes)
        let bins = (0..<256).map { ($0 * 7919) % 101 }
        for r in levels {
            let clipByte = r.clipByte
            let ours = LevelAxis(transfer: transfer, clipByte: clipByte)
            #expect(!r.table.values.isEmpty)
            #expect(ours.table == r.table.values, "IRE table, clip \(clipByte)")
            #expect(LevelAxis.table(for: transfer, clipByte: clipByte) == r.table.values)
            #expect(ours.middleGrayIRE == r.middleGrayIRE)
            #expect(ours.remapHistogram(bins) == r.remap.values)

            let anchors = LevelAnchors(transfer: transfer, clipByte: clipByte)
            #expect([anchors.black, anchors.mid, anchors.clip, anchors.midLevel] == r.anchors.values)

            for array in [r.plotLevel, r.monitorPercent, r.ire, r.codeForPercent] {
                #expect(array.values.count == Baseline.levelSteps.count)
            }
            var worst = 0.0
            for (k, step) in Baseline.levelSteps.enumerated() {
                let code = Double(step) / 1000
                worst = max(
                    worst,
                    relativeDifference(
                        LevelScale.plotLevel(code, transfer: transfer, clipByte: clipByte), r.plotLevel.values[k]))
                worst = max(
                    worst,
                    relativeDifference(
                        LevelScale.monitorPercent(code, transfer: transfer, clipByte: clipByte),
                        r.monitorPercent.values[k]))
                worst = max(
                    worst, relativeDifference(LevelAxis.ire(code, transfer: transfer, clipByte: clipByte), r.ire.values[k]))
                worst = max(
                    worst,
                    relativeDifference(
                        LevelScale.code(monitorPercent: Double(step) / 10, transfer: transfer, clipByte: clipByte),
                        r.codeForPercent.values[k]))
            }
            #expect(worst <= 1e-12, "levels differ by \(worst) at clip \(clipByte)")
        }
    }

    @Test func clipShelfMatches() throws {
        let r = try Self.record()
        #expect(r.clipShelfBytes.values.count == 256)
        #expect((0...255).map { LevelAnchors.clipShelfByte(clipByte: $0) } == r.clipShelfBytes.values)
        #expect(LevelAnchors.clipShelfCodes == r.clipShelfCodes)
    }

    @Test(arguments: PictureTransfer.allCases)
    func zebraThresholdsMatch(_ transfer: PictureTransfer) throws {
        let all = try Self.record()
        let r = try #require(all.zebra.first { $0.transfer == transfer.rawValue })
        func same(_ a: Double?, _ b: Double, present: Bool) -> Bool {
            switch (a, present) {
            case (nil, false): true
            case let (a?, true): relativeDifference(a, b) <= 1e-12
            default: false
            }
        }
        var k = 0
        for (c, clipByte) in Baseline.clipBytes.enumerated() {
            for highlight in Baseline.zebraHighlights {
                for midtone in Baseline.zebraMidtones {
                    let ours = ZebraCodes(
                        highlightIRE: highlight, midtoneIRE: midtone, transfer: transfer, clipByte: clipByte)
                    let present = r.present.values[k]
                    #expect(
                        same(ours.highlight, r.highlight.values[k], present: present & 1 != 0),
                        "highlight \(highlight) at \(clipByte)")
                    #expect(same(ours.midtoneLower, r.midtoneLower.values[k], present: present & 2 != 0))
                    #expect(same(ours.midtoneUpper, r.midtoneUpper.values[k], present: present & 4 != 0))
                    k += 1
                }
            }
            let off = ZebraCodes(highlightIRE: nil, midtoneIRE: nil, transfer: transfer, clipByte: clipByte)
            #expect(r.offIsNil[c])
            #expect(off.highlight == nil && off.midtoneLower == nil)
        }
        #expect(k == Baseline.clipBytes.count * 44)
        #expect(r.present.values.count == k && r.highlight.values.count == k)
        #expect(ZebraCodes.midtoneHalfWidthIRE == all.midtoneHalfWidthIRE)
    }

    @Test func vectorscopeChromaMatches() throws {
        let r = try Self.record()
        #expect(r.chromaFromBytes.values.count == 2000 && r.chromaFromUnit.values.count == 2000)
        for (k, i) in sampleIndices(1000, below: 1 << 24).enumerated() {
            let red = UInt8(i & 0xFF)
            let green = UInt8((i >> 8) & 0xFF)
            let blue = UInt8(i >> 16)
            let a = VectorscopeChroma.rec709(red: red, green: green, blue: blue)
            #expect(a.cb == r.chromaFromBytes.values[2 * k] && a.cr == r.chromaFromBytes.values[2 * k + 1])
            let b = VectorscopeChroma.rec709(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
            #expect(b.cb == r.chromaFromUnit.values[2 * k] && b.cr == r.chromaFromUnit.values[2 * k + 1])
        }
    }

    @Test func sampleIntervalMatches() throws {
        let r = try Self.record()
        #expect(r.sampleIntervals.values.count == 7)
        #expect((0...6).map { ScopeTap.sampleInterval(activeScopeCount: $0) } == r.sampleIntervals.values)
        #expect(ScopeTap.maxWidth == r.scopeMaxWidth)
        #expect(ScopeTap.pointStride == r.scopePointStride)
        #expect(ScopeTap.denseScopeThreshold == r.scopeDenseThreshold)
    }

    @Test func optionRawValuesRoundTrip() throws {
        let r = try Self.record()
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        func json<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }

        #expect(PeakingColour.allCases.map(\.rawValue) == r.peakingColours.map(\.rawValue))
        for theirs in r.peakingColours {
            let ours = try decoder.decode(PeakingColour.self, from: Data(theirs.json.utf8))
            #expect(ours.rawValue == theirs.rawValue)
            #expect([ours.rgb.0, ours.rgb.1, ours.rgb.2] == theirs.rgb.values)
            #expect(try json(ours) == theirs.json)
        }

        #expect(PeakingSensitivity.allCases.map(\.rawValue) == r.peakingSensitivities.map(\.rawValue))
        for theirs in r.peakingSensitivities {
            let ours = try decoder.decode(PeakingSensitivity.self, from: Data(theirs.json.utf8))
            #expect(Double(ours.ratioThreshold) == theirs.ratioThreshold)
            #expect(Double(ours.noiseGate) == theirs.noiseGate)
            #expect(try json(ours) == theirs.json)
        }

        #expect(FalseColourScale.allCases.map(\.rawValue) == r.falseColourScales.map(\.rawValue))
        for theirs in r.falseColourScales {
            let ours = try decoder.decode(FalseColourScale.self, from: Data(theirs.json.utf8))
            #expect(ours.usesSceneStops == theirs.usesSceneStops)
            #expect(try json(ours) == theirs.json)
        }

        #expect(CreativeLook.allCases.map(\.rawValue) == r.creativeLooks)
        // Transfer raw values agree except HLG (OpenCine "hdr"), a documented rename.
        #expect(r.transferRawValues.count == PictureTransfer.allCases.count - 1)
        for transfer in PictureTransfer.allCases where transfer != .hlg {
            #expect(r.transferRawValues[transfer.rawValue] == transfer.rawValue)
        }

        let white = ZebraColour.highlight
        let amber = ZebraColour.midtone
        #expect([white.red, white.green, white.blue] == r.zebraHighlightPaint.values)
        #expect([amber.red, amber.green, amber.blue] == r.zebraMidtonePaint.values)
    }

    @Test func peakingConstantsMatch() throws {
        let p = try #require(try Self.record().peaking)
        typealias Ours = PeakingDetector
        #expect(Double(Ours.reblurRadius) == p.reblurRadius)
        #expect(Double(Ours.ratioCeiling) == p.ratioCeiling)
        #expect(Double(Ours.ratioScale) == p.ratioScale)
        #expect(Double(Ours.antialiasWidth) == p.antialiasWidth)
        #expect(Double(Ours.underRampOffset) == p.underRampOffset)
        let under = Ours.underColour
        #expect([Double(under.red), Double(under.green), Double(under.blue)] == p.underColour.values)
        #expect(Double(Ours.gateRampFloor) == p.gateRampFloor)
        #expect(Double(Ours.edgeInset) == p.edgeInset)
        #expect(Double(Ours.maskClosingRadius) == p.maskClosingRadius)
        #expect(Double(Ours.displayReferredGradientScale) == p.displayReferredGradientScale)
        // The app's rule: Rec.709 and HLG scale the gate, the logs don't.
        #expect(PictureTransfer.allCases.map { Ours.gateScale(for: $0) } == p.appGateScale.values)
        #expect(PictureTransfer.allCases.map { Ours.gateScale(for: $0) } == p.gateScale.values)
    }
}

}

// MARK: - Looks and cubes

extension OpenCineBaselines {
@Suite("looks and cubes")
struct LUTBaselineTests {
    static func record() throws -> LUTBaseline { try Recorded.luts.get() }

    static func look(_ name: String) -> DisplayLook? {
        switch name {
        case "N-Log": .nLogToRec709
        case "Log3G10": .log3G10ToRec709
        default: nil
        }
    }

    static func offLattice(_ map: (Float, Float, Float) -> (red: Float, green: Float, blue: Float)) -> [Float] {
        sampleIndices(1000, below: 1_000_000).flatMap { i -> [Float] in
            let y = map(Float(i % 100) / 99, Float((i / 100) % 100) / 99, Float(i / 10_000) / 99)
            return [y.red, y.green, y.blue]
        }
    }

    @Test func generatedLooksMatchEntryByEntry() throws {
        let r = try Self.record()
        #expect(r.generated.count == 10)
        for g in r.generated {
            let ours = try #require(Self.look(g.look))
            let rgb = ours.rgb(size: g.size)
            #expect(rgb.count == g.size * g.size * g.size * 3)
            #expect(Digest(rgb) == g.rgb, "\(g.look) \(g.size)³ is not bit-identical")
            let sample = sampleIndices(64, below: rgb.count).map { rgb[$0] }
            #expect(sample == g.sample.values, "\(g.look) \(g.size)³ samples")
            if g.size == 33 { #expect(Digest(ours.cube(size: 33).rgb) == g.rgb) }
        }
        #expect(r.mapped.count == 2)
        for m in r.mapped {
            let ours = try #require(Self.look(m.look))
            let values = Self.offLattice { ours.map(red: $0, green: $1, blue: $2) }
            #expect(Array(values.prefix(30)) == m.first.values, "\(m.look) off-lattice")
            #expect(Digest(values) == m.values, "\(m.look) off-lattice")
        }
    }

    @Test func creativeLooksMatch() throws {
        let r = try Self.record()
        #expect(r.creative.count == CreativeLook.allCases.count * 6)
        for c in r.creative {
            let look = try #require(CreativeLook(rawValue: c.look))
            let cube = look.cube(size: c.size)
            #expect(cube.size == c.cubeSize)
            #expect(Digest(cube.rgb) == c.rgb, "\(c.look) \(c.size)")
        }
    }

    // .cube import: the inputs the live check used.

    static func cubeText(
        size: Int, newline: String = "\n", header: [String] = [],
        value: (Float, Float, Float) -> (Float, Float, Float) = { ($0, $1, $2) }
    ) -> String {
        var lines = header + ["LUT_3D_SIZE \(size)"]
        let d = Float(size - 1)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let v = value(Float(r) / d, Float(g) / d, Float(b) / d)
                    lines.append(String(format: "%.6f %.6f %.6f", v.0, v.1, v.2))
                }
            }
        }
        return lines.joined(separator: newline) + newline
    }

    /// A smooth, non-separable test grade.
    static func grade(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
        (powf(r, 0.8) * 0.9 + 0.1 * g, 0.5 * g + 0.5 * g * g + 0.02 * b, min(1, b * 1.1) * (1 - 0.1 * r))
    }

    static let inputs: [(String, [UInt8])] = {
        var cases: [(String, String)] = [
            ("identity 17", cubeText(size: 17, header: ["# made by a test", "TITLE \"identity\""])),
            ("CRLF 9", cubeText(size: 9, newline: "\r\n")),
            ("graded 33", cubeText(size: 33, value: grade)),
            ("graded 65", cubeText(size: 65, value: grade)),
            ("domain 0…1", cubeText(size: 5, header: ["DOMAIN_MIN 0 0 0", "DOMAIN_MAX 1 1 1"])),
            ("domain 0…2", cubeText(size: 5, header: ["DOMAIN_MIN 0 0 0", "DOMAIN_MAX 2 2 2"])),
            ("slightly over 1", cubeText(size: 3) { _, _, _ in (1.000001, 1.04, -0.04) }),
            ("out of range", cubeText(size: 3) { r, g, b in (r * 1.2, g, b) }),
            ("size 66", cubeText(size: 2).replacingOccurrences(of: "LUT_3D_SIZE 2", with: "LUT_3D_SIZE 66")),
            ("size 1", "LUT_3D_SIZE 1\n0 0 0\n"),
            ("two sizes", "LUT_3D_SIZE 2\n" + cubeText(size: 2)),
            ("short", String(cubeText(size: 4).dropLast(30))),
            ("1D", "LUT_1D_SIZE 4\n0 0 0\n0.33 0.33 0.33\n0.66 0.66 0.66\n1 1 1\n"),
            ("1D keyword before 3D", "LUT_1D_SIZE 2\n" + cubeText(size: 2)),
            ("1D shaper and 3D", "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n" + cubeText(size: 2)),
            ("NaN", cubeText(size: 2).replacingOccurrences(of: "1.000000 1.000000 1.000000", with: "nan nan nan")),
            ("words", "hello world\nthis is not a lut\n"),
            ("empty", ""),
        ]
        // Just over the 16 MiB limit, with a valid cube at the end.
        let padding = String(repeating: "#" + String(repeating: "x", count: 1023) + "\n", count: 16 * 1024)
        cases.append(("over 16 MiB", padding + cubeText(size: 2)))
        var out = cases.map { ($0.0, Array($0.1.utf8)) }
        out.append(("not UTF-8", [0xFF, 0xFE, 0x4C, 0x55, 0x54, 0x00, 0xC3]))
        out.append(("binary", (0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }))
        return out
    }()

    @Test func cubeParsingMatches() throws {
        let r = try Self.record()
        #expect(r.parsed.map(\.name) == Self.inputs.map(\.0))
        var accepted: [String] = []
        for ((name, bytes), theirs) in zip(Self.inputs, r.parsed) {
            let ours = LUTCube.validatedImport(bytes)
            #expect((ours != nil) == theirs.accepted, "\(name): import verdicts differ")
            #expect(LUTCube.validatedImport(Data(bytes)) == ours)
            guard let ours, theirs.accepted else { continue }
            accepted.append(name)
            #expect(ours.size == theirs.size, "\(name)")
            #expect(Digest(ours.rgb) == theirs.rgb, "\(name)")
            // What Core Image is given: ≤ 64³, RGBA Float32, red fastest.
            let cube = ours.colorCube
            #expect(cube.size == theirs.colorCubeSize)
            #expect(Digest(cube.rgbaComponents) == theirs.colorCubeRGBA, "\(name)")
            let packed = try #require(ours.packed)
            #expect(packed.dimension == theirs.colorCubeSize)
            #expect(Digest(floats(packed.rgba)) == theirs.colorCubeRGBA, "\(name) packed")
            #expect(Digest(Self.offLattice { ours.map(red: $0, green: $1, blue: $2) }) == theirs.mapped, "\(name)")
        }
        // Both accepted exactly these; every other input was refused by both.
        #expect(
            accepted == [
                "identity 17", "CRLF 9", "graded 33", "graded 65", "domain 0…1", "slightly over 1",
                "1D keyword before 3D",
            ])
        let sixtyFive = try #require(LUTCube.validatedImport(Self.inputs.first { $0.0 == "graded 65" }!.1))
        #expect(sixtyFive.size == 65)
        #expect(sixtyFive.colorCube.size == 64)
    }

    @Test func cubeParseErrorsMatch() throws {
        let r = try Self.record()
        func ourError(_ text: String) -> String {
            do {
                _ = try LUTCube.parse(text)
                return "ok"
            } catch {
                return switch error {
                case .missingSize: "missingSize"
                case .unsupportedSize(let n): "unsupportedSize(\(n))"
                case .unsupportedDomain: "unsupportedDomain"
                case .sampleCountMismatch(let e, let f): "sampleCountMismatch(\(e), \(f))"
                }
            }
        }
        let texts = Self.inputs.compactMap { name, bytes in String(bytes: bytes, encoding: .utf8).map { (name, $0) } }
        #expect(r.errors.map(\.name) == texts.map(\.0))
        for ((name, text), theirs) in zip(texts, r.errors) {
            #expect(ourError(text) == theirs.error, "\(name)")
        }
    }
}

}

// MARK: - False colour, scopes, picture graph

extension OpenCineBaselines {
@Suite("false colour, scopes, picture graph")
struct PictureBaselineTests {
    static func record() throws -> PictureBaseline { try Recorded.picture.get() }

    @Test(arguments: FalseColourScale.allCases)
    func falseColourOverlayMatches(_ scale: FalseColourScale) throws {
        let cases = try Self.record().falseColour.filter { $0.scale == scale.rawValue }
        #expect(cases.count == PictureTransfer.allCases.count * 2)
        for r in cases {
            let transfer = try #require(PictureTransfer(rawValue: r.transfer))
            let label = "\(scale) \(transfer) \(r.clipByte)"
            let ours = FalseColourMaps(scale: scale, transfer: transfer, clipByte: r.clipByte)
            #expect(ours.paint.dimension == r.paintSize)
            #expect(ours.weight.dimension == r.weightSize)
            let n = r.paintSize
            let indices = sampleIndices(256, below: n * n * n) + (0..<n).map { $0 * (1 + n + n * n) }
            #expect(indices == r.indices.values)
            #expect(r.paintRGBA.values.count == indices.count * 4 && r.weightR.values.count == indices.count)
            // The packed cubes: bit for bit when recorded; the live check allowed 1e-6.
            let paint = floats(ours.paint.rgba)
            let weight = floats(ours.weight.rgba)
            if r.packedMatched {
                #expect(Digest(paint) == r.paint, "\(label): paint cube")
                #expect(Digest(weight) == r.weight, "\(label): weight cube")
            }
            var worstPacked: Float = 0
            for (k, index) in indices.enumerated() {
                for c in 0..<4 {
                    worstPacked = max(worstPacked, abs(paint[index * 4 + c] - r.paintRGBA.values[k * 4 + c]))
                    worstPacked = max(worstPacked, abs(weight[index * 4 + c] - r.weightRGBA.values[k * 4 + c]))
                }
            }
            #expect(worstPacked <= 1e-6, "\(label): packed \(worstPacked)")
            // And the lattice codes through our analytic overlay.
            let lattice = FalseColourLattice(scale: scale, transfer: transfer, clipByte: r.clipByte)
            let d = Double(n - 1)
            var worst = 0.0
            for (k, index) in indices.enumerated() {
                let value = lattice.overlay(
                    red: Double(index % n) / d, green: Double((index / n) % n) / d, blue: Double(index / (n * n)) / d)
                worst = max(worst, abs(Double(Float(value.red)) - Double(r.paintRGB.values[k * 3])))
                worst = max(worst, abs(Double(Float(value.green)) - Double(r.paintRGB.values[k * 3 + 1])))
                worst = max(worst, abs(Double(Float(value.blue)) - Double(r.paintRGB.values[k * 3 + 2])))
                worst = max(worst, abs(Double(Float(value.weight)) - Double(r.weightR.values[k])))
            }
            #expect(worst <= 1e-6, "\(label): overlay \(worst)")
        }
    }

    /// Same-machine golden: Core Image decodes and scales the frames, and another Mac may round
    /// differently.
    @Test func scopeTapMatches() throws {
        let r = try Self.record()
        #expect(Frames.jpegs.count == r.frameCount && r.frameCount >= 40)
        #expect(Frames.taps.count == r.frameCount)
        #expect(r.taps.count == r.frameCount && r.tapInputs.count == r.frameCount)
        for (i, (ours, theirs)) in zip(Frames.taps, r.taps).enumerated() {
            #expect(ours.width == theirs.width && ours.height == theirs.height)
            #expect(ours.bytesPerRow == theirs.width * 4)
            let sample = sampleIndices(512, below: theirs.width * theirs.height).flatMap { p in
                (0..<4).map { ours.bytes[p * 4 + $0] }
            }
            #expect(sample == theirs.sample.values, "tap, frame \(i)")
            // Our tap equalled OpenCine's byte for byte when recorded, so this is the whole check.
            #expect(Digest(ours.bytes) == r.tapInputs[i], "tap, frame \(i)")
        }
    }

    @Test(arguments: PictureTransfer.allCases)
    func scopeSamplingMatchesOnFrames(_ transfer: PictureTransfer) throws {
        let r = try Self.record()
        let look = ScopeTap.vectorscopeLook(for: transfer)
        let recordedLook = try #require(r.looks.first { $0.transfer == transfer.rawValue })
        #expect((look == nil) == (recordedLook.rgb == nil))
        if let look, let rgb = recordedLook.rgb { #expect(Digest(look.rgb) == rgb) }
        let runs = r.sampling.filter { $0.transfer == transfer.rawValue }
        #expect(runs.map(\.clipByte) == [255, 240])
        #expect(Frames.taps.count == r.frameCount)
        var ticks = 0
        var pointsCompared = 0
        for run in runs {
            #expect(run.ticks.count == Frames.taps.count)
            var ours = ScopeBundle.empty
            for (i, (tap, theirs)) in zip(Frames.taps, run.ticks).enumerated() {
                // Vary what is asked for, as the app does when scopes are shown and hidden.
                ours = ScopeTap.sample(
                    tap, transfer: transfer, clipByte: run.clipByte, includePoints: i % 4 != 3,
                    includeVectorPoints: i % 3 != 1, look: look, previous: ours)
                let h = ours.histograms
                let c = ours.histogramCurves
                #expect(Int(ours.revision) == theirs.revision)
                #expect(ours.clipByte == theirs.clipByte)
                #expect(Digest(h.luma + h.red + h.green + h.blue) == theirs.histograms, "histograms, frame \(i)")
                #expect(ours.points.count == theirs.pointCount)
                #expect(Digest(Self.canonical(ours.points)) == theirs.points, "points, frame \(i)")
                #expect(ours.vectorscopePoints.count == theirs.vectorscopePointCount)
                #expect(Digest(Self.canonical(ours.vectorscopePoints)) == theirs.vectorscopePoints, "vector, frame \(i)")
                // Persistence: each tick's curves blend with the last.
                #expect(Digest(c.luma + c.red + c.green + c.blue) == theirs.curves, "curves, frame \(i)")
                ticks += 1
                pointsCompared += ours.points.count + ours.vectorscopePoints.count
            }
        }
        #expect(ticks == Frames.taps.count * 2)
        #expect(pointsCompared > 100_000)
    }

    /// Point fields in the recorder's order, as doubles.
    static func canonical(_ points: [TapPoint]) -> [Double] {
        points.flatMap {
            [Double($0.xRatio), Double($0.yRatio), Double($0.red), Double($0.green), Double($0.blue), Double($0.luma)]
        }
    }

    enum Graph: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case lut, falseColourIRE, falseColourStops, falseColourLimits, zebra, peakingRec709,
            peakingNLog, peakingOverLUT, everythingButPeaking, everything
        var testDescription: String { rawValue }

        var transfer: PictureTransfer { self == .peakingRec709 ? .rec709 : .nlog }
        var lut: Bool { [.lut, .peakingOverLUT, .everythingButPeaking, .everything].contains(self) }
        var falseColour: FalseColourScale? {
            switch self {
            case .falseColourIRE: .ire
            case .falseColourStops: .stops
            case .falseColourLimits, .everythingButPeaking, .everything: .limits
            default: nil
            }
        }
        var zebra: Bool { [.zebra, .everythingButPeaking, .everything].contains(self) }
        var peaking: Bool { [.peakingRec709, .peakingNLog, .peakingOverLUT, .everything].contains(self) }

        /// The settings the recorder gave OpenCine, as ours.
        var effects: PictureEffects {
            var e = PictureEffects()
            e.transfer = transfer
            e.clipByte = 255
            if lut { e.lut = DisplayLook.nLogToRec709.cube(size: 33).packed }
            if let falseColour {
                e.falseColour = true
                e.falseColourScale = falseColour
            }
            if zebra {
                e.zebra = true
                e.zebraHighlight = true
                e.zebraHighlightIRE = 90
                e.zebraMidtone = true
                e.zebraMidtoneIRE = 55
            }
            if peaking {
                e.peaking = true
                e.peakingColour = .red
                e.peakingSensitivity = .medium
            }
            return e
        }
    }

    /// Every 8th frame through the app's crop. Without peaking the oracle was OpenCine's
    /// `applyProduct` as the app called it; with peaking, OpenCine's filter chain. Compared at
    /// 2048 sampled pixels and, for peaking, at up to 512 pixels the strokes changed. Same-machine
    /// golden, like the tap.
    @Test(arguments: Graph.allCases)
    func compositorMatchesOnFrames(_ graph: Graph) throws {
        let renders = try Self.record().renders.filter { $0.graph == graph.rawValue }
        let frames = Array(stride(from: 0, to: Frames.jpegs.count, by: 8))
        #expect(renders.map(\.frame) == frames)
        let renderer = PictureRenderer()
        var worst = 0
        var compared = 0
        for r in renders {
            let source = try #require(PictureRenderer.sourceImage(jpeg: Frames.jpegs[r.frame]))
            let extent = source.extent
            let width = min(extent.width, PictureRenderer.maxWorkingWidth)
            let scale = width / extent.width
            let bounds = CGRect(
                x: extent.minX * scale, y: extent.minY * scale,
                width: (extent.width * scale).rounded(.down), height: (extent.height * scale).rounded(.down))
            #expect(Int(bounds.width) == r.width && Int(bounds.height) == r.height)
            let image = renderer.process(source, effects: graph.effects)
            #expect(image.extent == bounds)
            let bytes = rawRGBA(image, bounds: bounds, context: renderer.context)
            let pixels = sampleIndices(2048, below: r.width * r.height)
            #expect(r.sample.values.count == pixels.count * 3)
            #expect(r.strokes.values.count * 3 == r.strokeRGB.values.count)
            if graph.peaking { #expect(r.strokes.values.count >= 100, "frame \(r.frame) has strokes") }
            for (k, p) in (pixels + r.strokes.values).enumerated() {
                let expected = k < pixels.count ? r.sample.values : r.strokeRGB.values
                let base = (k < pixels.count ? k : k - pixels.count) * 3
                for c in 0..<3 { worst = max(worst, abs(Int(bytes[p * 4 + c]) - Int(expected[base + c]))) }
                compared += 1
            }
        }
        #expect(compared >= frames.count * 2048)
        #expect(worst <= 1, "\(graph.rawValue): max channel difference \(worst)")
    }
}
}
