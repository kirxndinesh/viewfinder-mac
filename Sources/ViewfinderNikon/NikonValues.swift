import Foundation
import ViewfinderPTP

// How Nikon encodes the values of the settings Viewfinder shows. Every table here comes from
// docs/protocol-notes.md §10 and §15, where each row carries its evidence; most are marked
// verify-on-HW. A value a table doesn't know is shown as the camera's own number, never guessed.

/// Little-endian unsigned integer from the first `width` bytes.
func littleEndian(_ data: Data, width: Int) -> UInt64? {
    guard data.count >= width else { return nil }
    var value: UInt64 = 0
    for index in 0..<width {
        value |= UInt64(data[data.startIndex + index]) << (8 * UInt64(index))
    }
    return value
}

/// The camera's number, for a value no table names.
public func nikonRawLabel(_ value: UInt64) -> String {
    value > 9 ? String(format: "0x%llX", value) : String(value)
}

// MARK: Recording format

/// MovScreenSize 0xD0A0: width in bits 63–48, height in 47–32, frame rate in 23–16. The other
/// bits are kept untouched when writing; only values the camera lists are ever written.
public struct NikonScreenSize: Sendable, Hashable {
    public let raw: UInt64
    public var width: Int { Int((raw >> 48) & 0xFFFF) }
    public var height: Int { Int((raw >> 32) & 0xFFFF) }
    public var framesPerSecond: Int { Int((raw >> 16) & 0xFF) }

    public init(raw: UInt64) { self.raw = raw }

    public init(width: Int, height: Int, framesPerSecond: Int) {
        raw = UInt64(width & 0xFFFF) << 48 | UInt64(height & 0xFFFF) << 32 | UInt64(framesPerSecond & 0xFF) << 16
    }

    /// "5376×3024", with the name Nikon gives the size ("5.4K") in front where it gives one. The
    /// RAW sizes 4032×2268 and 3984×2240 have no name in the manual, only FX or DX.
    public var resolutionLabel: String {
        let name: String? =
            switch (width, height) {
            case (6048, 3402): "6K"
            case (5376, 3024): "5.4K"
            case (4096, 2160): "4K DCI"
            case (3840, 2160): "4K UHD"
            case (1920, 1080): "Full HD"
            default: nil
            }
        return [name, "\(width)×\(height)"].compactMap { $0 }.joined(separator: " ")
    }

    /// The rate as the ZR's manual writes it: 23.976p, 29.97p, 59.94p, 119.88p and 239.76p, with
    /// 25p, 50p, 100p and 200p as they are. The manual (Specifications, and "Frame size and rate")
    /// lists no whole 24, 30, 60, 120 or 240 fps, so the rate byte is read as standing for the
    /// fractional rate whether the body stores the whole number or the one below it. How the body
    /// stores those rates is unverified until a ZR is probed.
    public var rateLabel: String {
        switch framesPerSecond {
        case 23, 24: "23.976p"
        case 29, 30: "29.97p"
        case 59, 60: "59.94p"
        case 119, 120: "119.88p"
        case 239, 240: "239.76p"
        default: "\(framesPerSecond)p"
        }
    }

    /// The rate in frames per second for timing maths: 24 is taken as 24000/1001, as the label is.
    public var exactFramesPerSecond: Double {
        let whole: Int? =
            switch framesPerSecond {
            case 23, 24: 24
            case 29, 30: 30
            case 59, 60: 60
            case 119, 120: 120
            case 239, 240: 240
            default: nil
            }
        return whole.map { Double($0) * 1000 / 1001 } ?? Double(framesPerSecond)
    }

    public var label: String { "\(resolutionLabel) · \(rateLabel)" }

    /// The manual's image area for the RAW sizes: 6048×3402 and 4032×2268 are FX, 3984×2240 is
    /// DX, whatever Choose image area says. 5.4K is FX too. Other sizes follow the image area
    /// setting, so nothing is claimed for them.
    public var cropLabel: String? {
        switch (width, height) {
        case (6048, 3402), (5376, 3024), (4032, 2268): "FX"
        case (3984, 2240): "DX"
        default: nil
        }
    }

