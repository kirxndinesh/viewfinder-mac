import Foundation
import Testing

@testable import ViewfinderPicture

/// An identity `.cube` of `size`, red fastest.
func identityCubeText(size: Int, header: String = "", newline: String = "\n") -> String {
    var lines = [header, "LUT_3D_SIZE \(size)"].filter { !$0.isEmpty }
    let d = Double(size - 1)
    for b in 0..<size {
        for g in 0..<size {
            for r in 0..<size {
                lines.append(
                    String(format: "%.5f %.5f %.5f", Double(r) / d, Double(g) / d, Double(b) / d))
            }
        }
    }
    return lines.joined(separator: newline) + newline
}

@Suite("Cube LUTs")
struct LUTTests {
    @Test func parsesASmallCube() throws {
        let text = """
            # comment
            TITLE "two"
            LUT_3D_SIZE 2
            DOMAIN_MIN 0 0 0
            DOMAIN_MAX 1 1 1
            0 0 0
            1 0 0
            0 1 0
            1 1 0
            0 0 1
            1 0 1
            0 1 1
            1 1 1
            """
        let cube = try LUTCube.parse(text)
        #expect(cube.size == 2)
        let mid = cube.map(red: 0.25, green: 0.5, blue: 0.75)
        #expect(abs(mid.red - 0.25) < 1e-6 && abs(mid.green - 0.5) < 1e-6 && abs(mid.blue - 0.75) < 1e-6)
        // Red-fastest RGBA, alpha 1.
        let rgba = cube.rgbaComponents
        #expect(rgba.count == 8 * 4)
        #expect(Array(rgba[4..<8]) == [1, 0, 0, 1])
        #expect(Array(rgba[8..<12]) == [0, 1, 0, 1])
        #expect(cube.packed?.dimension == 2)
        #expect(cube.packed?.rgba.count == 8 * 16)
    }

    @Test func readsCRLFFiles() throws {
        let cube = try #require(LUTCube.validatedImport(Data(identityCubeText(size: 3, newline: "\r\n").utf8)))
        #expect(cube.size == 3)
    }

    @Test func imports65AndResamplesTo64() throws {
        let data = Data(identityCubeText(size: 65).utf8)
        #expect(data.count < LUTCube.maximumImportBytes)
        let cube = try #require(LUTCube.validatedImport(data))
        #expect(cube.size == 65)
        let colorCube = cube.colorCube
        #expect(colorCube.size == 64)
        // An identity stays an identity through the resample.
        let worst = zip(colorCube.rgb, DisplayIdentity.rgb(size: 64)).map { abs($0 - $1) }.max() ?? 1
        #expect(worst < 2e-5)
        let packed = try #require(cube.packed)
        #expect(packed.dimension == 64)
        #expect(packed.rgba.count == 64 * 64 * 64 * 16)
    }

    @Test func rejectsWhatIsNotA3DCube() {
        func rejected(_ text: String) -> Bool { LUTCube.validatedImport(Data(text.utf8)) == nil }
        // 1D LUT: no 3D size.
        #expect(rejected("LUT_1D_SIZE 4\n0 0 0\n0.3 0.3 0.3\n0.6 0.6 0.6\n1 1 1\n"))
        // 1D shaper plus 3D: the sample count is wrong.
        #expect(rejected("LUT_1D_SIZE 2\nLUT_3D_SIZE 2\n0 0 0\n1 1 1\n" + identityCubeText(size: 2).split(separator: "\n").dropFirst().joined(separator: "\n")))
        // Garbage text and garbage bytes.
        #expect(rejected("hello, this is not a LUT\n"))
        #expect(LUTCube.validatedImport([0xFF, 0xFE, 0x00, 0x81, 0x92]) == nil)
        #expect(LUTCube.validatedImport(Data()) == nil)
        // Two sizes, a size out of range, a short table.
        #expect(rejected("LUT_3D_SIZE 2\n" + identityCubeText(size: 2)))
        #expect(rejected(identityCubeText(size: 2).replacingOccurrences(of: "LUT_3D_SIZE 2", with: "LUT_3D_SIZE 66")))
        #expect(rejected(identityCubeText(size: 3).components(separatedBy: "\n").dropLast(3).joined(separator: "\n")))
        // Samples outside −0.05…1.05, non-finite samples, a non-default domain.
        #expect(rejected(identityCubeText(size: 2).replacingOccurrences(of: "1.00000 1.00000 1.00000", with: "1.20000 1 1")))
        #expect(rejected(identityCubeText(size: 2).replacingOccurrences(of: "0.00000 0.00000 0.00000", with: "-nan 0 0")))
        #expect(rejected(identityCubeText(size: 2).replacingOccurrences(of: "0.00000 0.00000 0.00000", with: "+inf 0 0")))
        #expect(rejected(identityCubeText(size: 2, header: "DOMAIN_MIN -1 -1 -1")))
        // Over 16 MiB.
        #expect(LUTCube.validatedImport(Data(count: LUTCube.maximumImportBytes + 1)) == nil)
    }

