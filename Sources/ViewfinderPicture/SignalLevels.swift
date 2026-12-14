import Foundation

// Where a code sits on the scopes and on the assists' monitor-percent axis. Adapted from OpenCine's
// `ScopeMath.swift` (`ScopeAnchors`, `ScopeDisplayScale`) and `WaveformIre.swift` (Apache-2.0) at
// revision 80247e711f82520f64fb2d35420eba78ca353268. See docs/picture-parity.md §2.

/// Per-transfer anchors on the curve-fraction axis (`byte / 255`).
public struct LevelAnchors: Equatable, Sendable {
    /// Clipped detail sits on a shelf a few codes under the ceiling; every clip tool keys it.
    public static let clipShelfCodes = 7

    /// `encode(0)`: N-Log ≈ 0.1244, the others 0.
    public let black: Double
    /// `encode(0.18)`.
    public let mid: Double
    /// The live clip ceiling, `clipByte / 255`. The app passes 255, so 1.0.
    public let clip: Double
    /// Plot level of 18 % grey, pinned at its paper IRE between the 0.05 and 0.95 lines.
    public let midLevel: Double

    public init(transfer: PictureTransfer, clipByte: Int) {
        black = transfer.encode(linear: 0)
        mid = transfer.encode(linear: 0.18)
        clip = Double(clipByte) / 255.0
        midLevel =
            LevelScale.crushLevel
            + mid * 100 / 100.0 * (LevelScale.clipLevel - LevelScale.crushLevel)
    }

    /// First byte of the clip shelf (never below 1).
    public static func clipShelfByte(clipByte: Int) -> Int {
        max(1, clipByte - clipShelfCodes)
    }
}

/// The monitor axis with margins: 0 IRE on the 0.05 line, 100 IRE (the live ceiling) on the 0.95
/// line, 18 % grey at its paper IRE. False colour and the zebras read percentages on it.
public enum LevelScale {
    public static let crushLevel = 0.05
    public static let clipLevel = 0.95

    /// Plot level (0…1) of a normalised code.
    public static func plotLevel(_ code: Double, anchors a: LevelAnchors) -> Double {
        let v = min(1, max(0, code))
        if v < a.black {
            return a.black <= 0 ? crushLevel : v / a.black * crushLevel
        }
        if a.clip <= a.mid || a.mid <= a.black {
            if v <= a.clip {
                return crushLevel
                    + (v - a.black) / max(a.clip - a.black, 1e-9) * (clipLevel - crushLevel)
            }
            return overshoot(v, clip: a.clip)
        }
        if v <= a.mid {
            return crushLevel + (v - a.black) / (a.mid - a.black) * (a.midLevel - crushLevel)
        }
        if v <= a.clip {
            return a.midLevel + (v - a.mid) / (a.clip - a.mid) * (clipLevel - a.midLevel)
        }
        return overshoot(v, clip: a.clip)
    }

    public static func plotLevel(_ code: Double, transfer: PictureTransfer, clipByte: Int) -> Double {
        plotLevel(code, anchors: LevelAnchors(transfer: transfer, clipByte: clipByte))
    }

    /// Monitor percent (0…100) of a normalised code: 0 = paper black, 100 = the live ceiling.
    public static func monitorPercent(_ code: Double, transfer: PictureTransfer, clipByte: Int)
        -> Double
    {
        percent(ofPlotLevel: plotLevel(code, transfer: transfer, clipByte: clipByte))
    }

    static func percent(ofPlotLevel level: Double) -> Double {
        min(100, max(0, (level - crushLevel) / (clipLevel - crushLevel) * 100))
    }

    /// The normalised code whose monitor percent is `percent`.
    public static func code(monitorPercent percent: Double, transfer: PictureTransfer, clipByte: Int)
        -> Double
    {
        let a = LevelAnchors(transfer: transfer, clipByte: clipByte)
        let p = min(100, max(0, percent))
        if p <= 0 { return a.black }
        if p >= 100 { return a.clip }
        let target = crushLevel + p / 100.0 * (clipLevel - crushLevel)
        if a.clip <= a.mid || a.mid <= a.black {
            return a.black + p / 100.0 * (a.clip - a.black)
        }
        if target <= a.midLevel {
            let t = (target - crushLevel) / max(a.midLevel - crushLevel, 1e-9)
            return a.black + t * (a.mid - a.black)
        }
        let t = (target - a.midLevel) / max(clipLevel - a.midLevel, 1e-9)
        return a.mid + t * (a.clip - a.mid)
    }

    /// Highest highlight-zebra percentage: code 255 on the plot's top edge.
    public static let zebraHighlightCeilingPercent =
        100 + 100 * (1 - clipLevel) / (clipLevel - crushLevel)