    var sizeKey: Int { width << 16 | height }
}

/// The frame sizes and rates the camera lists for its current codec, for menus that pick one at a
/// time. Every choice is one of the listed raw values, written exactly as listed: an unlisted
/// pair such as 6K at 60 fps makes the body drop the connection.
public struct NikonRecordingFormats: Sendable {
    public let listed: [NikonScreenSize]

    public init(_ listed: [NikonScreenSize]) { self.listed = listed }

    /// Each frame size once, in the order the camera lists them.
    public var sizes: [NikonScreenSize] {
        var seen = Set<Int>()
        return listed.filter { seen.insert($0.sizeKey).inserted }
    }

    /// The listed values at `size`'s frame size, in the camera's order.
    public func rates(at size: NikonScreenSize) -> [NikonScreenSize] {
        listed.filter { $0.sizeKey == size.sizeKey }
    }

    /// The menu's name for a listed rate. Where the camera lists a whole rate next to the one
    /// below it (24 and 23), the whole one is shown as whole ("24p"). Where two listed values at
    /// one size would still read the same, such as a slow-motion mode, the value's low bits
    /// follow in hex, so no two entries look alike.
    public func rateLabel(_ value: NikonScreenSize) -> String {
        let siblings = rates(at: value)
        func base(_ item: NikonScreenSize) -> String {
            let fps = item.framesPerSecond
            let whole = [24, 30, 60, 120, 240].contains(fps)
            if whole, siblings.contains(where: { $0.framesPerSecond == fps - 1 }) { return "\(fps)p" }
            return item.rateLabel
        }
        let label = base(value)
        let twins = siblings.filter { base($0) == label }
        guard twins.count > 1 else { return label }
        return "\(label) · " + String(format: "0x%08llX", value.raw & 0xFFFF_FFFF)
    }

    /// The listed value to write for a new frame size, keeping `current`'s rate where that size
    /// lists it, otherwise the nearest rate it does list (the lower one on a tie).
    public func value(forSize size: NikonScreenSize, keeping current: NikonScreenSize?) -> NikonScreenSize? {
        let options = rates(at: size)
        guard let current else { return options.first }
        if let same = options.first(where: { $0.raw & 0xFFFF_FFFF == current.raw & 0xFFFF_FFFF }) { return same }
        if let same = options.first(where: { $0.framesPerSecond == current.framesPerSecond }) { return same }
        return options.min { a, b in
            let da = abs(a.exactFramesPerSecond - current.exactFramesPerSecond)
            let db = abs(b.exactFramesPerSecond - current.exactFramesPerSecond)
            return da == db ? a.exactFramesPerSecond < b.exactFramesPerSecond : da < db
        }
    }

    /// The rate menu's groups: the current frame size first, then every other size the camera
    /// lists, so each listed rate can be reached from one menu.
    public func rateGroups(current: NikonScreenSize?) -> [RateGroup] {
        var ordered = sizes
        if let current, let index = ordered.firstIndex(where: { $0.sizeKey == current.sizeKey }) {
            ordered.insert(ordered.remove(at: index), at: 0)
        }
        return ordered.map { RateGroup(size: $0, rates: rates(at: $0)) }
    }

    /// One frame size and the listed values at it.
    public struct RateGroup: Sendable, Identifiable {
        public let size: NikonScreenSize
        public let rates: [NikonScreenSize]
        public var id: UInt64 { size.raw }
    }
}

/// MovFileType 0xD0AF: codec in bits 23–16, bit depth in 15–8, container in 7–0.
public struct NikonFileType: Sendable, Hashable {
    public enum Codec: Sendable, Hashable {
        case h264, h265, nRAW, proRes422HQ, proResRAWHQ, r3dNE
        case other(UInt8)

        init(_ byte: UInt8) {
            self =
                switch byte {
                case 0x00: .h264
                case 0x01: .h265
                case 0x02: .nRAW
                case 0x10: .proRes422HQ
                case 0x11: .proResRAWHQ
                case 0x31: .r3dNE
                default: .other(byte)
                }
        }

