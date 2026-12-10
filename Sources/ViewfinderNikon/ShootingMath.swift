// On-set arithmetic: depth of field, exposure, flicker-free shutters, recording time, crop
// factor, panning speed and lens coverage. Pure functions, no camera traffic.
//
// The ZR's image areas come from Nikon's published specifications (ZR Reference Guide,
// "Specifications": sensor 35.9 × 23.9 mm; FX stills 6048 × 4032, DX stills 3984 × 2656,
// RAW video 6048 × 3402, 4032 × 2268 and 3984 × 2240;
// https://onlinemanual.nikonimglib.com/zr/en/15-08.html). Millimetre sizes are derived from
// those: 35.9 mm across 6048 pixels gives the pixel pitch. Recording sizes Nikon scales from an
// area (5.4K, 4K UHD, 1080p) use that area's size.

import Foundation

/// A part of the ZR's sensor a picture is taken from.
public enum ZRImageArea: String, CaseIterable, Identifiable, Sendable {
    /// 6048 × 3402 RAW; 5.4K, 4K UHD and 1080p in FX.
    case fxVideo
    /// 3984 × 2240 RAW; 4K UHD in DX.
    case dxVideo
    /// 4032 × 2268 RAW.
    case raw4032
    /// FX stills, 6048 × 4032: the whole sensor.
    case fxStills
    /// DX stills, 3984 × 2656.
    case dxStills

    public var id: Self { self }

    public var pixels: (width: Int, height: Int) {
        switch self {
        case .fxVideo: (6048, 3402)
        case .dxVideo: (3984, 2240)
        case .raw4032: (4032, 2268)
        case .fxStills: (6048, 4032)
        case .dxStills: (3984, 2656)
        }
    }

    public var label: String {
        switch self {
        case .fxVideo: "FX video (6K, 5.4K, 4K UHD, 1080p)"
        case .dxVideo: "DX video (3984 × 2240 RAW, 4K UHD DX)"
        case .raw4032: "4032 × 2268 RAW"
        case .fxStills: "FX stills (whole sensor)"
        case .dxStills: "DX stills"
        }
    }

    /// Millimetres.
    public var width: Double { Double(pixels.width) * ShootingMath.pixelPitch }
    public var height: Double { Double(pixels.height) * ShootingMath.pixelPitch }
    public var diagonal: Double { (width * width + height * height).squareRoot() }

    /// The area a recording's frame size and Nikon's area setting come from. Nil when unknown.
    public static func forRecording(width: Int, height: Int, dx: Bool) -> ZRImageArea {
        if width == 4032 && height == 2268 { return .raw4032 }
        if dx || (width == 3984 && height == 2240) { return .dxVideo }
        return .fxVideo
    }
}

public enum ShootingMath {
    /// Nikon's published sensor width and FX stills width.
    public static let sensorWidth = 35.9
    public static let sensorHeight = 23.9
    public static let sensorPixelsWide = 6048
    /// Millimetres per pixel.
    public static var pixelPitch: Double { sensorWidth / Double(sensorPixelsWide) }
    /// The reference 35 mm full frame (36 × 24 mm) that crop factors and equivalents compare to.
    public static let fullFrameWidth = 36.0
    public static let fullFrameDiagonal = (36.0 * 36.0 + 24.0 * 24.0).squareRoot()

    // MARK: Depth of field

    public struct DepthOfField: Equatable, Sendable {
        /// Millimetres from the sensor.
        public var near: Double
        /// Nil is infinity.
        public var far: Double?
        public var hyperfocal: Double
        /// Nil is infinite.
        public var total: Double? { far.map { $0 - near } }
    }

    /// The usual circle of confusion for an area: its diagonal / 1500 (0.029 mm for full frame).
    public static func circleOfConfusion(for area: ZRImageArea) -> Double {
        area.diagonal / 1500
    }

    /// Thin-lens depth of field. Lengths in millimetres; `distance` is to the subject.
    public static func depthOfField(
        focalLength f: Double, aperture n: Double, distance s: Double, circleOfConfusion c: Double
    ) -> DepthOfField? {
        guard f > 0, n > 0, c > 0, s > f, [f, n, s, c].allSatisfy(\.isFinite) else { return nil }
        let h = f * f / (n * c) + f
        let near = s * (h - f) / (h + s - 2 * f)
        let far: Double? = s < h ? s * (h - f) / (h - s) : nil
        return DepthOfField(near: near, far: far, hyperfocal: h)
    }

    // MARK: Exposure

    public static func seconds(shutterAngle: Double, framesPerSecond: Double) -> Double {
        shutterAngle / 360 / framesPerSecond
    }

