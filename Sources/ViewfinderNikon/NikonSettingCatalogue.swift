import Foundation
import ViewfinderPTP

/// Where a setting sits in the menu, roughly as the camera groups it.
public enum NikonSettingGroup: String, CaseIterable, Sendable, Identifiable {
    case exposure = "Exposure"
    case whiteBalance = "White balance"
    case recording = "Recording"
    case picture = "Picture"
    case focus = "Focus"
    case audio = "Audio"
    case vibrationReduction = "Vibration reduction"
    case timecode = "Timecode and clip naming"
    case lens = "Lens"
    case liveView = "Live view"
    case cards = "Cards"
    case photo = "Photo"
    case photoFocus = "Photo focus"
    case bracketing = "Bracketing, HDR and pixel shift"
    case flash = "Flash"
    case display = "Display and viewing"
    case metadata = "Copyright and comments"
    case status = "Status"
    case other = "Other settings"

    public var id: Self { self }
}

/// How to show a setting's value.
public enum NikonValueFormat: Sendable {
    case number
    case onOff
    /// Integer × 1/scale with a unit, such as millimetres × 100.
    case scaled(Double, unit: String)
    case table([UInt64: String])
    case iso
    case shutterSpeed
    case shutterAngle
    case fNumber
    case kelvin
    case sixthsEV
    case thousandthsEV
    case whiteBalance
    case afArea
    case screenSize
    case fileType
    case tone
    case battery
    case text
    case focusMode
    case subject
    /// Fine-tune grid value (row × 100 + column × 2).
    case whiteBalanceTune
    /// A signed whole number shown with its sign, such as AF speed +2.
    case signedNumber
    /// PTP exposure time in 1/10,000 s (the standard ExposureTime property).
    case exposureTime
}

public struct NikonSetting: Sendable, Identifiable {
    public let code: PTPPropertyCode
    /// Nikon's menu wording where the setting has a menu item, otherwise a plain description.
    public let name: String
    public let group: NikonSettingGroup
    public let format: NikonValueFormat
    /// Shown under the name: what the value means or why it is read-only.
    public let note: String?
    /// Something the camera reports rather than a setting, so it is never offered for change.
    public let reportOnly: Bool
    /// A setting Viewfinder changes only from its own control, never from the menu or a preset.
    /// The reason names that control.
    public let changedElsewhere: String?

    public var id: PTPPropertyCode { code }

    public init(
        _ code: UInt32, _ name: String, _ group: NikonSettingGroup, _ format: NikonValueFormat = .number,
        note: String? = nil, reportOnly: Bool = false, changedElsewhere: String? = nil
    ) {
        self.code = PTPPropertyCode(code)
        self.name = name
        self.group = group
        self.format = format
        self.note = note
        self.reportOnly = reportOnly
        self.changedElsewhere = changedElsewhere
    }
}

/// One value a setting can take, as the camera listed it.
public struct NikonChoice: Sendable, Hashable, Identifiable {
    public let value: PTPValue
    public let label: String
    public var id: PTPValue { value }

    public init(value: PTPValue, label: String) {
        self.value = value
        self.label = label
    }
}

/// The settings Viewfinder can name. Sources: docs/protocol-notes.md §10 and the feature plan's
/// batch 3 table. A setting the camera offers that isn't here still shows, under its code; a
/// value no table names shows as the camera's number.
public enum NikonSettingCatalogue {
    static let onOff: [UInt64: String] = [0: "Off", 1: "On"]

    public static let all: [NikonSetting] = core + extended