        public var label: String {
            switch self {
            case .h264: "H.264"
            case .h265: "H.265"
            case .nRAW: "N-RAW"
            case .proRes422HQ: "ProRes 422 HQ"
            case .proResRAWHQ: "ProRes RAW HQ"
            case .r3dNE: "R3D NE"
            case .other(let byte): String(format: "Codec 0x%02X", byte)
            }
        }

        public var isRAW: Bool { self == .nRAW || self == .proResRAWHQ || self == .r3dNE }
    }

    public let raw: UInt32
    public var codec: Codec { Codec(UInt8((raw >> 16) & 0xFF)) }
    public var bitDepth: Int { Int((raw >> 8) & 0xFF) }
    public var container: String {
        switch raw & 0xFF {
        case 0: "MOV"
        case 1: "MP4"
        case 2: "NEV"
        case 3: "R3D"
        default: String(format: "0x%02X", raw & 0xFF)
        }
    }

    public init(raw: UInt32) { self.raw = raw }

    /// "H.265 10-bit", "N-RAW 12-bit". RAW codecs name their depth too; the camera's list is the
    /// judge of which pairs exist.
    public var label: String {
        bitDepth > 0 ? "\(codec.label) \(bitDepth)-bit" : codec.label
    }

    /// The tone property for this codec family (§10.8). Nil where the codec has no choice:
    /// 8-bit codecs record SDR and R3D always records Log3G10 (§10.9).
    public var toneProperty: PTPPropertyCode? {
        if bitDepth > 0, bitDepth <= 8 { return nil }
        switch codec {
        case .proRes422HQ: return NikonCode.toneProRes
        case .h265: return NikonCode.toneH265
        case .nRAW: return NikonCode.toneNRAW
        case .proResRAWHQ: return NikonCode.toneProResRAW
        default: return nil
        }
    }

    /// The tone the codec records when it offers no choice.
    public var fixedTone: NikonTone? {
        if codec == .r3dNE { return .log3G10 }
        if toneProperty == nil { return .sdr }
        return nil
    }
}

/// Movie tone, one property per codec family: 0 SDR, 1 N-Log, 2 HLG. Log3G10 is R3D's own.
public enum NikonTone: Sendable, Hashable {
    case sdr, nLog, hlg, log3G10
    case other(UInt8)

    public init(raw: UInt8) {
        self =
            switch raw {
            case 0: .sdr
            case 1: .nLog
            case 2: .hlg
            default: .other(raw)
            }
    }

    public var raw: UInt8? {
        switch self {
        case .sdr: 0
        case .nLog: 1
        case .hlg: 2
        case .log3G10: nil
        case .other(let value): value
        }
    }

    public var label: String {
        switch self {
        case .sdr: "SDR"
        case .nLog: "N-Log"
        case .hlg: "HLG"
        case .log3G10: "Log3G10"
        case .other(let value): "Tone \(value)"
        }
    }
}

// MARK: Exposure

public enum NikonShutterMode: UInt8, Sendable {
    case speed = 1
    case angle = 2
}

public enum NikonExposureLabels {
    /// MovieShutterSpeed 0xD1A8 and stills 0xD100: numerator in the high 16 bits, denominator in
    /// the low 16. "1/50", "1/8000", "2\"", "1.3\"".
    public static func shutterSpeed(_ raw: UInt32) -> String {
        switch raw {
        case 0xFFFF_FFFF: return "Bulb"
        case 0xFFFF_FFFE: return "X-sync"
        case 0xFFFF_FFFD: return "Time"
        default: break
        }
        let numerator = Int(raw >> 16)
        let denominator = Int(raw & 0xFFFF)
        guard numerator > 0, denominator > 0 else { return nikonRawLabel(UInt64(raw)) }
        if numerator == 1, denominator > 1 { return "1/\(denominator)" }
        let seconds = Double(numerator) / Double(denominator)
        if seconds >= 1 {
            let text = seconds == seconds.rounded() ? String(Int(seconds)) : String(format: "%.1f", seconds)
            return text + "\""
        }
        return "1/\(Int((1 / seconds).rounded()))"
    }

