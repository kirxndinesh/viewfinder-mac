import Foundation

// Transfer curves for the live picture. Constants and equations are those of OpenCine's
// `TransferCurves.swift` (Apache-2.0) at revision 80247e711f82520f64fb2d35420eba78ca353268, which
// takes them from the published papers named on each curve. See docs/picture-parity.md §1.

/// The curve the live picture's codes are encoded with. Every value here is a curve fraction
/// (`byte / 255` for an 8-bit picture).
public enum PictureTransfer: String, CaseIterable, Codable, Sendable, Identifiable {
    /// ITU-R BT.709-6.
    case rec709
    /// HLG (ITU-R BT.2100), with linear 1.0 at the BT.2408 75 % reference white.
    case hlg
    /// Nikon N-Log (specification 1.0.0). Gamut N-Gamut (BT.2020).
    case nlog
    /// RED Log3G10 (white paper 915-0187 Rev C). Gamut REDWideGamutRGB.
    case log3G10

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .rec709: "Rec.709"
        case .hlg: "HLG"
        case .nlog: "N-Log"
        case .log3G10: "Log3G10"
        }
    }

    /// Scene reflectance at encoded 1.0.
    public var peakLinear: Double {
        switch self {
        case .rec709: 1
        case .hlg: HLGCurve.decode(1)
        case .nlog: NLogCurve.decode(1)
        case .log3G10: Log3G10Curve.decode(1)
        }
    }

    /// Encoded curve fraction of 18 % grey.
    public var middleGrayEncoded: Double { encode(linear: 0.18) }

    /// Paper IRE of 18 % grey (`encoded × 100`).
    public var middleGrayPaperIRE: Double { middleGrayEncoded * 100 }

    /// Encoded code (0…1) of a scene-linear value. Linear is clamped to ≥ 0 first, the result to
    /// 0…1, and a non-finite result reads 0.
    public func encode(linear: Double) -> Double {
        let encoded = rawEncode(max(0, linear))
        guard encoded.isFinite else { return 0 }
        return min(1, max(0, encoded))
    }

    /// Scene-linear value of an encoded code. The code is clamped to 0…1 first, the result to ≥ 0,
    /// and a non-finite result reads 0.
    public func decode(encoded: Double) -> Double {
        let linear = rawDecode(min(1, max(0, encoded)))
        guard linear.isFinite else { return 0 }
        return max(0, linear)
    }

    /// Stops relative to 18 % grey of an encoded code. No light is −∞, never NaN.
    public func stops(encoded: Double) -> Double {
        Self.stops(linear: decode(encoded: encoded))
    }

    public static func stops(linear: Double) -> Double {
        let y = max(0, linear)
        guard y > 0, y.isFinite else { return -.infinity }
        return log2(y / 0.18)
    }

    /// Encoded-domain luma weights: BT.709 for Rec.709, BT.2020 for HLG and N-Log, the
    /// REDWideGamutRGB luminance row for Log3G10. The scope luma and the false-colour key use them.
    public var lumaWeights: (red: Double, green: Double, blue: Double) {
        switch self {
        case .rec709: (0.2126, 0.7152, 0.0722)
        case .hlg, .nlog: (0.2627, 0.6780, 0.0593)
        case .log3G10: (0.286694, 0.842979, -0.129673)
        }
    }

    /// The generated display look for a log curve, the fixed source transform scopes may measure
    /// through. Nil for display-referred curves.
    public var displayLook: DisplayLook? {
        switch self {
        case .rec709, .hlg: nil
        case .nlog: .nLogToRec709
        case .log3G10: .log3G10ToRec709
        }
    }

    func rawDecode(_ encoded: Double) -> Double {
        switch self {
        case .rec709: Rec709Curve.decode(encoded)
        case .hlg: HLGCurve.decode(encoded)
        case .nlog: NLogCurve.decode(encoded)
        case .log3G10: Log3G10Curve.decode(encoded)
        }
    }

    func rawEncode(_ linear: Double) -> Double {
        switch self {
        case .rec709: Rec709Curve.encode(linear)
        case .hlg: HLGCurve.encode(linear)
        case .nlog: NLogCurve.encode(linear)
        case .log3G10: Log3G10Curve.encode(linear)
        }
    }
}

/// ITU-R BT.709-6 §1.2 OETF and its inverse.
public enum Rec709Curve {
    public static func decode(_ encoded: Double) -> Double {
        encoded < 0.081 ? encoded / 4.5 : pow((encoded + 0.099) / 1.099, 1 / 0.45)
    }

    public static func encode(_ linear: Double) -> Double {
        let l = min(1, linear)
        return l < 0.018 ? 4.5 * l : 1.099 * pow(l, 0.45) - 0.099
    }
}

/// ITU-R BT.2100 HLG OETF (ARIB STD-B67). Linear 1.0 is diffuse white, placed at the BT.2408 75 %
/// signal.
public enum HLGCurve {
    private static let a = 0.178_832_77
    private static let b = 0.284_668_92
    private static let c = 0.559_910_73
    /// Inverse OETF of the BT.2408 75 % reference-white signal.
    private static let diffuseWhite = inverseOETF(0.75)

    public static func decode(_ encoded: Double) -> Double {
        inverseOETF(min(1, max(0, encoded))) / diffuseWhite
    }

    public static func encode(_ linear: Double) -> Double {
        oetf(min(1, max(0, linear * diffuseWhite)))
    }

    private static func oetf(_ scene: Double) -> Double {
        scene <= 1.0 / 12.0 ? sqrt(3 * scene) : a * log(12 * scene - b) + c
    }

    private static func inverseOETF(_ e: Double) -> Double {
        e <= 0.5 ? e * e / 3 : (exp((e - c) / a) + b) / 12
    }
}

/// Nikon N-Log specification 1.0.0, on the 10-bit code divided by 1023.
public enum NLogCurve {
    public static func decode(_ encoded: Double) -> Double {
        let code = encoded * 1023
        return code < 452 ? pow(code / 650, 3) - 0.0075 : exp((code - 619) / 150)
    }

    public static func encode(_ linear: Double) -> Double {
        if linear < 0.328 { return 650 * pow(max(0, linear + 0.0075), 1 / 3) / 1023 }
        return (150 * log(linear) + 619) / 1023
    }
}

/// RED Log3G10, white paper 915-0187 Rev C.
public enum Log3G10Curve {
    private static let a = 0.224282
    private static let b = 155.975327
    private static let c = 0.01
    private static let g = 15.1927

    public static func decode(_ encoded: Double) -> Double {
        encoded < 0 ? encoded / g - c : (pow(10, encoded / a) - 1) / b - c
    }

    public static func encode(_ linear: Double) -> Double {
        linear <= -c ? (linear + c) * g : a * log10((linear + c) * b + 1)
    }
}
