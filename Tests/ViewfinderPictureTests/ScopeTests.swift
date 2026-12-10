import CoreGraphics
import Foundation
import Testing

@testable import ViewfinderPicture

/// A BGRA buffer of `width × height` from a fill (red, green, blue).
func bgra(width: Int, height: Int, fill: (Int, Int) -> (UInt8, UInt8, UInt8)) -> TapBuffer {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let c = fill(x, y)
            let i = (y * width + x) * 4
            bytes[i] = c.2
            bytes[i + 1] = c.1
            bytes[i + 2] = c.0
        }
    }
    return TapBuffer(bytes: bytes, width: width, height: height, bytesPerRow: width * 4)
}

@Suite("Scope sampler")
struct ScopeTests {
    @Test func walksEverySecondPixel() {
        let tap = bgra(width: 10, height: 4) { _, _ in (30, 20, 10) }
        let bundle = ScopeTap.sample(
            tap, transfer: .rec709, clipByte: 255, includePoints: true, includeVectorPoints: false,
            look: nil, previous: .empty)
        #expect(bundle.histograms.red[30] == 10)
        #expect(bundle.histograms.green[20] == 10)
        #expect(bundle.histograms.blue[10] == 10)
        // BT.709 luma 21.4 rounds to 21.
        #expect(bundle.histograms.luma[21] == 10)
        #expect(bundle.points.count == 10)
        #expect(bundle.points.map(\.xRatio).prefix(5) == [0, 0.2, 0.4, 0.6, 0.8])
        #expect(Set(bundle.points.map(\.yRatio)) == [0, 0.5])
        #expect(bundle.vectorscopePoints.isEmpty)
        #expect(bundle.revision == 1)
        #expect(bundle.transfer == .rec709 && bundle.clipByte == 255)
    }

    @Test func lumaUsesTheTransfersWeights() {
        let tap = bgra(width: 2, height: 2) { _, _ in (30, 20, 10) }
        let nlog = ScopeTap.sample(
            tap, transfer: .nlog, clipByte: 255, includePoints: false, includeVectorPoints: false,
            look: nil, previous: .empty)
        // BT.2020: 22.03 → 22.
        #expect(nlog.histograms.luma[22] == 1)
        let white = bgra(width: 2, height: 2) { _, _ in (255, 255, 255) }
        for transfer in PictureTransfer.allCases {
            let bundle = ScopeTap.sample(
                white, transfer: transfer, clipByte: 255, includePoints: false,
                includeVectorPoints: false, look: nil, previous: .empty)
            #expect(bundle.histograms.luma[255] == 1, "\(transfer)")
        }
    }

    @Test func vectorscopeReadsThroughTheLook() throws {
        let grey = UInt8((PictureTransfer.nlog.middleGrayEncoded * 255).rounded())
        let tap = bgra(width: 4, height: 4) { _, _ in (grey, grey, grey) }
        let look = try #require(ScopeTap.vectorscopeLook(for: .nlog))
        let bundle = ScopeTap.sample(
            tap, transfer: .nlog, clipByte: 255, includePoints: false, includeVectorPoints: true,
            look: look, previous: .empty)
        // Waveform points not asked for; vectorscope points are N-Log grey shown as Rec.709 grey.
        #expect(bundle.points.isEmpty)
        #expect(bundle.vectorscopePoints.count == 4)
        let p = bundle.vectorscopePoints[0]
        #expect(abs(Int(p.red) - 107) <= 1 && p.red == p.green && p.green == p.blue)
        #expect(ScopeTap.vectorscopeLook(for: .rec709) == nil)
        #expect(ScopeTap.vectorscopeLook(for: .hlg) == nil)
        #expect(ScopeTap.vectorscopeLook(for: .log3G10)?.size == 33)
        let chroma = VectorscopeChroma.rec709(red: UInt8(255), green: 0, blue: 0)
        #expect(abs(chroma.cr - 0.5) < 1e-9)
    }

    @Test func histogramCurvesPersistAcrossSamples() {
        let tap = bgra(width: 20, height: 20) { x, _ in x < 10 ? (0, 0, 0) : (255, 255, 255) }
        let first = ScopeTap.sample(
            tap, transfer: .rec709, clipByte: 255, includePoints: false, includeVectorPoints: false,
            look: nil, previous: .empty)
        // 50 black, 50 white samples; 0.65 of each, box-blurred over 3 bins at each end.
        #expect(abs(first.histogramCurves.luma[0] - 0.65 * 50 / 3) < 1e-4)
        #expect(abs(first.histogramCurves.luma[255] - 0.65 * 50 / 3) < 1e-4)
        #expect(first.histogramCurves.luma[128] == 0)
        let second = ScopeTap.sample(
            tap, transfer: .rec709, clipByte: 255, includePoints: false, includeVectorPoints: false,
            look: nil, previous: first)
        #expect(second.revision == 2)
        #expect(second.histogramCurves.luma[0] > first.histogramCurves.luma[0])
        // Starting over forgets the history.
        let fresh = ScopeTap.sample(
            tap, transfer: .rec709, clipByte: 255, includePoints: false, includeVectorPoints: false,
            look: nil, previous: .empty)
        #expect(fresh == first)
    }

    @Test func tapSizeFollowsTheSource() {
        #expect(ScopeTap.tapSize(for: CGRect(x: 0, y: 0, width: 1024, height: 576)) == (200, 113))
        #expect(ScopeTap.tapSize(for: CGRect(x: 0, y: 0, width: 150, height: 100)) == (150, 100))
        #expect(ScopeTap.tapSize(for: CGRect(x: 0, y: 0, width: 3840, height: 2160)) == (200, 113))
    }

    @Test func tapRendersTheSourceCodes() throws {
        let source = Bitmap(width: 400, height: 200) { x, _ in x < 200 ? (10, 120, 250) : (250, 5, 60) }
        let tap = try #require(testRenderer.scopeTap(source.image))
        #expect(tap.width == 200 && tap.height == 100)
        // BGRA, codes unchanged.
        #expect(Array(tap.bytes[(50 * tap.bytesPerRow + 20 * 4)..<(50 * tap.bytesPerRow + 20 * 4 + 3)]) == [250, 120, 10])
        #expect(Array(tap.bytes[(50 * tap.bytesPerRow + 180 * 4)..<(50 * tap.bytesPerRow + 180 * 4 + 3)]) == [60, 5, 250])
    }
}