    /// MovieShutterAngle 0x1D075: degrees × 100.
    public static func shutterAngle(_ raw: Int64) -> String {
        let degrees = Double(raw) / 100
        return (degrees == degrees.rounded() ? String(Int(degrees)) : String(format: "%.1f", degrees)) + "°"
    }

    /// MovieFNumber 0xD1A9 and FNumber 0x5007: f × 100; 0xFFFF means no aperture reported.
    public static func fNumber(_ raw: UInt16) -> String? {
        guard raw != 0xFFFF, raw != 0 else { return nil }
        let value = Double(raw) / 100
        return value >= 10 ? String(format: "f/%.0f", value) : String(format: "f/%.1f", value)
    }

    /// ExposureProgramMode 0x500E.
    public static func exposureMode(_ raw: UInt16) -> String {
        switch raw {
        case 1: "M"
        case 2: "P"
        case 3: "A"
        case 4: "S"
        case 0x8010: "Auto"
        case 0x8050: "U1"
        case 0x8051: "U2"
        case 0x8052: "U3"
        case 0x8053: "U4"
        case 0x8011...0x8019: "Scene"
        default: nikonRawLabel(UInt64(raw))
        }
    }
}

// MARK: White balance

public enum NikonWhiteBalance {
    /// MovieWhiteBalance 0xD23A and WhiteBalance 0x5005 (§10.3), in Nikon's menu wording.
    public static func label(_ raw: UInt16) -> String {
        switch raw {
        case 0x0002: "Auto"
        case 0x0004: "Direct sunlight"
        case 0x0005: "Fluorescent"
        case 0x0006: "Incandescent"
        case 0x0007: "Flash"
        case 0x8010: "Cloudy"
        case 0x8011: "Shade"
        case 0x8012: "Choose color temperature"
        case 0x8013: "Preset manual"
        case 0x8016: "Natural light auto"
        default: nikonRawLabel(UInt64(raw))
        }
    }

    public static let colourTemperature: UInt16 = 0x8012

    /// The movie fine-tune property for a white-balance mode, if the mode has one.
    public static func movieTuneProperty(forMode raw: UInt16) -> PTPPropertyCode? {
        let code: UInt32? =
            switch raw {
            case 0x0002: 0xD212
            case 0x0006: 0xD213
            case 0x0005: 0xD215
            case 0x0004: 0xD216
            case 0x8010: 0xD218
            case 0x8011: 0xD219
            case 0x8012: 0xD21B
            case 0x8016: 0xD23C
            default: nil
            }
        return code.map { PTPPropertyCode($0) }
    }

    public static let movieTuneProperties: Set<PTPPropertyCode> = Set(
        [UInt32]([0xD212, 0xD213, 0xD215, 0xD216, 0xD218, 0xD219, 0xD21B, 0xD23C]).map { PTPPropertyCode($0) })

    /// Fine-tune grid: value = row × 100 + column × 2, rows 0–12 green→magenta, columns 0–12
    /// blue→amber, centre 612. Returned as steps from the centre: amber–blue −6…6 (positive is
    /// amber) and green–magenta −6…6 (positive is magenta).
    public static func tuneCells(_ raw: UInt16) -> (amberBlue: Int, greenMagenta: Int)? {
        let row = Int(raw) / 100
        let column2 = Int(raw) % 100
        guard (0...12).contains(row), column2 % 2 == 0, (0...12).contains(column2 / 2) else { return nil }
        return (column2 / 2 - 6, row - 6)
    }

    public static func tuneValue(amberBlue: Int, greenMagenta: Int) -> UInt16? {
        let column = amberBlue + 6
        let row = greenMagenta + 6
        guard (0...12).contains(column), (0...12).contains(row) else { return nil }
        return UInt16(row * 100 + column * 2)
    }

    /// Labels for one cell in Nikon's notation: A–B in 0.5 steps, G–M in 0.25 steps.
    public static func tuneLabel(amberBlue: Int, greenMagenta: Int) -> String {
        func axis(_ steps: Int, _ size: Double, _ positive: String, _ negative: String) -> String {
            guard steps != 0 else { return "0" }
            let value = Double(abs(steps)) * size
            let text = value == value.rounded() ? String(Int(value)) : String(format: "%g", value)
            return (steps > 0 ? positive : negative) + text
        }
        return axis(amberBlue, 0.5, "A", "B") + ", " + axis(greenMagenta, 0.25, "M", "G")
    }
}