    public static func shutterAngle(seconds: Double, framesPerSecond: Double) -> Double {
        seconds * framesPerSecond * 360
    }

    /// Stops of light an ND filter takes away, from its optical density (ND 0.9 = 3 stops).
    public static func stops(opticalDensity: Double) -> Double { opticalDensity / log10(2) }

    /// EV at ISO 100 for a setting: 0 is f/1 for 1 s at ISO 100.
    public static func exposureValue(aperture: Double, seconds: Double, iso: Double, ndStops: Double = 0) -> Double {
        log2(aperture * aperture / seconds) - log2(iso / 100) + ndStops
    }

    /// The shutter time that keeps the same exposure after aperture, ISO or ND change.
    public static func equivalentSeconds(
        seconds t: Double, aperture n1: Double, iso iso1: Double, ndStops nd1: Double,
        toAperture n2: Double, iso iso2: Double, ndStops nd2: Double
    ) -> Double {
        t * (n2 * n2) / (n1 * n1) * (iso1 / iso2) * pow(2, nd2 - nd1)
    }

    // MARK: Flicker

    /// Shutter times free of flicker from lights on `mainsHertz` mains: whole cycles of the light,
    /// which pulses at twice the mains frequency. Longest first is not implied; ascending.
    public static func flickerFreeSeconds(mainsHertz: Double, longest: Double) -> [Double] {
        guard mainsHertz > 0, longest > 0 else { return [] }
        let cycle = 1 / (2 * mainsHertz)
        return stride(from: 1, through: Int(longest / cycle + 1e-9), by: 1).map { Double($0) * cycle }
    }

    /// Flicker-free shutter angles at a frame rate, up to 360°.
    public static func flickerFreeAngles(framesPerSecond: Double, mainsHertz: Double) -> [Double] {
        guard framesPerSecond > 0 else { return [] }
        return flickerFreeSeconds(mainsHertz: mainsHertz, longest: 1 / framesPerSecond)
            .map { shutterAngle(seconds: $0, framesPerSecond: framesPerSecond) }
    }

    /// True when `seconds` is a whole number of light cycles (within 0.5%).
    public static func isFlickerFree(seconds: Double, mainsHertz: Double) -> Bool {
        let cycles = seconds * 2 * mainsHertz
        return cycles >= 0.995 && abs(cycles - cycles.rounded()) <= 0.005 * cycles
    }

    // MARK: Recording time

    /// Minutes of recording in `gigabytes` (10⁹ bytes, as cards are sold) at `megabitsPerSecond`.
    public static func recordingMinutes(gigabytes: Double, megabitsPerSecond: Double) -> Double {
        guard megabitsPerSecond > 0 else { return 0 }
        return gigabytes * 8_000 / megabitsPerSecond / 60
    }

    public static func gigabytes(minutes: Double, megabitsPerSecond: Double) -> Double {
        minutes * 60 * megabitsPerSecond / 8_000
    }

    // MARK: Crop factor and angle of view

    /// Against 36 mm full frame, by width: what matters when comparing framing of 16:9 video.
    public static func cropFactor(_ area: ZRImageArea) -> Double { fullFrameWidth / area.width }

    /// Against 36 × 24 mm, by diagonal: the figure lens makers quote.
    public static func diagonalCropFactor(_ area: ZRImageArea) -> Double { fullFrameDiagonal / area.diagonal }

    /// Degrees, for a lens focused at infinity.
    public static func angleOfView(focalLength: Double, across millimetres: Double) -> Double {
        2 * atan(millimetres / (2 * focalLength)) * 180 / .pi
    }

    // MARK: Panning

    /// The fastest pan, in degrees per second, that keeps an object at least `secondsToCross` to
    /// cross the frame at 24 fps. The allowance grows with the frame rate (less movement per
    /// frame). A rule of thumb, not a standard: `secondsToCross` is the operator's to set.
    public static func panningDegreesPerSecond(
        focalLength: Double, area: ZRImageArea, framesPerSecond: Double, secondsToCross: Double = 7
    ) -> Double {
        guard focalLength > 0, secondsToCross > 0, framesPerSecond > 0 else { return 0 }
        return angleOfView(focalLength: focalLength, across: area.width) / secondsToCross * framesPerSecond / 24
    }

    // MARK: Lens coverage

    /// How much of the area's diagonal a lens's image circle covers: 1 or more is full coverage.
    public static func coverage(imageCircle: Double, area: ZRImageArea) -> Double {
        guard area.diagonal > 0 else { return 0 }
        return imageCircle / area.diagonal
    }
}
