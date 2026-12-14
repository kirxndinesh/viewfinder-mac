// Where a point of the camera's picture ends up once `PictureGeometry` has been applied, and
// back. Everything drawn on the picture (AF boxes, the horizon) and every click on it (focus)
// goes through these two functions, so they can never disagree with the compositor.
//
// All points are normalised: 0…1 on each axis, origin top left, y down.

import CoreGraphics
import Foundation

extension PictureGeometry {
    /// How much magnify enlarges the picture: 1 when off. The compositor scales the rect
    /// uniformly to fill the frame (aspect fill), so it is the larger of the two axis ratios.
    public var magnification: Double {
        guard let rect = magnifyRect else { return 1 }
        return Double(max(1 / rect.width, 1 / rect.height))
    }

    /// The point as shown, or nil when magnify leaves it out of view. De-squeeze stretches the
    /// whole picture, so it doesn't move normalised points.
    public func shownPoint(fromSource point: CGPoint) -> CGPoint? {
        var p = flipped(point)
        if let rect = magnifyRect {
            let k = CGFloat(magnification)
            p = CGPoint(x: (p.x - rect.midX) * k + 0.5, y: (p.y - rect.midY) * k + 0.5)
        }
        guard (0...1).contains(p.x), (0...1).contains(p.y) else { return nil }
        return p
    }

    /// The camera's point under a point of the picture as shown. Undoes ``shownPoint(fromSource:)``.
    public func sourcePoint(fromShown point: CGPoint) -> CGPoint {
        var p = point
        if let rect = magnifyRect {
            let k = CGFloat(magnification)
            p = CGPoint(x: (p.x - 0.5) / k + rect.midX, y: (p.y - 0.5) / k + rect.midY)
        }
        return flipped(p)
    }

    /// A size in source units (a box's width and height, normalised) as shown.
    public func shownSize(fromSource size: CGSize) -> CGSize {
        let k = CGFloat(magnification)
        return CGSize(width: size.width * k, height: size.height * k)
    }

    /// A level gauge's roll as shown: one mirror reverses it, two cancel out.
    public func shownRoll(_ degrees: Double) -> Double {
        flipHorizontal != flipVertical ? -degrees : degrees
    }

    /// The magnify rect for `zoom` (2 shows half the width and height) centred on a point of the
    /// camera's picture, kept inside the picture so no edge shows. Nil when `zoom` is 1 or less.
    public static func magnifyRect(
        zoom: Double, centredOn source: CGPoint, flipHorizontal: Bool, flipVertical: Bool
    ) -> CGRect? {
        guard zoom.isFinite, zoom > 1.0001 else { return nil }
        let size = CGFloat(1 / zoom)
        let mirror = PictureGeometry(flipHorizontal: flipHorizontal, flipVertical: flipVertical)
        let centre = mirror.flipped(source)
        func clamp(_ v: CGFloat) -> CGFloat {
            guard v.isFinite else { return 0.5 }
            return min(max(v, size / 2), 1 - size / 2)
        }
        return CGRect(
            x: clamp(centre.x) - size / 2, y: clamp(centre.y) - size / 2, width: size, height: size)
    }

    private func flipped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: flipHorizontal ? 1 - p.x : p.x, y: flipVertical ? 1 - p.y : p.y)
    }
}
