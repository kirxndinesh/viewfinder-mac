import CoreGraphics
import CoreImage
import Foundation

// The picture graph: LUT → false colour → peaking → zebra → broadcast safe → geometry, built only
// from Core Image's own filters. LUT, false colour, peaking (the filter chain) and zebra are adapted
// from OpenCine's `MonitorImageCompositor.swift` (Apache-2.0) at revision
// 80247e711f82520f64fb2d35420eba78ca353268; peaking constants from its `FocusAssist.swift`.
// See docs/picture-parity.md §3, §6 and §7.

/// Focus peaking constants: a two-scale edge ratio (sharpness, not contrast) with a noise gate.
public enum PeakingDetector {
    /// `CIGaussianBlur` radius for the coarse scale.
    public static let reblurRadius = 1.0
    /// The ratio saturates at 4; the divide blend clamps at 1, so the numerator is pre-scaled.
    public static let ratioCeiling = 4.0
    public static let ratioScale: Double = 1 / ratioCeiling
    /// Width of the stroke's linear ramp, in ratio units.
    public static let antialiasWidth = 0.12
    /// The dark under-hairline starts this many ramp widths before the stroke.
    public static let underRampOffset = 0.5
    public static let underColour = (red: 0.04, green: 0.04, blue: 0.05)
    /// The noise gate's ramp starts at this fraction of the gate.
    public static let gateRampFloor = 0.7
    /// No peaking within this many pixels of the border.
    public static let edgeInset = 6.0
    /// Morphological closing radius applied to the stroke.
    public static let maskClosingRadius = 1.0
    /// A display-referred picture spends more code per stop than log, so its gate scales by this,
    /// squared (the edge operator is squared).
    public static let displayReferredGradientScale = 1.57

    public static func gateScale(for transfer: PictureTransfer) -> Double {
        switch transfer {
        case .rec709, .hlg: displayReferredGradientScale * displayReferredGradientScale
        case .nlog, .log3G10: 1
        }
    }
}

/// The cubes one frame's effects need, resolved by ``PictureMapCache``.
public struct PictureMaps: Sendable {
    public var falseColour: FalseColourMaps?
    /// Broadcast-safe excess cube (``BroadcastSafe/cube(rule:look:)``).
    public var broadcastSafe: PackedLUT?

    public init(falseColour: FalseColourMaps? = nil, broadcastSafe: PackedLUT? = nil) {
        self.falseColour = falseColour
        self.broadcastSafe = broadcastSafe
    }
}

public enum PictureCompositor {
    /// The working extent for a source: scaled down uniformly to `maxWidth` when wider, then
    /// floored to whole pixels.
    public static func workingExtent(of extent: CGRect, maxWidth: CGFloat) -> (
        extent: CGRect, scale: CGFloat
    ) {
        let scale = extent.width > maxWidth ? maxWidth / extent.width : 1
        let working = CGRect(
            x: extent.minX * scale, y: extent.minY * scale,
            width: (extent.width * scale).rounded(.down), height: (extent.height * scale).rounded(.down))
        return (working, scale)
    }

