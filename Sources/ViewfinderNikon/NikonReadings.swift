import Foundation
import ViewfinderPTP

/// The camera's settings as last read, decoded for display. Every value is the camera's own report;
/// nothing here is set optimistically by the app. The raw bytes of every property read are kept
/// too, so the full menu and the presets can work with settings no decoder covers.
public struct NikonReadings: Sendable, Equatable {
    public private(set) var raw: [PTPPropertyCode: Data] = [:]

    public init() {}

    // MARK: Exposure

    /// The ISO in use (0xD0B5), or the movie ISO setting (0xD1AA) until that is read.
    public var iso: Int? { integer(NikonCode.effectiveISO, 4) ?? integer(NikonCode.movieISO, 4) }
    public var movieISO: Int? { integer(NikonCode.movieISO, 4) }
    public var isoAuto: Bool? { flag(NikonCode.movieISOAuto) }
    public var shutterMode: NikonShutterMode? {
        integer(NikonCode.shutterMode, 1).flatMap { NikonShutterMode(rawValue: UInt8($0)) }
    }
    public var shutterSpeedRaw: UInt32? { integer(NikonCode.movieShutterSpeed, 4).map(UInt32.init) }
    public var shutterSpeed: String? { shutterSpeedRaw.map(NikonExposureLabels.shutterSpeed) }
    public var shutterAngleRaw: Int32? {
        integer(NikonCode.shutterAngle, 4).map { Int32(truncatingIfNeeded: $0) }
    }
    public var shutterAngle: String? { shutterAngleRaw.map { NikonExposureLabels.shutterAngle(Int64($0)) } }
    /// The shutter as the camera shows it: the angle in angle mode, otherwise the speed.
    public var shutter: String? { shutterMode == .speed ? shutterSpeed : (shutterAngle ?? shutterSpeed) }
    public var shutterLocked: Bool? { flag(NikonCode.shutterLock) }
    public var fNumberRaw: UInt16? { integer(NikonCode.movieFNumber, 2).map(UInt16.init) }
    public var fNumber: String? { fNumberRaw.flatMap(NikonExposureLabels.fNumber) }
    public var exposureMode: String? {
        integer(NikonCode.exposureProgramMode, 2).map { NikonExposureLabels.exposureMode(UInt16($0)) }
    }
    /// Metering offset in sixths of a stop, ±60 = ±10 EV.
    public var exposureIndicatorSixths: Int? {
        integer(NikonCode.exposureIndicator, 1).map { Int(Int8(truncatingIfNeeded: $0)) }
    }
    /// 0 means the meter is lit.
    public var exposureIndicatorLit: Bool? {
        integer(NikonCode.exposureIndicatorLightup, 1).map { $0 == 0 }
    }

    // MARK: White balance

    public var whiteBalanceRaw: UInt16? { integer(NikonCode.movieWhiteBalance, 2).map(UInt16.init) }
    public var whiteBalance: String? { whiteBalanceRaw.map(NikonWhiteBalance.label) }
    public var kelvin: Int? { integer(NikonCode.movieWBKelvin, 2) }
    /// "5600K" in colour-temperature mode, otherwise the mode's name.
    public var whiteBalanceLabel: String? {
        if whiteBalanceRaw == NikonWhiteBalance.colourTemperature, let kelvin { return "\(kelvin)K" }
        return whiteBalance
    }
    /// The fine-tune of the current mode, if it was read.
    public var whiteBalanceTune: (amberBlue: Int, greenMagenta: Int)? {
        guard let mode = whiteBalanceRaw, let code = NikonWhiteBalance.movieTuneProperty(forMode: mode),
            let value = integer(code, 2)
        else { return nil }
        return NikonWhiteBalance.tuneCells(UInt16(value))
    }

    // MARK: Recording format

