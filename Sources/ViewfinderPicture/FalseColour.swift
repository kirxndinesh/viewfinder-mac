import Foundation

// False colour: band tables and the 64³ paint/weight cubes the compositor samples on the camera
// codes. Adapted from OpenCine's `FalseColor.swift` and the overlay cubes of
// `MonitorFalseColorMapper.swift` (Apache-2.0) at revision
// 80247e711f82520f64fb2d35420eba78ca353268, without the "Read 709" option the app never used.
// Sums run in the same order as OpenCine's, so the cubes match it. See docs/picture-parity.md §3.

/// One false-colour zone. Bounds are monitor percent, or scene stops for SceneStops.
public struct FalseColourBand: Equatable, Sendable {
    public var lowerBound: Double
    public var upperBound: Double
    public var red: Double
    public var green: Double
    public var blue: Double
    public var label: String

    public init(
        lowerBound: Double, upperBound: Double, red: Double, green: Double, blue: Double,
        label: String
    ) {
        self.lowerBound = lowerBound
        self.upperBound = upperBound
        self.red = red
        self.green = green
        self.blue = blue
        self.label = label
    }

    public func contains(_ value: Double) -> Bool {
        value >= lowerBound && value < upperBound
    }
}

public enum FalseColourBands {
    /// Scene stops where clip starts when no ceiling is known.
    public static let sceneStopDefaultClip = 10.5

    /// The bands of a scale. `clipEncoded` is the live ceiling; Limits and SceneStops start
    /// their clip band on its shelf. With `latticeSize` the shelf snaps down to a lattice point
    /// and the clip edge moves in by the soft-edge half width, so the shelf point is fully clip.
    public static func bands(
        _ scale: FalseColourScale, transfer: PictureTransfer, clipEncoded: Double? = nil,
        latticeSize: Int? = nil
    ) -> [FalseColourBand] {
        let shelf = clipEncoded.map { clipShelf(ceiling: $0, latticeSize: latticeSize) }
        let soften = latticeSize == nil ? 0 : scale.edgeSoftness
        switch scale {
        case .stops: return cineStopBands
        case .ire: return ireBands
        case .limits:
            let clipByte = clipEncoded.map { Int(($0 * 255).rounded()) } ?? 255
            return limitBands(
                shelfIRE: shelf.map {
                    LevelScale.monitorPercent($0, transfer: transfer, clipByte: clipByte) - soften
                })
        case .sceneStops:
            return sceneStopBands(
                clipStops: shelf.map { transfer.stops(encoded: $0) - soften })
        }
    }

    /// The clip shelf under a ceiling (7 codes), snapped down to a lattice point when given.
    public static func clipShelf(ceiling: Double, latticeSize: Int? = nil) -> Double {
        let shelf = max(0, ceiling - Double(LevelAnchors.clipShelfCodes) / 255)
        guard let size = latticeSize, size > 1 else { return shelf }
        return (shelf * Double(size - 1)).rounded(.down) / Double(size - 1)
    }

    /// Coverage of a band at `value`: smoothstep edges of half-width `width`. A lower bound of 0
    /// or −∞ has no rising edge; an infinite upper bound no falling edge.
    public static func weight(value: Double, band: FalseColourBand, width: Double) -> Double {
        let rising =
            band.lowerBound.isFinite && band.lowerBound != 0
            ? smoothStep(band.lowerBound - width, band.lowerBound + width, value)
            : 1
        let falling =
            band.upperBound.isFinite
            ? 1 - smoothStep(band.upperBound - width, band.upperBound + width, value)
            : 1
        return rising * falling
    }

    private static func smoothStep(_ edge0: Double, _ edge1: Double, _ value: Double) -> Double {
        let span = edge1 - edge0
        guard span != 0 else { return value >= edge1 ? 1 : 0 }
        let progress = min(1, max(0, (value - edge0) / span))
        return progress * progress * (3 - 2 * progress)
    }