    /// The processed picture. `source` holds the camera codes, unmanaged (NSNull colour space).
    /// The result's extent is the working extent, widened by a de-squeeze.
    public static func apply(
        to source: CIImage, effects: PictureEffects, maps: PictureMaps = PictureMaps(),
        maxWorkingWidth: CGFloat = PictureRenderer.maxWorkingWidth
    ) -> CIImage {
        let (extent, scale) = workingExtent(of: source.extent, maxWidth: maxWorkingWidth)
        // Downscale first: the cubes don't care, and peaking and zebras want display size.
        var input = source
        if scale < 1 { input = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
        input = input.cropped(to: extent)

        // The displayed look. Every assist below measures `input`, the camera codes.
        var graded = input
        if let lut = effects.lut, let cubed = applyColorCube(lut, to: input) {
            graded = cubed
        }
        var output = graded
        if effects.falseColour, let maps = maps.falseColour {
            output = applyFalseColour(over: output, codes: input, extent: extent, maps: maps)
        }
        if effects.peaking {
            output = applyPeaking(
                over: output, source: input, extent: extent, colour: effects.peakingColour,
                sensitivity: effects.peakingSensitivity,
                gateScale: PeakingDetector.gateScale(for: effects.transfer))
        }
        if effects.zebra {
            output = applyZebra(
                over: output, source: input, extent: extent, codes: ZebraCodes(effects: effects))
        }
        if effects.broadcastSafe, let cube = maps.broadcastSafe {
            output = applyBroadcastSafe(over: output, measured: graded, extent: extent, cube: cube)
        }
        output = output.cropped(to: extent)
        if !effects.geometry.isIdentity {
            output = applyGeometry(output, effects.geometry, extent: extent)
        }
        return output
    }

    // MARK: - Cubes

    static func applyColorCube(_ cube: PackedLUT, to source: CIImage) -> CIImage? {
        guard
            let filter = CIFilter(
                name: "CIColorCube",
                parameters: [
                    "inputCubeDimension": cube.dimension,
                    "inputCubeData": cube.rgba,
                    kCIInputImageKey: source.clampedToExtent(),
                ])
        else { return nil }
        return filter.outputImage?.cropped(to: source.extent)
    }

    // MARK: - False colour

    /// Paint from the camera codes, blended over the displayed picture by the weight cube.
    static func applyFalseColour(
        over base: CIImage, codes: CIImage, extent: CGRect, maps: FalseColourMaps
    ) -> CIImage {
        guard let paint = applyColorCube(maps.paint, to: codes),
            let weight = applyColorCube(maps.weight, to: codes)
        else { return base }
        return paint.cropped(to: extent).applyingFilter(
            "CIBlendWithMask",
            parameters: [
                kCIInputBackgroundImageKey: base.cropped(to: extent),
                kCIInputMaskImageKey: weight.cropped(to: extent),
            ])
    }

    // MARK: - Peaking

    static func applyPeaking(
        over base: CIImage, source: CIImage, extent: CGRect, colour: PeakingColour,
        sensitivity: PeakingSensitivity, gateScale: Double
    ) -> CIImage {
        typealias P = PeakingDetector
        let grey = greyscale(source).clampedToExtent()
        let cropped = extent.insetBy(dx: P.edgeInset, dy: P.edgeInset)
        guard cropped.width > 0, cropped.height > 0 else { return base }
        let fine = grey.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 1.0])
            .cropped(to: cropped)
        let coarse =
            grey
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: P.reblurRadius])
            .applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 1.0])
            .cropped(to: cropped)

        // fine × ¼ ÷ coarse, clamped at 1 by the blend.
        let ratio =
            (CIFilter(
                name: "CIDivideBlendMode",
                parameters: [
                    kCIInputImageKey: coarse,
                    kCIInputBackgroundImageKey: scaled(fine, by: P.ratioScale),
                ])?.outputImage ?? coarse)
            .cropped(to: cropped)

        let gate = sensitivity.noiseGate * gateScale
        let gateGain = 1.0 / max(gate * (1 - P.gateRampFloor), 1e-6)
        let gateMask = scaled(coarse, by: gateGain, bias: -(gate * P.gateRampFloor) * gateGain)
            .applyingFilter("CIColorClamp")

        func ramp(from start: Double) -> CIImage {
            let gain = 1.0 / max(P.antialiasWidth * P.ratioScale, 1e-6)
            let masked = scaled(ratio, by: gain, bias: -(start * P.ratioScale) * gain)
                .applyingFilter("CIColorClamp")
            return
                (CIFilter(
                    name: "CIMultiplyCompositing",
                    parameters: [kCIInputImageKey: masked, kCIInputBackgroundImageKey: gateMask]
                )?.outputImage ?? masked)
                .cropped(to: cropped)
        }

        var coreMask = ramp(from: sensitivity.ratioThreshold)
        if P.maskClosingRadius > 0 {
            coreMask =
                coreMask
                .applyingFilter(
                    "CIMorphologyMaximum", parameters: [kCIInputRadiusKey: P.maskClosingRadius]
                )
                .applyingFilter(
                    "CIMorphologyMinimum", parameters: [kCIInputRadiusKey: P.maskClosingRadius]
                )
                .cropped(to: cropped)
        }
        let underMask = ramp(from: sensitivity.ratioThreshold - P.antialiasWidth * P.underRampOffset)

        let dark = CIImage(
            color: CIColor(red: P.underColour.red, green: P.underColour.green, blue: P.underColour.blue)
        ).cropped(to: extent)
        let rgb = colour.rgb
        let tint = CIImage(color: CIColor(red: rgb.0, green: rgb.1, blue: rgb.2)).cropped(to: extent)
        let withUnder = blend(dark, over: base, mask: underMask, extent: extent)
        return blend(tint, over: withUnder, mask: coreMask, extent: extent)
    }

    /// Mean of R, G and B in every channel, alpha 1.
    private static func greyscale(_ source: CIImage) -> CIImage {
        let third = 1.0 / 3.0
        return source.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: third, y: third, z: third, w: 0),
                "inputGVector": CIVector(x: third, y: third, z: third, w: 0),
                "inputBVector": CIVector(x: third, y: third, z: third, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
    }

    /// Red channel × factor + bias into R, G and B; alpha 1.
    private static func scaled(_ image: CIImage, by factor: Double, bias: Double = 0) -> CIImage {
        image.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: factor, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: factor, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: factor, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 1),
            ])
    }

    private static func blend(_ image: CIImage, over base: CIImage, mask: CIImage, extent: CGRect)
        -> CIImage
    {
        (CIFilter(
            name: "CIBlendWithMask",
            parameters: [
                kCIInputImageKey: image, kCIInputBackgroundImageKey: base,
                kCIInputMaskImageKey: mask,
            ])?.outputImage ?? base)
            .cropped(to: extent)
    }

    // MARK: - Zebra

    static func applyZebra(over base: CIImage, source: CIImage, extent: CGRect, codes: ZebraCodes)
        -> CIImage
    {
        let luma = source.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        var output = base
        if let threshold = codes.highlight {
            let hottest = source.applyingFilter("CIMaximumComponent")
            let c = ZebraColour.highlight
            output = stripe(
                over: output, mask: thresholdMask(hottest, above: threshold),
                colour: CIColor(red: c.red, green: c.green, blue: c.blue), angle: .pi / 4,
                extent: extent)
        }
        if let lower = codes.midtoneLower, let upper = codes.midtoneUpper {
            let c = ZebraColour.midtone
            output = stripe(
                over: output, mask: bandMask(luma, lower: lower, upper: upper),
                colour: CIColor(red: c.red, green: c.green, blue: c.blue), angle: .pi / 4,
                extent: extent)
        }
        return output
    }

    /// `clamp(40·(v − threshold) + 1)`: full at the threshold, zero 1/40 below it.
    static func thresholdMask(_ value: CIImage, above threshold: Double, bias: Double = 1) -> CIImage {
        let gain = 40.0
        return value.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(
                    x: -threshold * gain + bias, y: -threshold * gain + bias,
                    z: -threshold * gain + bias, w: 1),
            ]
        ).applyingFilter("CIColorClamp")
    }

    /// Above `lower` (as ``thresholdMask(_:above:bias:)``) times below `upper` (mirrored).
    static func bandMask(_ luma: CIImage, lower: Double, upper: Double, bias: Double = 1) -> CIImage {
        let low = thresholdMask(luma, above: lower, bias: bias)
        let gain = 40.0
        let high = luma.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: -gain, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: -gain, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: -gain, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(
                    x: upper * gain + bias, y: upper * gain + bias, z: upper * gain + bias, w: 1),
            ]
        ).applyingFilter("CIColorClamp")
        return low.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: high])
    }

    /// Black/white stripes 5 px wide, rotated by `angle`.
    static func stripes(angle: CGFloat, extent: CGRect) -> CIImage {
        (CIFilter(
            name: "CIStripesGenerator",
            parameters: [
                "inputColor0": CIColor(red: 0, green: 0, blue: 0),
                "inputColor1": CIColor(red: 1, green: 1, blue: 1),
                "inputWidth": 5.0,
                "inputSharpness": 1.0,
                kCIInputCenterKey: CIVector(x: 0, y: 0),
            ])?.outputImage ?? CIImage(color: CIColor(red: 1, green: 1, blue: 1)))
            .transformed(by: CGAffineTransform(rotationAngle: angle))
            .cropped(to: extent)
    }

    /// `colour` painted where the stripes and the mask are both on.
    static func stripe(
        over base: CIImage, mask: CIImage, colour: CIColor, angle: CGFloat, extent: CGRect
    ) -> CIImage {
        let stripedMask = stripes(angle: angle, extent: extent).applyingFilter(
            "CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: mask])
        let tint = CIImage(color: colour).cropped(to: extent)
        return blend(tint, over: base, mask: stripedMask, extent: extent)
    }

    // MARK: - Broadcast safe

    /// Magenta stripes (−45°) where the measured Rec.709 picture leaves the rule's limits.
    static func applyBroadcastSafe(
        over base: CIImage, measured: CIImage, extent: CGRect, cube: PackedLUT
    ) -> CIImage {
        guard let excess = applyColorCube(cube, to: measured) else { return base }
        let gain = BroadcastSafe.maskGain
        let mask = excess.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(
                    x: -BroadcastSafe.maskStart * gain, y: -BroadcastSafe.maskStart * gain,
                    z: -BroadcastSafe.maskStart * gain, w: 1),
            ]
        ).applyingFilter("CIColorClamp").cropped(to: extent)
        let c = BroadcastSafe.markColour
        return stripe(
            over: base, mask: mask, colour: CIColor(red: c.red, green: c.green, blue: c.blue),
            angle: -.pi / 4, extent: extent)
    }

    // MARK: - Geometry

    /// De-squeeze, then flips, then magnify. See ``PictureGeometry``.
    static func applyGeometry(_ image: CIImage, _ geometry: PictureGeometry, extent: CGRect)
        -> CIImage
    {
        var image = image.cropped(to: extent)
        var frame = extent
        if geometry.desqueezes {
            let width = (extent.width * CGFloat(geometry.desqueeze)).rounded(.down)
            let sx = width / extent.width
            let stretch = CGAffineTransform(translationX: -extent.minX, y: 0)
                .concatenating(CGAffineTransform(scaleX: sx, y: 1))
                .concatenating(CGAffineTransform(translationX: extent.minX, y: 0))
            frame = CGRect(x: extent.minX, y: extent.minY, width: width, height: extent.height)
            image = image.clampedToExtent().transformed(by: stretch).cropped(to: frame)
        }
        if geometry.flipHorizontal {
            image = image.transformed(
                by: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: frame.minX + frame.maxX, ty: 0))
        }
        if geometry.flipVertical {
            image = image.transformed(
                by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: frame.minY + frame.maxY))
        }
        if let rect = geometry.magnifyRect {
            // Normalised, top-left origin → Core Image's bottom-left coordinates.
            let region = CGRect(
                x: frame.minX + rect.minX * frame.width,
                y: frame.minY + (1 - rect.maxY) * frame.height,
                width: rect.width * frame.width, height: rect.height * frame.height)
            let k = max(frame.width / region.width, frame.height / region.height)
            let zoom = CGAffineTransform(translationX: -region.midX, y: -region.midY)
                .concatenating(CGAffineTransform(scaleX: k, y: k))
                .concatenating(CGAffineTransform(translationX: frame.midX, y: frame.midY))
            image = image.clampedToExtent().transformed(by: zoom)
        }
        return image.cropped(to: frame)
    }
}