    static let core: [NikonSetting] = [
        // Exposure
        NikonSetting(0xD1AA, "ISO sensitivity (movie)", .exposure, .iso),
        NikonSetting(0xD0B5, "ISO in use", .exposure, .iso, note: "What the camera is applying now", reportOnly: true),
        NikonSetting(0xD0AD, "Auto ISO control (movie)", .exposure, .onOff),
        NikonSetting(0x0001_D09D, "Base ISO", .exposure, .table([1: "Low", 2: "High"])),
        NikonSetting(0x0001_D09E, "ISO sensitivity (dual base)", .exposure, .iso, note: "Used with R3D NE"),
        NikonSetting(0x0001_D074, "Shutter type", .exposure, .table([1: "Shutter speed", 2: "Shutter angle"])),
        NikonSetting(0xD1A8, "Shutter speed (movie)", .exposure, .shutterSpeed),
        NikonSetting(0x0001_D075, "Shutter angle", .exposure, .shutterAngle),
        NikonSetting(0x0001_D00F, "Shutter speed lock", .exposure, .onOff),
        NikonSetting(0xD1A9, "Aperture (movie)", .exposure, .fNumber),
        NikonSetting(0x500E, "Exposure mode", .exposure, .table([
            1: "M", 2: "P", 3: "A", 4: "S", 0x8010: "Auto", 0x8050: "U1", 0x8051: "U2", 0x8052: "U3", 0x8053: "U4",
        ])),
        NikonSetting(0xD1B1, "Exposure indicator", .exposure, .sixthsEV, reportOnly: true),
        NikonSetting(0xD1B3, "Exposure indicator lit", .exposure, .table([0: "Lit", 1: "Off"]), reportOnly: true),
        NikonSetting(0x5010, "Exposure compensation", .exposure, .thousandthsEV),

        // White balance
        NikonSetting(0xD23A, "White balance (movie)", .whiteBalance, .whiteBalance),
        NikonSetting(0xD21A, "Color temperature (movie)", .whiteBalance, .kelvin),
        NikonSetting(0xD212, "Fine-tune: Auto", .whiteBalance, .whiteBalanceTune),
        NikonSetting(0xD213, "Fine-tune: Incandescent", .whiteBalance, .whiteBalanceTune),
        NikonSetting(0xD215, "Fine-tune: Fluorescent", .whiteBalance, .whiteBalanceTune),
        NikonSetting(0xD216, "Fine-tune: Direct sunlight", .whiteBalance, .whiteBalanceTune),
        NikonSetting(0xD218, "Fine-tune: Cloudy", .whiteBalance, .whiteBalanceTune),
        NikonSetting(0xD219, "Fine-tune: Shade", .whiteBalance, .whiteBalanceTune),
        NikonSetting(0xD21B, "Fine-tune: Choose color temperature", .whiteBalance, .whiteBalanceTune),
        NikonSetting(0xD23C, "Fine-tune: Natural light auto", .whiteBalance, .whiteBalanceTune),

        // Recording
        NikonSetting(0xD0A0, "Frame size/frame rate", .recording, .screenSize),
        NikonSetting(0xD0AF, "Video file type", .recording, .fileType),
        NikonSetting(0xD0A3, "Destination", .recording, note: "Can be chosen only with a card in both slots"),
        NikonSetting(0x0001_D02A, "N-RAW recording quality", .recording, note: "Applies to N-RAW only"),
        NikonSetting(0x0001_D060, "Video self-timer", .recording),
        NikonSetting(0xD1DE, "HDMI external recorder control", .recording),
        NikonSetting(0xD0A4, "Recording blocked (reason bits)", .recording, note: "Nikon doesn't publish what each bit means", reportOnly: true),
        NikonSetting(0xD0BB, "Log output", .recording, .onOff, reportOnly: true),

        // Picture
        NikonSetting(0x0001_D000, "Tone mode (ProRes)", .picture, .tone),
        NikonSetting(0x0001_D001, "Tone mode (H.265)", .picture, .tone),
        NikonSetting(0x0001_D028, "Tone mode (N-RAW)", .picture, .tone),
        NikonSetting(0x0001_D029, "Tone mode (ProRes RAW)", .picture, .tone),
        NikonSetting(0xD237, "Set Picture Control (movie)", .picture),
        NikonSetting(0xD23B, "Active D-Lighting (movie)", .picture, note: "Changes in P, S, A or M"),
        NikonSetting(0x0001_D018, "Skin softening", .picture),
        NikonSetting(0xD1DF, "Highlight display threshold", .picture, note: "The camera's own zebra level. Changes in P, S, A, M or a custom mode"),
        NikonSetting(0xD200, "Set Picture Control (photo)", .photo),

        // Focus
        NikonSetting(0xD1FA, "Focus mode (movie)", .focus, .focusMode),
        NikonSetting(0xD1F8, "AF-area mode (movie)", .focus, .afArea),
        NikonSetting(0x0001_D006, "Subject detection (movie)", .focus, .subject),
        NikonSetting(0xD17C, "AF speed", .focus, .signedNumber),
        NikonSetting(0xD17E, "AF tracking sensitivity", .focus),
        NikonSetting(0x0001_D064, "Focus breathing compensation", .focus, .onOff, note: "Not available with RAW video"),
        NikonSetting(0x0001_D005, "Subject detection (photo)", .photo, .subject),

        // Audio
        NikonSetting(0xD0A2, "Microphone sensitivity", .audio, .table([
            0: "Auto", 1: "High", 2: "Medium", 3: "Low", 4: "Microphone off",
        ])),
        NikonSetting(0xD0A8, "Microphone level", .audio),
        NikonSetting(0xD0AA, "Wind noise reduction", .audio, .onOff),
        NikonSetting(0xD23D, "Attenuator", .audio, .onOff),
        NikonSetting(0x0001_D04D, "Audio input", .audio, .table([1: "Microphone", 2: "Line"])),
        NikonSetting(0x0001_D065, "32-bit float", .audio, .onOff),
        NikonSetting(0x0001_D070, "Input sensitivity", .audio, .table(
            Dictionary(uniqueKeysWithValues: (1...20).map { (UInt64($0), String($0)) } + [(0xFF, "Auto")]))),

        // Vibration reduction
        NikonSetting(0xD1F9, "Vibration reduction (movie)", .vibrationReduction, .table([0: "Off", 1: "On", 2: "Sport"])),
        NikonSetting(0xD314, "Electronic VR", .vibrationReduction, .onOff),

        // Timecode and clip naming. What each code is comes from the RED study; the values are
        // the camera's own list, shown as its numbers until their names are sourced.
        NikonSetting(0xD1FB, "Record time codes", .timecode, note: "Off, on, or on with HDMI output"),
        NikonSetting(0xD1FC, "Count-up method", .timecode, note: "Record run or free run"),
        NikonSetting(0xD1FD, "Time code origin", .timecode),
        NikonSetting(0xD1FE, "Drop frame", .timecode),
        NikonSetting(0x0001_D0C0, "Clip naming", .timecode),
        NikonSetting(0x0001_D0C1, "Camera ID", .timecode, .text),
        NikonSetting(0x0001_D0C2, "Reel number", .timecode),
        NikonSetting(0x0001_D0C3, "Clip number", .timecode, note: "Used when clip numbers run in sequence"),
        NikonSetting(0x0001_D0C4, "Clip numbers in sequence", .timecode),

        // Lens
        NikonSetting(0x5008, "Focal length", .lens, .scaled(100, unit: "mm"), reportOnly: true),
        NikonSetting(0xD0E3, "Lens shortest focal length", .lens, .scaled(100, unit: "mm"), reportOnly: true),
        NikonSetting(0xD0E4, "Lens longest focal length", .lens, .scaled(100, unit: "mm"), reportOnly: true),
        NikonSetting(0xD0E5, "Lens widest aperture", .lens, .fNumber, reportOnly: true),
        NikonSetting(0xD0E0, "Lens ID", .lens, reportOnly: true),
        NikonSetting(0xD093, "Non-CPU lens data: lens number", .lens, note: "Choose the number first; the next three apply to it"),
        NikonSetting(0x0001_D04A, "Non-CPU lens data: focal length", .lens, .scaled(100, unit: "mm")),
        NikonSetting(0x0001_D04B, "Non-CPU lens data: maximum aperture", .lens, .fNumber),
        NikonSetting(0x0001_D04C, "Non-CPU lens data: lens name", .lens, .text),
        NikonSetting(0x0001_D073, "Power zoom position", .lens, reportOnly: true),

        // Live view
        NikonSetting(0xD1AC, "Live-view picture size", .liveView),
        NikonSetting(0xD1BC, "Live-view compression", .liveView),
        NikonSetting(0xD1BD, "Live-view zoom", .liveView, note: "The camera's own magnification: real sensor pixels. Set back before recording"),
        NikonSetting(0xD1A6, "Photo/video selector", .liveView, .table([0: "Photo", 1: "Video"])),
        NikonSetting(0xD1A4, "Live view blocked (reason bits)", .liveView, reportOnly: true),
        NikonSetting(0xD16C, "Grid display", .liveView, .onOff),

        // Cards
        NikonSetting(0xD156, "Primary slot", .cards),
        NikonSetting(0xD1F2, "Slot in use", .cards, reportOnly: true),
        NikonSetting(0xD10B, "Recording media", .cards),
        NikonSetting(0xD1F1, "Shots remaining", .cards, reportOnly: true),

        // Photo
        NikonSetting(0x5003, "Image size", .photo, .text),
        NikonSetting(0x5004, "Image quality", .photo, .table([
            0: "JPEG basic", 1: "JPEG basic★", 2: "JPEG normal", 3: "JPEG normal★", 4: "JPEG fine", 5: "JPEG fine★",
            6: "TIFF", 7: "RAW", 8: "RAW + JPEG basic", 9: "RAW + JPEG basic★", 10: "RAW + JPEG normal",
            11: "RAW + JPEG normal★", 12: "RAW + JPEG fine", 13: "RAW + JPEG fine★",
        ])),
        NikonSetting(0x5005, "White balance (photo)", .photo, .whiteBalance),
        NikonSetting(0x5007, "Aperture (photo)", .photo, .fNumber),
        NikonSetting(0x500A, "Focus mode (photo, reported)", .photo, .table([
            1: "MF", 0x8010: "AF-S", 0x8011: "AF-C", 0x8012: "AF-A", 0x8013: "AF-F",
        ])),
        NikonSetting(0x500B, "Metering", .photo, .table([
            2: "Center-weighted", 3: "Matrix", 4: "Spot", 0x8010: "Highlight-weighted",
        ])),
        NikonSetting(0x500C, "Flash mode", .photo, .table([
            2: "Flash off", 4: "Red-eye reduction", 0x8010: "Fill flash", 0x8011: "Slow sync", 0x8012: "Rear-curtain sync",
            0x8013: "Red-eye reduction with slow sync",
        ])),
        NikonSetting(0x500F, "ISO sensitivity (photo)", .photo, .iso),
        NikonSetting(0x5013, "Release mode", .photo, .table([
            0x0001: "Single frame", 0x8010: "Continuous L", 0x0002: "Continuous H", 0x8019: "Continuous H (extended)",
            0x8011: "Self-timer", 0x8100: "Quick", 0x810F: "C15", 0x811E: "C30", 0x813C: "C60", 0x8178: "C120",
        ])),
        NikonSetting(0x5018, "Burst count", .photo),
        NikonSetting(0xD061, "Focus mode (photo)", .photo, .table([0: "AF-S", 1: "AF-C", 4: "MF", 5: "AF-A"])),
        NikonSetting(0xD05D, "AF-area mode (photo)", .photo, .afArea),
        NikonSetting(0xD054, "Auto ISO control (photo)", .photo, .onOff),
        NikonSetting(0xD100, "Shutter speed (photo)", .photo, .shutterSpeed),
        NikonSetting(0xD016, "RAW compression", .photo, .table([
            0: "Lossless compressed", 1: "Compressed", 2: "Uncompressed", 3: "High efficiency★", 4: "High efficiency",
        ])),
        NikonSetting(0xD030, "Image area", .photo, .table([0: "FX", 2: "DX", 4: "1:1", 5: "16:9"])),
        NikonSetting(0x0001_D01C, "Tone mode (photo)", .photo, .table([0: "SDR", 2: "HLG"])),
        NikonSetting(0xD20D, "Shutter type (electronic front curtain)", .photo),
        NikonSetting(0xD0FC, "User mode", .photo, .table([19: "P", 20: "S", 21: "A", 22: "M", 23: "Auto"])),
        NikonSetting(0xD017, "Fine-tune: Auto (photo)", .photo, .whiteBalanceTune),
        NikonSetting(0xD018, "Fine-tune: Incandescent (photo)", .photo, .whiteBalanceTune),
        NikonSetting(0xD019, "Fine-tune: Fluorescent (photo)", .photo, .whiteBalanceTune),
        NikonSetting(0xD01A, "Fine-tune: Direct sunlight (photo)", .photo, .whiteBalanceTune),
        NikonSetting(0xD01B, "Fine-tune: Flash (photo)", .photo, .whiteBalanceTune),
        NikonSetting(0xD01C, "Fine-tune: Cloudy (photo)", .photo, .whiteBalanceTune),
        NikonSetting(0xD01D, "Fine-tune: Shade (photo)", .photo, .whiteBalanceTune),
        NikonSetting(0xD01E, "Color temperature (photo)", .photo, .kelvin),

        // Status
        NikonSetting(0x5001, "Battery", .status, .battery, reportOnly: true),
        NikonSetting(0xD101, "On external power", .status, .onOff, reportOnly: true),
        NikonSetting(0xD102, "Warnings (bits)", .status, note: "Nikon doesn't publish what each bit means", reportOnly: true),
        NikonSetting(0x5011, "Date and time", .status, .text,
                     changedElsewhere: "Set from the Mac with Set camera clock, in the Camera section"),
        NikonSetting(0xD1F0, "Application mode", .status),
    ]

