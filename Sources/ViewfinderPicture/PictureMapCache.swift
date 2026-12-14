// Cube cache for the effects. Bounded like OpenCine's `MonitorFalseColorMapper` store
// (OpenCineApple, Apache-2.0, revision 80247e711f82520f64fb2d35420eba78ca353268), but built
// synchronously.

import Foundation

/// Builds and keeps the cubes the effects need: false-colour paint/weight (64³) and the
/// broadcast-safe excess cube (33³). A build runs on the calling thread the first time a key is
/// asked for (call from the render queue, not the main thread), or ahead of time with
/// ``warm(for:)``. Thread safe.
public final class PictureMapCache: @unchecked Sendable {
    /// Bounded: an operator flips between a few scales.
    public static let maximumEntries = 6

    private struct FalseColourKey: Hashable {
        var scale: FalseColourScale
        var transfer: PictureTransfer
        var clipByte: Int
    }

    private struct BroadcastKey: Hashable {
        var rule: BroadcastSafeRule
        /// The transfer whose generated look is baked in, or nil.
        var look: PictureTransfer?
    }

    private let lock = NSLock()
    private var falseColour: [FalseColourKey: FalseColourMaps] = [:]
    private var falseColourOrder: [FalseColourKey] = []
    private var broadcast: [BroadcastKey: PackedLUT] = [:]
    private let warmQueue = DispatchQueue(label: "viewfinder.picture.maps", qos: .userInitiated)

    public init() {}

    /// The cubes `effects` needs: nil for an effect that is off.
    public func maps(for effects: PictureEffects) -> PictureMaps {
        var maps = PictureMaps()
        if effects.falseColour {
            maps.falseColour = falseColourMaps(
                scale: effects.falseColourScale, transfer: effects.transfer,
                clipByte: effects.clipByte)
        }
        if effects.broadcastSafe {
            maps.broadcastSafe = broadcastSafeCube(
                rule: effects.broadcastSafeRule, measuring: effects.transfer,
                hasLUT: effects.lut != nil)
        }
        return maps
    }

    /// Builds what `effects` needs on a background queue, so the first frame doesn't wait.
    public func warm(for effects: PictureEffects) {
        warmQueue.async { [self] in _ = maps(for: effects) }
    }

    public func falseColourMaps(scale: FalseColourScale, transfer: PictureTransfer, clipByte: Int)
        -> FalseColourMaps
    {
        let key = FalseColourKey(scale: scale, transfer: transfer, clipByte: clipByte)
        lock.lock()
        if let hit = falseColour[key] {
            falseColourOrder.removeAll { $0 == key }
            falseColourOrder.append(key)
            lock.unlock()
            return hit
        }
        lock.unlock()
        // Built outside the lock; a racing duplicate build is harmless.
        let built = FalseColourMaps(scale: scale, transfer: transfer, clipByte: clipByte)
        lock.lock()
        defer { lock.unlock() }
        if falseColour.updateValue(built, forKey: key) == nil { falseColourOrder.append(key) }
        while falseColourOrder.count > Self.maximumEntries {
            falseColour[falseColourOrder.removeFirst()] = nil
        }
        return built
    }

    /// The excess cube for a rule. With no LUT on a log transfer, the generated display look is
    /// baked in, so the Rec.709 picture is what gets measured.
    public func broadcastSafeCube(rule: BroadcastSafeRule, measuring transfer: PictureTransfer, hasLUT: Bool)
        -> PackedLUT
    {
        let look = hasLUT ? nil : transfer.displayLook
        let key = BroadcastKey(rule: rule, look: look == nil ? nil : transfer)
        lock.lock()
        if let hit = broadcast[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let built = BroadcastSafe.cube(rule: rule, look: look)
        lock.lock()
        defer { lock.unlock() }
        broadcast[key] = built
        return built
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        falseColour = [:]
        falseColourOrder = []
        broadcast = [:]
    }
}