    public var screenSize: NikonScreenSize? { integer64(NikonCode.screenSize).map(NikonScreenSize.init) }
    public var resolution: String? { screenSize?.resolutionLabel }
    public var framesPerSecond: Int? { screenSize?.framesPerSecond }
    public var fileType: NikonFileType? {
        integer(NikonCode.fileType, 4).map { NikonFileType(raw: UInt32($0)) }
    }
    /// The tone the current codec records with.
    public var tone: NikonTone? {
        guard let fileType else { return nil }
        if let fixed = fileType.fixedTone { return fixed }
        return fileType.toneProperty.flatMap { integer($0, 1) }.map { NikonTone(raw: UInt8($0)) }
    }
    /// "6K 6048×3402 · 25p · H.265 10-bit"
    public var formatLabel: String {
        [screenSize?.label, fileType?.label].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Focus

    public var focusModeRaw: UInt8? { integer(NikonCode.movieFocusMode, 1).map(UInt8.init) }
    public var focusMode: String? { focusModeRaw.map(NikonFocusLabels.movieFocusMode) }
    public var isManualFocus: Bool { focusModeRaw == 3 || focusModeRaw == 4 }
    public var afAreaRaw: UInt16? { integer(NikonCode.afArea, 2).map(UInt16.init) }
    public var afArea: String? { afAreaRaw.map(NikonFocusLabels.areaMode) }
    public var subjectDetection: String? {
        integer(NikonCode.subjectDetection, 1).map { NikonFocusLabels.subject(UInt8($0)) }
    }
    /// Millimetres, from 0x5008 (mm × 100).
    public var focalLength: Double? { integer(NikonCode.focalLength, 4).map { Double($0) / 100 } }

    // MARK: Audio and stabilisation

    public var audioInput: String? { integer(NikonCode.audioInput, 1).map { NikonAudioLabels.input(UInt8($0)) } }
    public var audioSensitivity: String? {
        integer(NikonCode.audioSensitivity, 1).map { NikonAudioLabels.sensitivity(UInt8($0)) }
    }
    public var microphone: String? { integer(NikonCode.microphone, 1).map { NikonAudioLabels.microphone(UInt8($0)) } }
    public var windFilter: Bool? { flag(NikonCode.windFilter) }
    public var attenuator: Bool? { flag(NikonCode.attenuator) }
    public var float32Audio: Bool? { flag(NikonCode.float32Audio) }
    public var vibrationReduction: String? { integer(NikonCode.movieVR, 1).map { NikonVRLabels.movieVR(UInt8($0)) } }
    public var electronicVR: Bool? { flag(NikonCode.electronicVR) }

    // MARK: Body

    public var battery: NikonBattery? { integer(NikonCode.battery, 1).map { NikonBattery(raw: UInt8($0)) } }
    public var onExternalPower: Bool? { flag(NikonCode.acPower) }
    public var warningBits: UInt64? { integer64(NikonCode.warningStatus, width: raw[NikonCode.warningStatus]?.count ?? 1) }
    /// 0 photo, 1 video (0xD1A6).
    public var isVideoMode: Bool? { integer(NikonCode.liveViewSelector, 1).map { $0 == 1 } }

    // MARK: Updating

    public func applying(_ code: PTPPropertyCode, _ data: Data) -> NikonReadings {
        var copy = self
        copy.raw[code] = data
        return copy
    }

    public mutating func apply(_ code: PTPPropertyCode, _ data: Data) {
        raw[code] = data
    }

    // MARK: Decoding helpers

    /// A little-endian integer from the first `width` bytes of a property's value.
    public func integer(_ code: PTPPropertyCode, _ width: Int) -> Int? {
        guard let data = raw[code] else { return nil }
        return littleEndian(data, width: width).map { Int(truncatingIfNeeded: $0) }
    }

    func integer64(_ code: PTPPropertyCode, width: Int = 8) -> UInt64? {
        guard let data = raw[code] else { return nil }
        return littleEndian(data, width: min(max(width, 1), 8))
    }

    func flag(_ code: PTPPropertyCode) -> Bool? {
        integer(code, 1).map { $0 != 0 }
    }
}
