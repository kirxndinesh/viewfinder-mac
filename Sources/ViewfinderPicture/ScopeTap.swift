import CoreGraphics
import Foundation

// Scope sampling: one walk over a small BGRA tap of the camera signal gives the histograms, the
// waveform/parade points and the vectorscope points. Adapted from OpenCine's `ScopeSampling.swift`
// and `VectorscopeRaster.swift` (`ScopeChroma`) (Apache-2.0) at revision
// 80247e711f82520f64fb2d35420eba78ca353268, without the traffic lights and trails the app never
// drew. See docs/picture-parity.md §4.

/// One sampled pixel.
public struct TapPoint: Equatable, Sendable {
    /// x / tap width, 0 at the left.
    public var xRatio: Double
    /// y / tap height, 0 at the top.
    public var yRatio: Double
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8
    public var luma: UInt8

    public init(xRatio: Double, yRatio: Double, red: UInt8, green: UInt8, blue: UInt8, luma: UInt8) {
        self.xRatio = xRatio
        self.yRatio = yRatio
        self.red = red
        self.green = green
        self.blue = blue
        self.luma = luma
    }
}

/// 256-bin counts of the walked pixels' native codes.
public struct TapHistograms: Equatable, Sendable {
    public var luma: [Int]
    public var red: [Int]
    public var green: [Int]
    public var blue: [Int]

    public init(luma: [Int], red: [Int], green: [Int], blue: [Int]) {
        self.luma = luma
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let empty = TapHistograms(
        luma: Array(repeating: 0, count: 256), red: Array(repeating: 0, count: 256),
        green: Array(repeating: 0, count: 256), blue: Array(repeating: 0, count: 256))
}

/// Ready-to-draw histogram curves on the waveform axis: remapped, blended with the previous curves,
/// box-blurred.
public struct HistogramCurves: Equatable, Sendable {
    public var luma: [Float]
    public var red: [Float]
    public var green: [Float]
    public var blue: [Float]

    public init(luma: [Float], red: [Float], green: [Float], blue: [Float]) {
        self.luma = luma
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let empty = HistogramCurves(
        luma: Array(repeating: 0, count: 256), red: Array(repeating: 0, count: 256),
        green: Array(repeating: 0, count: 256), blue: Array(repeating: 0, count: 256))
}

/// One scope sample, published to the views as a single value.
public struct ScopeBundle: Equatable, Sendable {
    /// Goes up by one per sample, for cheap redraw checks.
    public var revision: UInt64 = 0
    public var histograms = TapHistograms.empty
    /// Waveform and parade points; empty unless asked for.
    public var points: [TapPoint] = []
    /// The same points through the source's display look, for the vectorscope; empty unless asked.
    public var vectorscopePoints: [TapPoint] = []
    public var histogramCurves = HistogramCurves.empty
    /// The transfer and ceiling these samples were measured with; the views place points on them.
    public var transfer: PictureTransfer = .rec709
    public var clipByte = 255

    public init(
        revision: UInt64 = 0, histograms: TapHistograms = .empty, points: [TapPoint] = [],
        vectorscopePoints: [TapPoint] = [], histogramCurves: HistogramCurves = .empty,
        transfer: PictureTransfer = .rec709, clipByte: Int = 255
    ) {
        self.revision = revision
        self.histograms = histograms
        self.points = points
        self.vectorscopePoints = vectorscopePoints
        self.histogramCurves = histogramCurves
        self.transfer = transfer
        self.clipByte = clipByte
    }

    public static let empty = ScopeBundle()
}

/// A rendered scope tap: BGRA, rows top first.
public struct TapBuffer: Equatable, Sendable {
    public var bytes: [UInt8]
    public var width: Int
    public var height: Int
    public var bytesPerRow: Int