    @Test func parseErrorsSayWhy() {
        #expect(throws: LUTCubeError.missingSize) { try LUTCube.parse("0 0 0\n") }
        #expect(throws: LUTCubeError.unsupportedSize(1)) { try LUTCube.parse("LUT_3D_SIZE 1\n") }
        #expect(throws: LUTCubeError.unsupportedDomain) { try LUTCube.parse("DOMAIN_MAX 2 2 2\n") }
        #expect(throws: LUTCubeError.sampleCountMismatch(expected: 24, found: 3)) {
            try LUTCube.parse("LUT_3D_SIZE 2\n0 0 0\n")
        }
    }
}

/// The identity lattice, red fastest.
enum DisplayIdentity {
    static func rgb(size: Int) -> [Float] {
        let d = Float(size - 1)
        var out: [Float] = []
        for b in 0..<size { for g in 0..<size { for r in 0..<size { out += [Float(r) / d, Float(g) / d, Float(b) / d] } } }
        return out
    }
}

@Suite("Generated looks")
struct LookTests {
    @Test func logLooksPlaceGreyAtDisplayGrey() {
        // Both looks put 18 % grey at display code 0.42 (0.42^2.4 display linear) and stay neutral.
        let nlogGrey = Float(PictureTransfer.nlog.middleGrayEncoded)
        let n = DisplayLook.nLogToRec709.map(red: nlogGrey, green: nlogGrey, blue: nlogGrey)
        #expect(abs(n.red - 0.42) < 1e-4 && abs(n.green - 0.42) < 1e-4 && abs(n.blue - 0.42) < 1e-4)
        let redGrey = Float(PictureTransfer.log3G10.middleGrayEncoded)
        let r = DisplayLook.log3G10ToRec709.map(red: redGrey, green: redGrey, blue: redGrey)
        #expect(abs(r.red - 0.42) < 1e-3 && abs(r.green - 0.42) < 1e-3 && abs(r.blue - 0.42) < 1e-3)
        // Scene white (code 1.0) reaches display white; black stays black.
        let white = DisplayLook.nLogToRec709.map(red: 1, green: 1, blue: 1)
        #expect(white.green > 0.999)
        #expect(DisplayLook.nLogToRec709.map(red: 0, green: 0, blue: 0).green == 0)
    }

    @Test func cubesAreRedFastest() {
        let cube = DisplayLook.nLogToRec709.cube(size: 5)
        #expect(cube.size == 5 && cube.rgb.count == 125 * 3)
        let point = DisplayLook.nLogToRec709.map(red: 0.25, green: 0.5, blue: 0.75)
        let index = (1 + 2 * 5 + 3 * 25) * 3
        #expect(cube.rgb[index] == point.red && cube.rgb[index + 1] == point.green && cube.rgb[index + 2] == point.blue)
    }

    @Test func creativeLooks() {
        let mono = CreativeLook.mono.map(red: 1, green: 0, blue: 0)
        #expect(mono.0 == 0.2126 && mono.1 == 0.2126 && mono.2 == 0.2126)
        #expect(CreativeLook.contrast.map(red: 0.5, green: 0, blue: 1) == (0.5, 0, 1))
        #expect(CreativeLook.warm.cube(size: 33).size == 33)
        #expect(CreativeLook.cool.cube(size: 100).size == 64)
        #expect(CreativeLook(rawValue: "Warm") == .warm)
    }
}