    private static let byCode: [PTPPropertyCode: NikonSetting] = Dictionary(
        all.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })

    public static func setting(for code: PTPPropertyCode) -> NikonSetting? {
        byCode[code]
    }

    public static func name(for code: PTPPropertyCode) -> String {
        setting(for: code)?.name ?? String(format: "Setting 0x%X", code.rawValue)
    }

    public static func group(for code: PTPPropertyCode) -> NikonSettingGroup {
        setting(for: code)?.group ?? .other
    }

    /// The value as the menu shows it.
    public static func label(_ value: PTPValue, for code: PTPPropertyCode) -> String {
        label(value, format: setting(for: code)?.format ?? .number)
    }

    public static func label(_ value: PTPValue, format: NikonValueFormat) -> String {
        let number: UInt64? =
            switch value {
            case .unsigned(let unsigned): unsigned
            case .signed(let signed): UInt64(bitPattern: signed)
            default: nil
            }
        let signed: Int64? =
            switch value {
            case .unsigned(let unsigned): Int64(truncatingIfNeeded: unsigned)
            case .signed(let signed): signed
            default: nil
            }
        if case .string(let text) = value { return text.isEmpty ? "—" : text }
        guard let number, let signed else { return value.description }
        switch format {
        case .number, .text: return String(signed)
        case .signedNumber: return signed > 0 ? "+\(signed)" : signed < 0 ? "−\(-signed)" : "0"
        case .exposureTime: return exposureTimeLabel(number)
        case .onOff: return number == 0 ? "Off" : "On"
        case .scaled(let scale, let unit):
            let scaledValue = Double(signed) / scale
            let text = scaledValue == scaledValue.rounded() ? String(Int(scaledValue)) : String(format: "%.1f", scaledValue)
            return "\(text) \(unit)"
        case .table(let names): return names[number] ?? nikonRawLabel(number)
        case .iso: return number == 0 ? "—" : "ISO \(number)"
        case .shutterSpeed: return NikonExposureLabels.shutterSpeed(UInt32(truncatingIfNeeded: number))
        case .shutterAngle: return NikonExposureLabels.shutterAngle(signed)
        case .fNumber: return NikonExposureLabels.fNumber(UInt16(truncatingIfNeeded: number)) ?? "No aperture"
        case .kelvin: return "\(number)K"
        case .sixthsEV: return evLabel(Double(Int8(truncatingIfNeeded: signed)) / 6)
        case .thousandthsEV: return evLabel(Double(Int16(truncatingIfNeeded: signed)) / 1000)
        case .whiteBalance: return NikonWhiteBalance.label(UInt16(truncatingIfNeeded: number))
        case .afArea: return NikonFocusLabels.areaMode(UInt16(truncatingIfNeeded: number))
        case .screenSize: return NikonScreenSize(raw: number).label
        case .fileType: return NikonFileType(raw: UInt32(truncatingIfNeeded: number)).label
        case .tone: return NikonTone(raw: UInt8(truncatingIfNeeded: number)).label
        case .battery: return NikonBattery(raw: UInt8(truncatingIfNeeded: number)).label
        case .focusMode: return NikonFocusLabels.movieFocusMode(UInt8(truncatingIfNeeded: number))
        case .subject: return NikonFocusLabels.subject(UInt8(truncatingIfNeeded: number))
        case .whiteBalanceTune:
            guard let cells = NikonWhiteBalance.tuneCells(UInt16(truncatingIfNeeded: number)) else {
                return nikonRawLabel(number)
            }
            return NikonWhiteBalance.tuneLabel(amberBlue: cells.amberBlue, greenMagenta: cells.greenMagenta)
        }
    }

    /// 1/10,000 s units: fractions under a second as 1/n, longer times in seconds.
    static func exposureTimeLabel(_ tenThousandths: UInt64) -> String {
        guard tenThousandths > 0, tenThousandths != 0xFFFF_FFFF else { return "Bulb" }
        if tenThousandths >= 10_000 {
            let seconds = Double(tenThousandths) / 10_000
            return seconds == seconds.rounded() ? "\(Int(seconds))s" : String(format: "%.1fs", seconds)
        }
        return "1/\(Int((10_000 / Double(tenThousandths)).rounded()))"
    }

    static func evLabel(_ stops: Double) -> String {
        if abs(stops) < 0.001 { return "±0 EV" }
        let thirds = (stops * 3).rounded() / 3
        let text: String
        if abs(thirds - stops) < 0.01, thirds != thirds.rounded() {
            let whole = Int(thirds.magnitude)
            let fraction = Int(((thirds.magnitude - Double(whole)) * 3).rounded())
            text = whole > 0 ? "\(whole) \(fraction)/3" : "\(fraction)/3"
        } else {
            text = String(format: "%g", (stops.magnitude * 10).rounded() / 10)
        }
        return (stops > 0 ? "+" : "−") + text + " EV"
    }

    /// The values the camera offers for a setting, in its own order, each with its label. A range
    /// form lists every step when there are 400 or fewer; larger ranges return nothing, and the
    /// menu offers a number field instead.
    public static func choices(_ descriptor: PTPPropertyDescriptor) -> [NikonChoice] {
        let format = setting(for: descriptor.code)?.format ?? .number
        switch descriptor.form {
        case .enumeration(let values):
            return values.map { NikonChoice(value: $0, label: label($0, format: format)) }
        case .range(let minimum, let maximum, let step):
            guard let low = minimum.int64Value, let high = maximum.int64Value, let by = step.int64Value, by > 0,
                high >= low, (high - low) / by <= 400
            else { return [] }
            return stride(from: low, through: high, by: Int(by)).map { number in
                let value: PTPValue = if case .signed = minimum { .signed(number) } else { .unsigned(UInt64(number)) }
                return NikonChoice(value: value, label: label(value, format: format))
            }
        case .none:
            // Described without a list. Where the catalogue knows the setting's values, offer
            // those, typed like the camera's value; "Auto" leads, as on the camera's menus. The
            // write is still read back, so a value the body won't take shows as not applied.
            guard descriptor.isWritable else { return [] }
            let table: [UInt64: String]
            switch format {
            case .table(let names): table = names
            case .onOff: table = NikonSettingCatalogue.onOff
            default: return []
            }
            let signed = if case .signed = descriptor.current { true } else { false }
            return table.sorted { lhs, rhs in
                if (lhs.value == "Auto") != (rhs.value == "Auto") { return lhs.value == "Auto" }
                return lhs.key < rhs.key
            }.map { key, label in
                NikonChoice(value: signed ? .signed(Int64(bitPattern: key)) : .unsigned(key), label: label)
            }
        }
    }
}