    public init(bytes: [UInt8], width: Int, height: Int, bytesPerRow: Int) {
        self.bytes = bytes
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
    }
}

public enum ScopeTap {
    /// The tap is at most this wide.
    public static let maxWidth = 200
    /// Every second pixel of every second row is walked.
    public static let pointStride = 2
    /// One or two scopes follow a 25 fps picture.
    public static let baseInterval: TimeInterval = 1.0 / 25.0
    /// Three or four scopes share one tap: slower, not faster.
    public static let denseInterval: TimeInterval = 1.0 / 10.0
    public static let denseScopeThreshold = 2

    /// Seconds between scope samples for the number of scopes shown.
    public static func sampleInterval(activeScopeCount: Int) -> TimeInterval {
        activeScopeCount > denseScopeThreshold ? denseInterval : baseInterval
    }

    /// Tap size for a source: `min(200, width)` wide, height to the source's aspect.
    public static func tapSize(for extent: CGRect) -> (width: Int, height: Int) {
        let width = max(1, min(maxWidth, Int(extent.width)))
        let height = max(1, Int((Double(width) * extent.height / extent.width).rounded()))
        return (width, height)
    }

    /// The generated display look a transfer's vectorscope reads through (33³), or nil.
    public static func vectorscopeLook(for transfer: PictureTransfer) -> LUTCube? {
        switch transfer {
        case .rec709, .hlg: nil
        case .nlog: nLogLook
        case .log3G10: log3G10Look
        }
    }

    private static let nLogLook = DisplayLook.nLogToRec709.cube(size: 33)
    private static let log3G10Look = DisplayLook.log3G10ToRec709.cube(size: 33)

    /// The one walk over a BGRA buffer: native histograms of every walked pixel and, when asked,
    /// its points. Luma is rounded from the transfer's weights.
    public static func walk(
        bytes: [UInt8], width: Int, height: Int, bytesPerRow: Int, transfer: PictureTransfer,
        includePoints: Bool
    ) -> (histograms: TapHistograms, points: [TapPoint]) {
        var histY = [Int](repeating: 0, count: 256)
        var histR = [Int](repeating: 0, count: 256)
        var histG = [Int](repeating: 0, count: 256)
        var histB = [Int](repeating: 0, count: 256)
        var points = [TapPoint]()
        if includePoints {
            let columns = (width + pointStride - 1) / pointStride
            let rows = (height + pointStride - 1) / pointStride
            points.reserveCapacity(max(0, columns * rows))
        }
        let widthDivisor = Double(max(width, 1))
        let heightDivisor = Double(max(height, 1))
        let w = transfer.lumaWeights
        var y = 0
        while y < height {
            let rowStart = y * bytesPerRow
            var x = 0
            while x < width {
                let i = rowStart + x * 4
                guard i + 2 < bytes.count else { break }
                let b = bytes[i]
                let g = bytes[i + 1]
                let r = bytes[i + 2]
                // Rounded, not floored, so pure white lands in the top bin.
                let lumaValue = w.red * Double(r) + w.green * Double(g) + w.blue * Double(b)
                let luma = UInt8(min(255, max(0, lumaValue.rounded())))
                histY[Int(luma)] += 1
                histR[Int(r)] += 1
                histG[Int(g)] += 1
                histB[Int(b)] += 1
                if includePoints {
                    points.append(
                        TapPoint(
                            xRatio: Double(x) / widthDivisor, yRatio: Double(y) / heightDivisor,
                            red: r, green: g, blue: b, luma: luma))
                }
                x += pointStride
            }
            y += pointStride
        }
        return (TapHistograms(luma: histY, red: histR, green: histG, blue: histB), points)
    }

    /// One scope sample from a BGRA tap, built against the previous sample (histogram blend,
    /// revision). `look` is the source's display look for the vectorscope, never the operator LUT.
    public static func sample(
        bytes: [UInt8], width: Int, height: Int, bytesPerRow: Int, transfer: PictureTransfer,
        clipByte: Int, includePoints: Bool, includeVectorPoints: Bool, look: LUTCube?,
        previous: ScopeBundle
    ) -> ScopeBundle {
        let walked = walk(
            bytes: bytes, width: width, height: height, bytesPerRow: bytesPerRow,
            transfer: transfer, includePoints: includePoints || includeVectorPoints)
        let axis = LevelAxis(
            table: LevelAxis.table(for: transfer, clipByte: clipByte),
            middleGrayIRE: transfer.middleGrayPaperIRE)
        return ScopeBundle(
            revision: previous.revision &+ 1,
            histograms: walked.histograms,
            points: includePoints ? walked.points : [],
            vectorscopePoints: includeVectorPoints ? vectorscopePoints(walked.points, look: look) : [],
            histogramCurves: histogramCurves(
                walked.histograms, previous: previous.histogramCurves, axis: axis),
            transfer: transfer, clipByte: clipByte)
    }