    /// "Stops" (CineStop): video-mode IRE bands; the gaps are grey.
    static let cineStopBands: [FalseColourBand] = [
        unit(0, 5, 0.44, 0.22, 0.76, "0–4"),
        unit(5, 6, 0.28, 0.37, 0.85, "5"),
        unit(10, 13, 0.18, 0.58, 0.64, "10–12"),
        unit(41, 49, 0.38, 0.63, 0.35, "41–48"),
        unit(61, 71, 0.83, 0.53, 0.71, "61–70"),
        unit(92, 94, 0.83, 0.77, 0.45, "92–93"),
        unit(94, 96, 0.89, 0.72, 0.29, "94–95"),
        unit(96, 99, 0.85, 0.55, 0.22, "96–98"),
        unit(99, .infinity, 0.78, 0.28, 0.18, "99–100"),
    ]

    /// IRE: six zones from the published six-chip chart; the gaps are grey.
    static let ireBands: [FalseColourBand] = [
        byte(0, 2.5, 115, 33, 120, "BDL"),
        byte(2.5, 10, 29, 2, 221, "NBDL"),
        byte(38, 42, 123, 207, 87, "18%MG"),
        byte(52, 56, 241, 190, 198, "MG+1"),
        byte(80, 95, 255, 255, 88, "80%WC"),
        byte(95, .infinity, 220, 51, 33, "95%WC"),
    ]

    static let limitBands: [FalseColourBand] = [
        unit(0, 5, 0.44, 0.22, 0.76, "0–4"),
        unit(5, 10, 0.28, 0.37, 0.85, "5–9"),
        unit(94, 99, 0.89, 0.72, 0.29, "94–98"),
        unit(99, .infinity, 0.78, 0.28, 0.18, "99–100"),
    ]

    /// Limits with the clip band starting on the shelf (never above 99).
    static func limitBands(shelfIRE: Double?) -> [FalseColourBand] {
        guard let edge = shelfIRE, edge < 99, edge > limitBands[2].lowerBound else {
            return limitBands
        }
        var bands = limitBands
        bands[2].upperBound = edge
        bands[3].lowerBound = edge
        return bands
    }

    /// SceneStops: −2…+2 whole-stop zones around grey, crush below −6.5, flat shadows and
    /// highlights, and clip from the ceiling. Zones past the ceiling never paint.
    static func sceneStopBands(clipStops: Double?) -> [FalseColourBand] {
        let clip = clipStops.flatMap { $0.isFinite ? $0 : nil } ?? sceneStopDefaultClip
        let zones = [
            byte(-2.5, -1.5, 39, 76, 0, "−2"),
            byte(-1.5, -0.5, 155, 196, 56, "−1"),
            byte(-0.5, 0.5, 127, 127, 127, "18%"),
            byte(0.5, 1.5, 221, 174, 180, "+1"),
            byte(1.5, 2.5, 252, 232, 96, "+2"),
        ]
        var bands = [
            byte(-.infinity, -6.5, 75, 8, 165, "crush"),
            byte(-6.5, -2.5, 102, 102, 102, "shadows"),
        ]
        for var zone in zones where zone.lowerBound < clip {
            zone.upperBound = min(zone.upperBound, clip)
            bands.append(zone)
        }
        if clip > 2.5 { bands.append(byte(2.5, clip, 179, 178, 178, "highlights")) }
        bands.append(byte(clip, .infinity, 245, 39, 0, "clip"))
        return bands
    }

    private static func byte(
        _ lo: Double, _ hi: Double, _ r: Double, _ g: Double, _ b: Double, _ label: String
    ) -> FalseColourBand {
        FalseColourBand(
            lowerBound: lo, upperBound: hi, red: r / 255, green: g / 255, blue: b / 255,
            label: label)
    }

    private static func unit(
        _ lo: Double, _ hi: Double, _ r: Double, _ g: Double, _ b: Double, _ label: String
    ) -> FalseColourBand {
        FalseColourBand(lowerBound: lo, upperBound: hi, red: r, green: g, blue: b, label: label)
    }
}

/// The false-colour function for one scale, transfer and ceiling: what the paint and weight cubes
/// hold at any encoded colour.
public struct FalseColourLattice: Sendable {
    public static let cubeSize = 64

