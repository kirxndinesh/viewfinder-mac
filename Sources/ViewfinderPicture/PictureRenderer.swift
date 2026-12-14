// The render context and the scope tap. Context and image options follow OpenCine's
// `MonitorWorkingSpace` (OpenCineApple `MonitorImageCompositor.swift`, Apache-2.0) at revision
// 80247e711f82520f64fb2d35420eba78ca353268; the tap follows the app's former `sampleScopes`.

import CoreGraphics
import CoreImage
import Foundation

/// Runs the picture graph and the scope tap with the monitor's colour handling: camera codes in,
/// unmanaged throughout, out tagged sRGB with the codes unchanged. See docs/picture-parity.md §3–4.
///
/// Core Image contexts are thread safe; use one renderer from one queue at a time anyway, as the
/// app's assist queue does.
public final class PictureRenderer: @unchecked Sendable {
    /// Wider pictures are scaled down to this before any effect runs.
    public static let maxWorkingWidth: CGFloat = 1920

    /// Unmanaged 8-bit context: LUTs and assists work on the camera's encoded codes.
    public static var contextOptions: [CIContextOption: Any] {
        [
            .workingFormat: CIFormat.BGRA8,
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false,
        ]
    }

    /// Camera codes enter with no colour space, so Core Image never linearises them.
    public static var imageOptions: [CIImageOption: Any] { [.colorSpace: NSNull()] }

    /// The tag on processed pictures: the colour space the plain JPEG decode shows in.
    public static var outputColorSpace: CGColorSpace {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    public static func makeContext() -> CIContext {
        CIContext(options: contextOptions)
    }

    public static func sourceImage(jpeg: Data) -> CIImage? {
        guard let image = CIImage(data: jpeg, options: imageOptions),
            image.extent.width >= 1, image.extent.height >= 1
        else { return nil }
        return image
    }

    public static func sourceImage(_ image: CGImage) -> CIImage {
        CIImage(cgImage: image, options: imageOptions)
    }

    public let context: CIContext
    public let maps: PictureMapCache

    /// `context` should be made with ``contextOptions`` (the app may pass one on its Metal device).
    public init(context: CIContext = PictureRenderer.makeContext(), maps: PictureMapCache = PictureMapCache()) {
        self.context = context
        self.maps = maps
    }

    /// The processed picture as a Core Image graph (not yet rendered).
    public func process(_ source: CIImage, effects: PictureEffects) -> CIImage {
        PictureCompositor.apply(
            to: source, effects: effects, maps: maps.maps(for: effects),
            maxWorkingWidth: Self.maxWorkingWidth)
    }

    /// The processed picture, RGBA8 tagged sRGB. Its size is the working size (≤ 1920 wide),
    /// widened by a de-squeeze: use the returned image's own size.
    public func render(_ source: CIImage, effects: PictureEffects) -> CGImage? {
        let product = process(source, effects: effects)
        let bounds = product.extent
        guard bounds.width >= 1, bounds.height >= 1, !bounds.isInfinite else { return nil }
        return context.createCGImage(
            product, from: bounds, format: .RGBA8, colorSpace: Self.outputColorSpace)
    }

    /// The scope tap: the source (never the processed picture) at no more than 200 px wide, as
    /// BGRA with the codes unchanged.
    public func scopeTap(_ source: CIImage) -> TapBuffer? {
        let extent = source.extent
        guard extent.width >= 1, extent.height >= 1, !extent.isInfinite else { return nil }
        let size = ScopeTap.tapSize(for: extent)
        let tap =
            source
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(
                by: CGAffineTransform(
                    scaleX: CGFloat(size.width) / extent.width,
                    y: CGFloat(size.height) / extent.height))
        let rowBytes = size.width * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * size.height)
        bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(
                tap, toBitmap: base, rowBytes: rowBytes,
                bounds: CGRect(x: 0, y: 0, width: size.width, height: size.height),
                format: .BGRA8, colorSpace: nil)
        }
        return TapBuffer(bytes: bytes, width: size.width, height: size.height, bytesPerRow: rowBytes)
    }
}
