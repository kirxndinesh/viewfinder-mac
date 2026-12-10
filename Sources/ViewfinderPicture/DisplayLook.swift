import Foundation

// Generated display looks: log to Rec.709 from the published curves and gamut matrices, and the
// small creative looks. Nothing here reads a bundled Nikon or RED LUT file. Adapted from OpenCine's
// `MonitorLogDisplayTransform.swift`, `MonitorSceneToneMap.swift`, `NikonMonitorColorProfile.swift`
// and `BuiltInLook` in `CubeLUT.swift` (Apache-2.0) at revision
// 80247e711f82520f64fb2d35420eba78ca353268. The Float/Double sequence of `map` is kept exactly, so
// the cubes match OpenCine's entry for entry. See docs/picture-parity.md §5.

/// Scene-linear to display code: mid grey to display linear 0.42^2.4, a contrast power, a
/// Reinhard shoulder that reaches white at the curve's scene white, then a 1/2.4 encode.
public struct SceneToneMap: Equatable, Sendable {
    public static let middleGrayDisplayLinear = pow(0.42, 2.4)
    public static let defaultContrast = 1.1

    public let contrast: Double
    public let whitePoint: Double
    private let gain: Double
    private let whiteReinhard: Double

    public init(sceneWhite: Double, contrast: Double = Self.defaultContrast) {
        self.contrast = contrast
        let whitePoint = max(sceneWhite / 0.18, 0.000_001)
        self.whitePoint = whitePoint
        let contrastedWhite = pow(whitePoint, contrast)
        let whiteContribution = 1 / (contrastedWhite * contrastedWhite)
        let numerator = Self.middleGrayDisplayLinear - whiteContribution
        let gain = max(0.000_001, numerator / (1 - Self.middleGrayDisplayLinear))
        self.gain = gain
        whiteReinhard = gain * contrastedWhite
    }

    public func displayLinear(sceneLinear: Double) -> Double {
        let x = max(0, sceneLinear) / 0.18
        let contrasted = gain * pow(x, contrast)
        let white = whiteReinhard
        let mapped = contrasted * (1 + contrasted / (white * white)) / (1 + contrasted)
        return min(1, max(0, mapped))
    }

    public func displayCode(sceneLinear: Double) -> Double {
        pow(displayLinear(sceneLinear: sceneLinear), 1 / 2.4)
    }
}

/// A log curve shown as Rec.709: decode each channel, convert the gamut, tone map.
public struct DisplayLook: Sendable {
    private let decode: @Sendable (Double) -> Double
    /// Row-major source gamut → Rec.709.
    public let sourceToRec709: [Float]

    public init(decode: @escaping @Sendable (Double) -> Double, sourceToRec709: [Float]) {
        precondition(sourceToRec709.count == 9)
        self.decode = decode
        self.sourceToRec709 = sourceToRec709
    }

    /// N-Log / N-Gamut (BT.2020) to Rec.709. Matrix from Nikon's N-Log specification 1.0.0
    /// (N-Gamut is BT.2020), as OpenZCine/OpenCine carry it.
    public static let nLogToRec709 = DisplayLook(
        decode: { NLogCurve.decode($0) },
        sourceToRec709: [
            1.660491, -0.587641, -0.072850,
            -0.124550, 1.132900, -0.008349,
            -0.018151, -0.100579, 1.118730,
        ])

    /// Log3G10 / REDWideGamutRGB to Rec.709. Matrix from RED's "REDWideGamutRGB and Log3G10"
    /// white paper, as OpenZCine/OpenCine carry it.
    public static let log3G10ToRec709 = DisplayLook(
        decode: { Log3G10Curve.decode($0) },
        sourceToRec709: [
            1.981880, -0.900388, -0.081540,
            -0.178143, 1.500467, -0.322325,
            -0.101811, -0.535343, 1.637304,
        ])

    /// One encoded colour to its Rec.709 display code. Decoded channels may be negative; only the
    /// matrix output is clamped at 0, before the tone map.
    public func map(red: Float, green: Float, blue: Float) -> (
        red: Float, green: Float, blue: Float
    ) {
        let lr = Float(decode(Double(red)))
        let lg = Float(decode(Double(green)))
        let lb = Float(decode(Double(blue)))
        let m = sourceToRec709
        let outR = max(0, m[0] * lr + m[1] * lg + m[2] * lb)
        let outG = max(0, m[3] * lr + m[4] * lg + m[5] * lb)
        let outB = max(0, m[6] * lr + m[7] * lg + m[8] * lb)
        let tone = SceneToneMap(sceneWhite: Double(Float(decode(1.0))))
        return (
            Float(tone.displayCode(sceneLinear: Double(outR))),
            Float(tone.displayCode(sceneLinear: Double(outG))),
            Float(tone.displayCode(sceneLinear: Double(outB)))
        )
    }

    /// The look sampled on a red-fastest `size³` lattice.
    public func rgb(size: Int = 33) -> [Float] {
        precondition(size >= 2)
        let denominator = Float(size - 1)
        var result: [Float] = []
        result.reserveCapacity(size * size * size * 3)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let mapped = map(
                        red: Float(r) / denominator, green: Float(g) / denominator,
                        blue: Float(b) / denominator)
                    result.append(mapped.red)
                    result.append(mapped.green)
                    result.append(mapped.blue)
                }
            }
        }
        return result
    }

    public func cube(size: Int = 33) -> LUTCube {
        LUTCube(size: size, rgb: rgb(size: size))
    }
}

/// Small generated grading looks. Saved LUT ids are `look:<rawValue>`, so the raw values never
/// change.
public enum CreativeLook: String, CaseIterable, Sendable, Identifiable {
    case mono = "Mono"
    case contrast = "Contrast"
    case warm = "Warm"
    case cool = "Cool"

    public var id: String { rawValue }

    /// The look on a `size³` lattice; `size` is clamped to 2…64.
    public func cube(size: Int = 17) -> LUTCube {
        let n = max(2, min(size, 64))
        let denominator = Float(n - 1)
        var rgb = [Float]()
        rgb.reserveCapacity(n * n * n * 3)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let mapped = map(
                        red: Float(r) / denominator, green: Float(g) / denominator,
                        blue: Float(b) / denominator)
                    rgb.append(mapped.0)
                    rgb.append(mapped.1)
                    rgb.append(mapped.2)
                }
            }
        }
        return LUTCube(size: n, rgb: rgb)
    }

    public func map(red: Float, green: Float, blue: Float) -> (Float, Float, Float) {
        switch self {
        case .mono:
            let y = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            return (y, y, y)
        case .contrast:
            func s(_ x: Float) -> Float {
                let t = min(max(x, 0), 1)
                return min(max(0.5 + 1.35 * (t - 0.5), 0), 1)
            }
            return (s(red), s(green), s(blue))
        case .warm:
            return (min(red * 1.08 + 0.04, 1), green, max(blue * 0.88 - 0.02, 0))
        case .cool:
            return (max(red * 0.90 - 0.02, 0), green, min(blue * 1.10 + 0.03, 1))
        }
    }
}