    public let scale: FalseColourScale
    public let transfer: PictureTransfer
    public let clipByte: Int
    public let bands: [FalseColourBand]
    private let anchors: LevelAnchors
    private let weights: (red: Double, green: Double, blue: Double)

    public init(scale: FalseColourScale, transfer: PictureTransfer, clipByte: Int) {
        self.scale = scale
        self.transfer = transfer
        self.clipByte = clipByte
        let anchors = LevelAnchors(transfer: transfer, clipByte: clipByte)
        self.anchors = anchors
        weights = transfer.lumaWeights
        bands = FalseColourBands.bands(
            scale, transfer: transfer, clipEncoded: anchors.clip, latticeSize: Self.cubeSize)
    }

    /// Paint colour and coverage at an encoded colour (each 0…1). IRE, Stops and SceneStops cover
    /// everything (weight 1, grey in the gaps); Limits covers only its bands.
    public func overlay(red: Double, green: Double, blue: Double) -> (
        red: Double, green: Double, blue: Double, weight: Double
    ) {
        // Encoded luma, the axis the waveform and zebras use. Not linearised.
        let luma = weights.red * red + weights.green * green + weights.blue * blue
        let level = LevelScale.plotLevel(luma, anchors: anchors)
        let ire = LevelScale.percent(ofPlotLevel: level)
        let value = scale.usesSceneStops ? transfer.stops(encoded: luma) : ire
        let width = scale.edgeSoftness
        switch scale {
        case .sceneStops, .stops, .ire:
            // Grey (the monitor percent) under the bands, blended by their total weight.
            let gray = min(1, max(0, ire / 100))
            var total = 0.0
            for band in bands { total += FalseColourBands.weight(value: value, band: band, width: width) }
            guard total > 0 else { return (gray, gray, gray, 1) }
            let normalization = max(1, total)
            let baseWeight = max(0, 1 - total)
            var r = gray * baseWeight
            var g = gray * baseWeight
            var b = gray * baseWeight
            for band in bands {
                let w = FalseColourBands.weight(value: value, band: band, width: width)
                r = r + band.red * w
                g = g + band.green * w
                b = b + band.blue * w
            }
            return (r / normalization, g / normalization, b / normalization, 1)
        case .limits:
            var r = 0.0
            var g = 0.0
            var b = 0.0
            var total = 0.0
            for band in bands {
                let w = FalseColourBands.weight(value: value, band: band, width: width)
                r += band.red * w
                g += band.green * w
                b += band.blue * w
                total += w
            }
            guard total > 0 else { return (0, 0, 0, 0) }
            return (r / total, g / total, b / total, min(1, total))
        }
    }
}

/// The two cubes the compositor applies to the camera codes: band paint, and its coverage.
public struct FalseColourMaps: Equatable, Sendable {
    public let scale: FalseColourScale
    public let transfer: PictureTransfer
    public let clipByte: Int
    public let paint: PackedLUT
    public let weight: PackedLUT

    /// Builds both 64³ cubes. About a quarter million lattice points: run it off the main thread.
    public init(scale: FalseColourScale, transfer: PictureTransfer, clipByte: Int) {
        let lattice = FalseColourLattice(scale: scale, transfer: transfer, clipByte: clipByte)
        let size = FalseColourLattice.cubeSize
        let denominator = Double(size - 1)
        var paint = [Float](repeating: 1, count: size * size * size * 4)
        var weight = paint
        var index = 0
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let value = lattice.overlay(
                        red: Double(r) / denominator, green: Double(g) / denominator,
                        blue: Double(b) / denominator)
                    paint[index] = Float(value.red)
                    paint[index + 1] = Float(value.green)
                    paint[index + 2] = Float(value.blue)
                    let w = Float(value.weight)
                    weight[index] = w
                    weight[index + 1] = w
                    weight[index + 2] = w
                    index += 4
                }
            }
        }
        self.scale = scale
        self.transfer = transfer
        self.clipByte = clipByte
        self.paint = PackedLUT(dimension: size, rgba: paint.withUnsafeBytes { Data($0) })!
        self.weight = PackedLUT(dimension: size, rgba: weight.withUnsafeBytes { Data($0) })!
    }
}