    public static func sample(
        _ tap: TapBuffer, transfer: PictureTransfer, clipByte: Int, includePoints: Bool,
        includeVectorPoints: Bool, look: LUTCube?, previous: ScopeBundle
    ) -> ScopeBundle {
        sample(
            bytes: tap.bytes, width: tap.width, height: tap.height, bytesPerRow: tap.bytesPerRow,
            transfer: transfer, clipByte: clipByte, includePoints: includePoints,
            includeVectorPoints: includeVectorPoints, look: look, previous: previous)
    }

    /// Points through the display look (trilinear, Float), luma from BT.709 weights. No look
    /// leaves the codes as they are.
    public static func vectorscopePoints(_ points: [TapPoint], look: LUTCube?) -> [TapPoint] {
        guard let look else { return points }
        return points.map { point in
            let mapped = look.map(
                red: Float(point.red) / 255, green: Float(point.green) / 255,
                blue: Float(point.blue) / 255)
            let red = Double(mapped.red)
            let green = Double(mapped.green)
            let blue = Double(mapped.blue)
            let luma = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            return TapPoint(
                xRatio: point.xRatio, yRatio: point.yRatio, red: displayByte(red),
                green: displayByte(green), blue: displayByte(blue), luma: displayByte(luma))
        }
    }

    private static func displayByte(_ value: Double) -> UInt8 {
        UInt8(min(255, max(0, (value * 255).rounded())))
    }

    /// Histogram curves: remap onto the level axis, blend 0.65 new + 0.35 previous curve, box blur
    /// radius 2.
    public static func histogramCurves(
        _ counts: TapHistograms, previous: HistogramCurves, axis: LevelAxis
    ) -> HistogramCurves {
        HistogramCurves(
            luma: curve(counts.luma, previous: previous.luma, axis: axis),
            red: curve(counts.red, previous: previous.red, axis: axis),
            green: curve(counts.green, previous: previous.green, axis: axis),
            blue: curve(counts.blue, previous: previous.blue, axis: axis))
    }

    static func curve(_ native: [Int], previous: [Float], axis: LevelAxis) -> [Float] {
        let remapped = axis.remapHistogram(native)
        var blended = [Float](repeating: 0, count: 256)
        let hasPrevious = previous.count == 256
        for i in 0..<256 {
            let current = Float(remapped[i])
            blended[i] = hasPrevious ? 0.65 * current + 0.35 * previous[i] : current
        }
        return boxBlur(blended, radius: 2)
    }

    static func boxBlur(_ values: [Float], radius: Int) -> [Float] {
        guard radius > 0, values.count > 1 else { return values }
        var out = [Float](repeating: 0, count: values.count)
        for i in 0..<values.count {
            let lo = max(0, i - radius)
            let hi = min(values.count - 1, i + radius)
            var sum: Float = 0
            for j in lo...hi { sum += values[j] }
            out[i] = sum / Float(hi - lo + 1)
        }
        return out
    }
}

/// Vectorscope placement.
public enum VectorscopeChroma {
    /// BT.709 Cb and Cr (each ±0.5 at full saturation) of an R′G′B′ in 0…1.
    public static func rec709(red: Double, green: Double, blue: Double) -> (cb: Double, cr: Double) {
        let y = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return ((blue - y) / 1.8556, (red - y) / 1.5748)
    }

    public static func rec709(red: UInt8, green: UInt8, blue: UInt8) -> (cb: Double, cr: Double) {
        rec709(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }
}
