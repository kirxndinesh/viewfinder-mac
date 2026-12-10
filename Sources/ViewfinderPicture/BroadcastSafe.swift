import Foundation

/// The broadcast-safe assist: marks the Rec.709 picture where it leaves the limits of a
/// ``BroadcastSafeRule``. Defined in docs/picture-parity.md §6.
///
/// The rule is baked into a small `CIColorCube` that stores the signed excess `e` (positive =
/// outside) as `0.5 + 4e`. The compositor turns that into a mask that is zero inside the limits.
public enum BroadcastSafe {
    public static let cubeSize = 33
    /// Cube value = 0.5 + gain × excess, clamped to 0…1 (excess range ±0.125).
    public static let excessGain = 4.0
    /// Mask = clamp(maskGain × (value − maskStart)): zero inside the limits and for the first 8-bit
    /// step past them (≈ 0.1 IRE), full ≈ 0.9 IRE past them.
    public static let maskStart = 0.5 + 1.0 / 255
    public static let maskGain = 32.0
    /// Stripe colour: magenta, never a zebra or peaking colour.
    public static let markColour = (red: 1.0, green: 0.2, blue: 0.8)

    /// BT.470 composite chroma scale factors.
    static let uScale = 0.492111
    static let vScale = 0.877283

    /// How far a Rec.709 R′G′B′ (each 0…1 = 0…100 % on the app's waveform) is outside the rule,
    /// in signal fraction (0.01 = 1 IRE). Zero or negative is inside.
    public static func excess(red: Double, green: Double, blue: Double, rule: BroadcastSafeRule)
        -> Double
    {
        let luma = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        switch rule {
        case .composite120, .composite110:
            let (lower, upper) = rule == .composite120 ? (-0.20, 1.20) : (-0.10, 1.10)
            let u = uScale * (blue - luma)
            let v = vScale * (red - luma)
            let chroma = (u * u + v * v).squareRoot()
            return max(luma + chroma - upper, lower - (luma - chroma))
        case .videoLevels:
            // Codes read as narrow-range video: 16 → 0 %, 235 → 100 %.
            func level(_ value: Double) -> Double { (value * 255 - 16) / 219 }
            let y = level(luma)
            var worst = max(y - 1.03, -0.01 - y)
            for channel in [red, green, blue] {
                let c = level(channel)
                worst = max(worst, c - 1.05, -0.05 - c)
            }
            return worst
        }
    }

    public static func isOutside(red: Double, green: Double, blue: Double, rule: BroadcastSafeRule)
        -> Bool
    {
        excess(red: red, green: green, blue: blue, rule: rule) > 0
    }

    /// The excess cube. With `look`, each lattice colour is first taken through it, so a log
    /// signal with no LUT is measured as the Rec.709 picture the generated look shows.
    public static func cube(rule: BroadcastSafeRule, look: DisplayLook? = nil) -> PackedLUT {
        let size = cubeSize
        let denominator = Float(size - 1)
        var rgba = [Float](repeating: 1, count: size * size * size * 4)
        var index = 0
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    var colour = (
                        red: Float(r) / denominator, green: Float(g) / denominator,
                        blue: Float(b) / denominator
                    )
                    if let look {
                        colour = look.map(red: colour.red, green: colour.green, blue: colour.blue)
                    }
                    let e = excess(
                        red: Double(colour.red), green: Double(colour.green),
                        blue: Double(colour.blue), rule: rule)
                    let value = Float(min(1, max(0, 0.5 + excessGain * e)))
                    rgba[index] = value
                    rgba[index + 1] = value
                    rgba[index + 2] = value
                    index += 4
                }
            }
        }
        return PackedLUT(dimension: size, rgba: rgba.withUnsafeBytes { Data($0) })!
    }
}
