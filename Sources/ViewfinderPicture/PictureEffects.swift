// The settings one picture is processed with. `ZebraCodes` is adapted from OpenCine's
// `MonitorCodeZebraSpec` (OpenCineApple `MonitorImageEffects.swift`, Apache-2.0) at revision
// 80247e711f82520f64fb2d35420eba78ca353268. Geometry and broadcast safe are new.

import CoreGraphics
import Foundation

/// Display-only geometry, applied after every assist. Scope samples never see it.
/// See docs/picture-parity.md §7.
public struct PictureGeometry: Equatable, Sendable {
    /// Mirror left to right.
    public var flipHorizontal = false
    /// Mirror top to bottom.
    public var flipVertical = false
    /// Anamorphic de-squeeze: horizontal stretch factor. 1 (or anything ≤ 1.001) is off.
    public var desqueeze: Double = 1
    /// Magnify: a normalised rect (origin top left, x right, y down, 0…1) of the picture as shown
    /// after de-squeeze and flips, scaled to fill the output. Nil is off.
    public var magnify: CGRect?

    public init(
        flipHorizontal: Bool = false, flipVertical: Bool = false, desqueeze: Double = 1,
        magnify: CGRect? = nil
    ) {
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.desqueeze = desqueeze
        self.magnify = magnify
    }

    public static let identity = PictureGeometry()

    public var desqueezes: Bool { desqueeze.isFinite && desqueeze > 1.001 }

    /// The magnify rect clamped to the unit square; nil when off, empty or the whole picture.
    public var magnifyRect: CGRect? {
        guard let rect = magnify, rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite,
            rect.height.isFinite
        else { return nil }
        let clamped = rect.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clamped.isNull, clamped.width > 0.000_1, clamped.height > 0.000_1 else { return nil }
        if clamped.width >= 0.999_9, clamped.height >= 0.999_9 { return nil }
        return clamped
    }

    public var isIdentity: Bool {
        !flipHorizontal && !flipVertical && !desqueezes && magnifyRect == nil
    }
}

/// Everything the compositor does to one frame. Built by the app from the operator's options.
public struct PictureEffects: Equatable, Sendable {
    /// The curve the camera codes are in. Peaking, zebras, false colour read it.
    public var transfer: PictureTransfer = .rec709
    /// The live clip ceiling on the 8-bit axis. The app passes 255.
    public var clipByte = 255

    /// The operator's LUT, ready for `CIColorCube`. Nil is none.
    public var lut: PackedLUT?

    public var falseColour = false
    public var falseColourScale: FalseColourScale = .ire

    public var peaking = false
    public var peakingColour: PeakingColour = .red
    public var peakingSensitivity: PeakingSensitivity = .medium

    public var zebra = false
    /// Highlight stripes at or above `zebraHighlightIRE` (monitor percent).
    public var zebraHighlight = true
    public var zebraHighlightIRE = 95.0
    /// Mid-tone stripes within ±5 of `zebraMidtoneIRE`.
    public var zebraMidtone = false
    public var zebraMidtoneIRE = 55.0

    public var broadcastSafe = false
    public var broadcastSafeRule: BroadcastSafeRule = .composite120

    public var geometry = PictureGeometry.identity

    public init() {}

    /// False when the picture would come out unchanged: show the plain decode instead.
    public var isActive: Bool {
        lut != nil || falseColour || peaking || (zebra && (zebraHighlight || zebraMidtone))
            || broadcastSafe || !geometry.isIdentity
    }
}

/// Zebra thresholds resolved to normalised codes for one transfer and ceiling.
/// Nil means that zone is off.
public struct ZebraCodes: Equatable, Sendable {
    /// Half-width of the mid-tone band, in monitor percent.
    public static let midtoneHalfWidthIRE = 5.0

    /// Highlight threshold, compared with max(R, G, B).
    public var highlight: Double?
    /// Mid-tone band, compared with BT.709 luma.
    public var midtoneLower: Double?
    public var midtoneUpper: Double?

    public init(highlight: Double?, midtoneLower: Double?, midtoneUpper: Double?) {
        self.highlight = highlight
        self.midtoneLower = midtoneLower
        self.midtoneUpper = midtoneUpper
    }

    public init(effects: PictureEffects) {
        self.init(
            highlightIRE: effects.zebraHighlight ? effects.zebraHighlightIRE : nil,
            midtoneIRE: effects.zebraMidtone ? effects.zebraMidtoneIRE : nil,
            transfer: effects.transfer, clipByte: effects.clipByte)
    }

    public init(
        highlightIRE: Double?, midtoneIRE: Double?, transfer: PictureTransfer, clipByte: Int
    ) {
        highlight = highlightIRE.map {
            LevelScale.zebraHighlightCode(monitorPercent: $0, transfer: transfer, clipByte: clipByte)
        }
        if let midtoneIRE {
            let half = Self.midtoneHalfWidthIRE
            let lo = LevelScale.code(
                monitorPercent: midtoneIRE - half, transfer: transfer, clipByte: clipByte)
            let hi = LevelScale.code(
                monitorPercent: midtoneIRE + half, transfer: transfer, clipByte: clipByte)
            let centre = (lo + hi) * 0.5
            let halfWidth = abs(hi - lo) * 0.5
            midtoneLower = centre - halfWidth
            midtoneUpper = centre + halfWidth
        } else {
            midtoneLower = nil
            midtoneUpper = nil
        }
    }
}