// MARK: Focus

public enum NikonFocusLabels {
    /// MovieFocusMode 0xD1FA. 3 is MF set by turning the ring; write 4 to choose MF.
    public static func movieFocusMode(_ raw: UInt8) -> String {
        switch raw {
        case 0: "AF-S"
        case 1: "AF-C"
        case 2: "AF-F"
        case 3, 4: "MF"
        default: nikonRawLabel(UInt64(raw))
        }
    }

    /// MovieFocusMeteringMode 0xD1F8 (AF-area mode), and the stills extras (§10.7).
    public static func areaMode(_ raw: UInt16) -> String {
        switch raw {
        case 0x8010: "Single-point AF"
        case 0x8011: "Auto-area AF"
        case 0x8018: "Wide-area AF (S)"
        case 0x8019: "Wide-area AF (L)"
        case 0x801E: "Wide-area AF (C1)"
        case 0x801F: "Wide-area AF (C2)"
        case 0x8033: "Subject-tracking AF"
        case 0x0002: "Dynamic-area AF (S)"
        case 0x8012: "3D-tracking"
        case 0x8013: "Dynamic-area AF (M)"
        case 0x8014: "Dynamic-area AF (L)"
        case 0x8017: "Pinpoint AF"
        default: nikonRawLabel(UInt64(raw))
        }
    }

    /// Subject detection 0x1D006 (movie) and 0x1D005 (stills).
    public static func subject(_ raw: UInt8) -> String {
        switch raw {
        case 0: "Off"
        case 1: "Auto"
        case 2: "People"
        case 3: "Animal"
        case 4: "Vehicle"
        case 5: "Birds"
        case 6: "Airplanes"
        default: nikonRawLabel(UInt64(raw))
        }
    }

    /// Stills focus mode 0xD061.
    public static func stillFocusMode(_ raw: UInt8) -> String {
        switch raw {
        case 0: "AF-S"
        case 1: "AF-C"
        case 4: "MF"
        case 5: "AF-A"
        default: nikonRawLabel(UInt64(raw))
        }
    }
}

// MARK: Audio and stabilisation

public enum NikonAudioLabels {
    /// MovMicrophone 0xD0A2.
    public static func microphone(_ raw: UInt8) -> String {
        switch raw {
        case 0: "Auto"
        case 1: "High"
        case 2: "Medium"
        case 3: "Low"
        case 4: "Microphone off"
        default: nikonRawLabel(UInt64(raw))
        }
    }

    /// AudioInputSelection 0x1D04D.
    public static func input(_ raw: UInt8) -> String {
        switch raw {
        case 1: "Microphone"
        case 2: "Line"
        default: nikonRawLabel(UInt64(raw))
        }
    }

    /// Audio input sensitivity 0x1D070: 0xFF Auto, otherwise 1–20.
    public static func sensitivity(_ raw: UInt8) -> String {
        raw == 0xFF ? "Auto" : String(raw)
    }
}

public enum NikonVRLabels {
    /// MovieVR 0xD1F9.
    public static func movieVR(_ raw: UInt8) -> String {
        switch raw {
        case 0: "Off"
        case 1: "On"
        case 2: "Sport"
        default: nikonRawLabel(UInt64(raw))
        }
    }
}

// MARK: Power

/// BatteryLevel 0x5001 (§15.2). The ZR reports 1, 20, 40, 60, 80 and 100.
public enum NikonBattery: Sendable, Equatable {
    case unknown
    /// Blinking on the body; the shutter is disabled.
    case critical
    case bars(Int)

    public init(raw: UInt8) {
        switch raw {
        case 0: self = .unknown
        case 1: self = .critical
        default: self = .bars(min(5, Int((Double(raw) / 20).rounded(.up))))
        }
    }