    /// The code a highlight zebra percentage names: ``code(monitorPercent:transfer:clipByte:)`` up
    /// to 100, then linear through the headroom above the ceiling (none when the ceiling is 255).
    public static func zebraHeadroomCode(
        monitorPercent percent: Double, transfer: PictureTransfer, clipByte: Int
    ) -> Double {
        let a = LevelAnchors(transfer: transfer, clipByte: clipByte)
        guard percent > 100, a.clip < 1 else {
            return code(monitorPercent: percent, transfer: transfer, clipByte: clipByte)
        }
        let p = min(percent, zebraHighlightCeilingPercent)
        let level = crushLevel + p / 100 * (clipLevel - crushLevel)
        return min(1, a.clip + (level - clipLevel) / (1 - clipLevel) * (1 - a.clip))
    }

    /// Highlight zebra threshold code: the percentage's code, but never above the clip shelf, so
    /// 100 % paints clipped detail. Above 100 with a ceiling under 255 it names a headroom code.
    public static func zebraHighlightCode(
        monitorPercent percent: Double, transfer: PictureTransfer, clipByte: Int
    ) -> Double {
        if percent > 100, clipByte < 255 {
            return zebraHeadroomCode(monitorPercent: percent, transfer: transfer, clipByte: clipByte)
        }
        return min(
            code(monitorPercent: percent, transfer: transfer, clipByte: clipByte),
            Double(LevelAnchors.clipShelfByte(clipByte: clipByte)) / 255)
    }

    private static func overshoot(_ v: Double, clip: Double) -> Double {
        let headroom = 1.0 - clip
        guard headroom > 0 else { return clipLevel }
        return clipLevel + (v - clip) / headroom * (1.0 - clipLevel)
    }
}

/// The waveform, parade and histogram axis: one IRE value (0…100) per 8-bit tap code, with no
/// margins. 0 at or below paper black, 100 at or above the ceiling, grey at its paper IRE.
public struct LevelAxis: Equatable, Sendable {
    public let table: [Float]
    public let middleGrayIRE: Double

    public init(transfer: PictureTransfer, clipByte: Int) {
        table = (0...255).map {
            Float(Self.ire(Double($0) / 255.0, transfer: transfer, clipByte: clipByte))
        }
        middleGrayIRE = transfer.middleGrayPaperIRE
    }

    /// An axis from a ready table (256 entries).
    public init(table: [Float], middleGrayIRE: Double) {
        precondition(table.count == 256, "one axis value per 8-bit code")
        self.table = table
        self.middleGrayIRE = middleGrayIRE
    }

    /// IRE of a normalised code on this axis.
    public static func ire(_ encoded: Double, transfer: PictureTransfer, clipByte: Int) -> Double {
        let a = LevelAnchors(transfer: transfer, clipByte: clipByte)
        // Byte-rounded paper black sits on 0, not a fraction above it.
        let blackByte = (a.black * 255).rounded()
        if !encoded.isFinite || encoded * 255 <= blackByte { return 0 }
        if encoded >= a.clip { return 100 }
        let midIRE = a.mid * 100
        if a.mid <= a.black || a.clip <= a.mid {
            return (encoded - a.black) / max(a.clip - a.black, 1e-9) * 100
        }
        if encoded <= a.mid {
            return (encoded - a.black) / (a.mid - a.black) * midIRE
        }
        return midIRE + (encoded - a.mid) / (a.clip - a.mid) * (100 - midIRE)
    }

    /// The table for a transfer and ceiling, built once and shared.
    public static func table(for transfer: PictureTransfer, clipByte: Int) -> [Float] {
        cache.table(transfer: transfer, clipByte: clipByte)
    }

    /// Native-code histogram counts moved onto this axis (`round(ire / 100 × 255)`). The total
    /// count is unchanged.
    public func remapHistogram(_ bins: [Int]) -> [Int] {
        var out = [Int](repeating: 0, count: 256)
        for code in 0..<min(bins.count, 256) where bins[code] != 0 {
            let bucket = Int((Double(table[code]) / 100.0 * 255).rounded())
            out[min(255, max(0, bucket))] += bins[code]
        }
        return out
    }

    private static let cache = LevelTableCache()
}

private final class LevelTableCache: @unchecked Sendable {
    private struct Key: Hashable {
        var transfer: PictureTransfer
        var clipByte: Int
    }
    private let lock = NSLock()
    private var tables: [Key: [Float]] = [:]

    func table(transfer: PictureTransfer, clipByte: Int) -> [Float] {
        let key = Key(transfer: transfer, clipByte: clipByte)
        lock.lock()
        defer { lock.unlock() }
        if let table = tables[key] { return table }
        let table = LevelAxis(transfer: transfer, clipByte: clipByte).table
        tables[key] = table
        return table
    }
}