    public var label: String {
        switch self {
        case .unknown: "Battery unknown"
        case .critical: "Battery critical"
        case .bars(let count): "\(count) of 5 bars"
        }
    }
}

// MARK: Codes

/// Property codes Viewfinder reads by name. Names follow docs/protocol-notes.md §10.
public enum NikonCode {
    public static let battery = PTPPropertyCode(0x5001)
    public static let stillWhiteBalance = PTPPropertyCode(0x5005)
    public static let stillFNumber = PTPPropertyCode(0x5007)
    public static let focalLength = PTPPropertyCode(0x5008)
    public static let exposureProgramMode = PTPPropertyCode(0x500E)
    public static let exposureBias = PTPPropertyCode(0x5010)
    public static let dateTime = PTPPropertyCode(0x5011)
    public static let stillCaptureMode = PTPPropertyCode(0x5013)
    public static let screenSize = PTPPropertyCode(0xD0A0)
    public static let microphone = PTPPropertyCode(0xD0A2)
    public static let recProhibition = PTPPropertyCode(0xD0A4)
    public static let microphoneLevel = PTPPropertyCode(0xD0A8)
    public static let windFilter = PTPPropertyCode(0xD0AA)
    public static let movieISOAuto = PTPPropertyCode(0xD0AD)
    public static let fileType = PTPPropertyCode(0xD0AF)
    public static let effectiveISO = PTPPropertyCode(0xD0B5)
    public static let logOutput = PTPPropertyCode(0xD0BB)
    public static let stillShutterSpeed = PTPPropertyCode(0xD100)
    public static let acPower = PTPPropertyCode(0xD101)
    public static let warningStatus = PTPPropertyCode(0xD102)
    public static let liveViewSelector = PTPPropertyCode(0xD1A6)
    public static let movieShutterSpeed = PTPPropertyCode(0xD1A8)
    public static let movieFNumber = PTPPropertyCode(0xD1A9)
    public static let movieISO = PTPPropertyCode(0xD1AA)
    public static let liveViewImageSize = PTPPropertyCode(0xD1AC)
    public static let exposureIndicator = PTPPropertyCode(0xD1B1)
    public static let exposureIndicatorLightup = PTPPropertyCode(0xD1B3)
    public static let liveViewImageCompression = PTPPropertyCode(0xD1BC)
    public static let liveViewZoom = PTPPropertyCode(0xD1BD)
    public static let afArea = PTPPropertyCode(0xD1F8)
    public static let movieVR = PTPPropertyCode(0xD1F9)
    public static let movieFocusMode = PTPPropertyCode(0xD1FA)
    public static let movieWBKelvin = PTPPropertyCode(0xD21A)
    public static let movieWhiteBalance = PTPPropertyCode(0xD23A)
    public static let attenuator = PTPPropertyCode(0xD23D)
    public static let electronicVR = PTPPropertyCode(0xD314)
    public static let primarySlot = PTPPropertyCode(0xD156)
    public static let activeSlot = PTPPropertyCode(0xD1F2)
    public static let toneProRes = PTPPropertyCode(0x0001_D000)
    public static let toneH265 = PTPPropertyCode(0x0001_D001)
    public static let toneNRAW = PTPPropertyCode(0x0001_D028)
    public static let toneProResRAW = PTPPropertyCode(0x0001_D029)
    public static let subjectDetection = PTPPropertyCode(0x0001_D006)
    public static let shutterLock = PTPPropertyCode(0x0001_D00F)
    public static let audioInput = PTPPropertyCode(0x0001_D04D)
    public static let float32Audio = PTPPropertyCode(0x0001_D065)
    public static let audioSensitivity = PTPPropertyCode(0x0001_D070)
    public static let powerZoomPosition = PTPPropertyCode(0x0001_D073)
    public static let shutterMode = PTPPropertyCode(0x0001_D074)
    public static let shutterAngle = PTPPropertyCode(0x0001_D075)
    public static let baseISO = PTPPropertyCode(0x0001_D09D)
    public static let dualBaseISO = PTPPropertyCode(0x0001_D09E)

    public static let tones: [PTPPropertyCode] = [toneProRes, toneH265, toneNRAW, toneProResRAW]
}
