import Foundation
import ViewfinderNikon
import ViewfinderPTP

// The camera's settings as the inspector and the exposure strip show them. Every list comes from
// the camera's own descriptor (what it offers right now), every label is Nikon's wording, and
// every write goes through the descriptor check in `PTPSession.set` before it is sent.

/// A focus command from the inspector. Sent one at a time.
enum FocusCommand: Equatable {
    case drive(towardNear: Bool, pulses: UInt32)
    case autofocus
    case cancelAutofocus
    case endTracking
}

/// How far one manual-focus nudge drives the lens, in the camera's drive pulses.
/// How far a pulse moves focus depends on the lens.
enum FocusStep: String, CaseIterable, Identifiable {
    case fine = "Fine"
    case medium = "Medium"
    case coarse = "Coarse"

    var id: Self { self }

    var pulses: UInt32 {
        switch self {
        case .fine: 10
        case .medium: 60
        case .coarse: 300
        }
    }

    /// Far enough to reach the end of any lens's travel; the camera stops it there.
    static let toEnd: UInt32 = 32767
}

/// The four exposure controls along the bottom of the picture.
enum ExposureControl {
    case iso, shutter, aperture, whiteBalance
}

/// A codec family and its bit depths, as the camera lists them.
struct CodecFamily {
    let label: String
    let depths: [CodecChoice]
}

struct CodecChoice {
    let raw: UInt32
    let label: String
    let bitDepthLabel: String
}

/// The tone the monitor reads the picture in, from the camera's codec and tone.
enum CameraTone: Equatable {
    case sdr, nLog, hlg, log3G10
}

extension NikonTone {
    var cameraTone: CameraTone? {
        switch self {
        case .sdr: .sdr
        case .nLog: .nLog
        case .hlg: .hlg
        case .log3G10: .log3G10
        case .other: nil
        }
    }
}

extension CameraController {
    private var recordingRefusal: String? {
        isRecording == true ? "Stop recording first: the camera can't change this while it records." : nil
    }

    /// Labels of the camera's choices for a setting, in its own order.
    func labels(_ code: PTPPropertyCode) -> [String] {
        choices[code]?.map(\.label) ?? []
    }

    /// The label the catalogue gives the value the camera reports, so menus can check it.
    func currentLabel(_ code: PTPPropertyCode) -> String? {
        guard let data = readings.raw[code], let choice = choices[code]?.first(where: { choice in
            guard let number = choice.value.uint64Value ?? choice.value.int64Value.map({ UInt64(bitPattern: $0) })
            else { return false }
            return Self.littleEndian(data, width: data.count) == number & Self.mask(data.count)
        }) else { return nil }
        return choice.label
    }

    private static func littleEndian(_ data: Data, width: Int) -> UInt64 {
        data.prefix(min(width, 8)).enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
    }

    private static func mask(_ width: Int) -> UInt64 {
        width >= 8 ? .max : (UInt64(1) << (8 * UInt64(width))) - 1
    }

    // MARK: Exposure strip

    var isoOptions: [String] { labels(NikonCode.movieISO).map(Self.isoNumber) }

    var isoSelection: String? { currentLabel(NikonCode.movieISO).map(Self.isoNumber) }

    var isoLabel: String {
        guard let iso = readings.iso else { return "—" }
        return readings.isoAuto == true ? "Auto \(iso)" : String(iso)
    }

    private static func isoNumber(_ label: String) -> String {
        label.hasPrefix("ISO ") ? String(label.dropFirst(4)) : label
    }

    private var shutterCode: PTPPropertyCode {
        readings.shutterMode == .speed ? NikonCode.movieShutterSpeed : NikonCode.shutterAngle
    }

    var shutterOptions: [String] { labels(shutterCode) }
    var shutterLabel: String? { readings.shutter }
    var apertureOptions: [String] { labels(NikonCode.movieFNumber) }
    var whiteBalancePresets: [String] { labels(NikonCode.movieWhiteBalance) }
    var whiteBalanceLabel: String? { readings.whiteBalanceLabel }
    var focusModeOptions: [String] { labels(NikonCode.movieFocusMode) }

    /// Colour temperatures in 100 K steps within what the camera allows.
    var kelvinOptions: [String] {
        let low = ranges[NikonCode.movieWBKelvin]?.low ?? 2500
        let high = ranges[NikonCode.movieWBKelvin]?.high ?? 10000
        let first = (low + 99) / 100 * 100
        guard first <= high else { return [] }
        return stride(from: first, through: high, by: 100).map { "\($0)K" }
    }

    func set(_ control: ExposureControl, to label: String) {
        switch control {
        case .iso:
            guard let choice = choices[NikonCode.movieISO]?.first(where: { Self.isoNumber($0.label) == label }) else {
                notice = "ISO \(label) isn't a value this camera offers."
                return
            }
            enqueue(NikonCode.movieISO, choice.value)
        case .shutter:
            choose(label, for: shutterCode)
        case .aperture:
            choose(label, for: NikonCode.movieFNumber)
        case .whiteBalance:
            if label.hasSuffix("K"), let kelvin = UInt64(label.dropLast()) {
                if readings.whiteBalanceRaw != NikonWhiteBalance.colourTemperature {
                    enqueue(NikonCode.movieWhiteBalance, .unsigned(UInt64(NikonWhiteBalance.colourTemperature)))
                }
                enqueue(NikonCode.movieWBKelvin, .unsigned(kelvin))
            } else {
                choose(label, for: NikonCode.movieWhiteBalance)
            }
        }
    }

    func setFocusMode(_ label: String) { choose(label, for: NikonCode.movieFocusMode) }

    // MARK: Recording format

    var formatChoices: [(raw: UInt64, label: String)] {
        (choices[NikonCode.screenSize] ?? []).compactMap { choice in
            choice.value.uint64Value.map { ($0, choice.label) }
        }
    }

    var currentFormatLabel: String? { readings.screenSize?.label }

    /// The frame sizes and rates the camera lists for its current codec.
    var recordingFormats: NikonRecordingFormats {
        NikonRecordingFormats(formatChoices.map { NikonScreenSize(raw: $0.raw) })
    }

    /// The current rate, named as the rate menu names it.
    var frameRateLabel: String? {
        guard let current = readings.screenSize else { return nil }
        let formats = recordingFormats
        return formats.listed.contains(current) ? formats.rateLabel(current) : current.rateLabel
    }

    /// Switches frame size, keeping the rate where the new size lists it, else the nearest one.
    func setFrameSize(_ size: NikonScreenSize) {
        guard let value = recordingFormats.value(forSize: size, keeping: readings.screenSize) else { return }
        setFormat(raw: value.raw)
    }

    func setFormat(raw: UInt64) {
        if let refusal = recordingRefusal {
            notice = refusal
            return
        }
        guard formatChoices.contains(where: { $0.raw == raw }) else { return }
        enqueue(NikonCode.screenSize, .unsigned(raw))
    }

    var rawFileType: UInt32? { readings.fileType?.raw }
    var hasCodecChoices: Bool { !(choices[NikonCode.fileType] ?? []).isEmpty }

    /// The camera's codecs grouped by family, each with the bit depths it lists.
    var codecFamilies: [CodecFamily] {
        let types = (choices[NikonCode.fileType] ?? []).compactMap { $0.value.uint64Value }
            .map { NikonFileType(raw: UInt32(truncatingIfNeeded: $0)) }
        var order: [String] = []
        var grouped: [String: [NikonFileType]] = [:]
        for type in types {
            let family = type.codec.label
            if grouped[family] == nil { order.append(family) }
            grouped[family, default: []].append(type)
        }
        return order.map { family in
            let members = grouped[family] ?? []
            let containers = Set(members.map(\.container))
            return CodecFamily(
                label: family,
                depths: members.map { type in
                    let depth = type.bitDepth > 0 ? "\(type.bitDepth)-bit" : type.container
                    return CodecChoice(
                        raw: type.raw, label: type.label,
                        bitDepthLabel: containers.count > 1 ? "\(depth) \(type.container)" : depth)
                })
        }
    }

    func setCodec(raw: UInt32) {
        if let refusal = recordingRefusal {
            notice = refusal
            return
        }
        guard codecFamilies.contains(where: { $0.depths.contains { $0.raw == raw } }) else { return }
        enqueue(NikonCode.fileType, .unsigned(UInt64(raw)))
    }

    // MARK: Tone

    /// A tone the codec always records in (SDR for 8-bit, Log3G10 for R3D), or nil when it's a choice.
    var fixedTone: NikonTone? { readings.fileType?.fixedTone }

    var toneChoices: [NikonTone] {
        guard fixedTone == nil, let code = readings.fileType?.toneProperty else { return [] }
        return (choices[code] ?? []).compactMap { $0.value.uint64Value }.map { NikonTone(raw: UInt8(truncatingIfNeeded: $0)) }
    }

    var currentTone: NikonTone? { readings.tone }

    func setTone(_ tone: NikonTone) {
        if let refusal = recordingRefusal {
            notice = refusal
            return
        }
        guard let code = readings.fileType?.toneProperty, let raw = tone.raw else {
            notice = "This codec can't record in \(tone.label)."
            return
        }
        enqueue(code, .unsigned(UInt64(raw)))
    }

    // MARK: Shutter and ISO

    func setShutterMode(_ mode: NikonShutterMode) {
        guard readings.shutterMode != mode else { return }
        enqueue(NikonCode.shutterMode, .unsigned(UInt64(mode.rawValue)))
    }

    func setShutterLocked(_ locked: Bool) { enqueue(NikonCode.shutterLock, .unsigned(locked ? 1 : 0)) }
    func setAutoISO(_ on: Bool) { enqueue(NikonCode.movieISOAuto, .unsigned(on ? 1 : 0)) }

    // MARK: White-balance fine-tune

    /// Whether the current white-balance mode has a fine-tune on the camera.
    var whiteBalanceTunable: Bool {
        readings.whiteBalanceRaw.flatMap(NikonWhiteBalance.movieTuneProperty(forMode:)) != nil
    }

    var whiteBalanceTune: (amberBlue: Int, greenMagenta: Int)? { readings.whiteBalanceTune }

    /// Cells from the centre: amber–blue −6…6 (positive amber), green–magenta −6…6 (positive magenta).
    func setWhiteBalanceTune(amberBlue: Int, greenMagenta: Int) {
        guard let mode = readings.whiteBalanceRaw, let code = NikonWhiteBalance.movieTuneProperty(forMode: mode),
            let value = NikonWhiteBalance.tuneValue(
                amberBlue: min(max(amberBlue, -6), 6), greenMagenta: min(max(greenMagenta, -6), 6))
        else {
            notice = "\(readings.whiteBalance ?? "This") white balance has no fine-tune."
            return
        }
        enqueue(code, .unsigned(UInt64(value)))
    }

    // MARK: Focus

    var focusAreaOptions: [String] { labels(NikonCode.afArea) }
    var focusSubjectOptions: [String] { labels(NikonCode.subjectDetection) }
    func setFocusArea(_ label: String) { choose(label, for: NikonCode.afArea) }
    func setFocusSubject(_ label: String) { choose(label, for: NikonCode.subjectDetection) }

    // MARK: Audio

    var audioInputOptions: [String] { labels(NikonCode.audioInput) }
    var audioSensitivityOptions: [String] { labels(NikonCode.audioSensitivity) }
    func setAudioInput(_ label: String) { choose(label, for: NikonCode.audioInput) }
    func setAudioSensitivity(_ label: String) { choose(label, for: NikonCode.audioSensitivity) }
    func setWindFilter(_ on: Bool) { enqueue(NikonCode.windFilter, .unsigned(on ? 1 : 0)) }
    func setAttenuator(_ on: Bool) { enqueue(NikonCode.attenuator, .unsigned(on ? 1 : 0)) }
    func setAudio32BitFloat(_ on: Bool) { enqueue(NikonCode.float32Audio, .unsigned(on ? 1 : 0)) }

    // MARK: Stabilisation

    var vibrationReductionOptions: [String] { labels(NikonCode.movieVR) }
    func setVibrationReduction(_ label: String) { choose(label, for: NikonCode.movieVR) }
    func setElectronicVR(_ on: Bool) { enqueue(NikonCode.electronicVR, .unsigned(on ? 1 : 0)) }

    // MARK: Clock

    /// Sets the camera's date and time to this Mac's. Never while recording, or while the record
    /// state is unknown: the clock stamps clips.
    func setCameraClock() {
        if let refusal = recordingRefusal {
            notice = refusal
            return
        }
        guard let camera else { return }
        Task { [weak self] in
            do {
                let result = try await camera.syncClock()
                guard let self else { return }
                switch result {
                case .alreadyInSync(let offset):
                    self.notice = "The camera clock already matches this Mac's (within \(abs(offset)) s)."
                case .set(let offset):
                    self.appendLog("camera clock set to this Mac's time (it was \(offset) s off)")
                    self.notice = "Camera clock set to this Mac's time."
                case .skippedWhileRecording:
                    self.notice = "Stop recording first: the camera can't change this while it records."
                case .skippedRecordingStateUnknown:
                    self.notice = "The camera hasn't said whether it is recording yet, so the clock was left alone. Try again in a moment."
                case .unreadable:
                    self.notice = "The camera's clock couldn't be read, so it was left alone."
                }
            } catch {
                self?.notice = "The camera refused the clock change: \(self?.describe(error) ?? "")"
            }
        }
    }

    // MARK: Readouts

    var battery: NikonBattery? { readings.battery }

    var batteryLabel: String? {
        guard let battery, battery != .unknown else { return nil }
        let external = readings.onExternalPower == true ? " · external power" : ""
        switch battery {
        case .bars(let count): return "\(count) of 5 bars\(external)"
        case .critical: return "Critical\(external)"
        case .unknown: return nil
        }
    }

    /// A non-zero warning bitfield. Which bit means what is not known, so it is shown as a
    /// warning with the camera's bits.
    var warningLabel: String? {
        guard let bits = readings.warningBits, bits != 0 else { return nil }
        return String(format: "Camera warning (0x%llX)", bits)
    }

    var storageLabel: String? {
        cards.first.map { Self.spaceLabel($0.info) }
    }

    /// One line per card: slot, free space, and recording time left at the current format.
    var cardLines: [(title: String, value: String)] {
        cards.map { card in
            let title = cards.count > 1 || card.slot > 0 ? "Card \(card.slot)" : "Card"
            var value = Self.spaceLabel(card.info)
            if let minutes = recordMinutes(freeBytes: card.info.freeSpaceInBytes) {
                value += " · " + Self.durationLabel(minutes: minutes)
            }
            return (title, value)
        }
    }

    /// Recording time left at the current codec, resolution and frame rate. An estimate: RAW
    /// compression isn't visible to the app, so its bitrate is a typical one.
    func recordMinutes(freeBytes: UInt64) -> Int? {
        guard let type = readings.fileType, let size = readings.screenSize else { return nil }
        return RecordTimeEstimate.minutes(fileType: type, screenSize: size, freeBytes: freeBytes)
    }

    static func spaceLabel(_ info: PTPStorageInfo) -> String {
        let free = Double(info.freeSpaceInBytes) / 1_000_000_000
        if info.maxCapacity == 0 || info.maxCapacity == UInt64.max {
            return String(format: "%.1f GB free", free)
        }
        return String(format: "%.1f of %.0f GB free", free, Double(info.maxCapacity) / 1_000_000_000)
    }

    static func durationLabel(minutes: Int) -> String {
        minutes >= 60 ? "about \(minutes / 60) h \(minutes % 60) min" : "about \(minutes) min"
    }

    var formatLabel: String { readings.formatLabel }

    var focalLengthLabel: String? {
        guard let length = readings.focalLength, length > 0 else { return nil }
        return length == length.rounded() ? "\(Int(length)) mm" : String(format: "%.1f mm", length)
    }

    /// The camera's exposure needle in stops, while it is lit.
    var exposureMeterStops: Double? {
        guard readings.exposureIndicatorLit != false, let sixths = readings.exposureIndicatorSixths else { return nil }
        return Double(sixths) / 6
    }

    // MARK: Connect log

    /// Logs every command and setting code the camera advertises, and which of the camera tools
    /// beyond the basic set are among them. This is how a firmware update shows what it added.
    func logAdvertisedCapabilities(_ info: NikonCameraInfo) {
        func hex<T: BinaryInteger>(_ values: [T]) -> String {
            values.map { String(format: "%X", Int($0)) }.joined(separator: " ")
        }
        let operations = info.operations.map(\.rawValue).sorted()
        appendLog("camera advertises \(operations.count) commands: \(hex(operations))")
        appendLog("camera advertises \(info.standardProperties.count) standard settings: \(hex(info.standardProperties.map(\.rawValue).sorted()))")
        appendLog("camera advertises \(info.vendorProperties.count) Nikon settings: \(hex(info.vendorProperties.map(\.rawValue).sorted()))")
        let extras: [(UInt16, String)] = [
            (0x100F, "format card"), (0x9422, "camera screen off"), (0x9424, "start tracking"),
            (0x9433, "pixel mapping"), (0x9436, "reset menus"), (0x9463, "flicker reduction"),
            (0x9464, "power zoom"),
        ]
        let offered = extras.filter { info.supports(PTPOperation($0.0)) }.map { "\($0.1) (\(String(format: "0x%X", $0.0)))" }
        appendLog(
            offered.isEmpty
                ? "camera tools offered: none of format, screen off, tracking, pixel mapping, reset, flicker, power zoom"
                : "camera tools offered: " + offered.joined(separator: ", "))
    }
}

/// Recording time left from the free space and an approximate bitrate. The bitrate is scaled
/// from a per-codec figure at UHD 24p by pixel count and frame rate. ProRes 422 HQ is fixed-rate
/// (Apple publishes about 707 Mb/s at UHD 24p); the others vary with the picture and with
/// compression settings the camera does not report, so their figures are typical values and the
/// result is always labelled an estimate.
enum RecordTimeEstimate {
    static let mbpsAtUHD24: [String: Double] = [
        "H.264": 75,
        "H.265": 190,
        "ProRes 422 HQ": 707,
        "ProRes RAW HQ": 1700,
        "N-RAW": 470,
        "R3D NE": 600,
    ]

    static func bitrateMbps(fileType: NikonFileType, screenSize: NikonScreenSize) -> Double? {
        guard let base = mbpsAtUHD24[fileType.codec.label], screenSize.width > 0, screenSize.height > 0,
            screenSize.framesPerSecond > 0
        else { return nil }
        let pixels = Double(screenSize.width * screenSize.height) / (3840 * 2160)
        return base * pixels * Double(screenSize.framesPerSecond) / 24
    }

    static func minutes(fileType: NikonFileType, screenSize: NikonScreenSize, freeBytes: UInt64) -> Int? {
        guard let mbps = bitrateMbps(fileType: fileType, screenSize: screenSize), mbps > 0 else { return nil }
        let minutes = Double(freeBytes) * 8 / (mbps * 1_000_000 * 60)
        guard minutes.isFinite, minutes >= 0, minutes < Double(Int32.max) else { return nil }
        return Int(minutes)
    }
}

extension NikonBattery {
    /// The body's gauge has five bars.
    static let barCount = 5
    var filledBars: Int {
        switch self {
        case .bars(let count): count
        case .critical, .unknown: 0
        }
    }
}

extension NikonCameraInfo {
    /// "Nikon ZR": the model, with the maker in front when the model string leaves it out.
    var displayName: String {
        let model = model.trimmingCharacters(in: .whitespaces)
        let maker = manufacturer.split(separator: " ").first.map(String.init) ?? ""
        if model.isEmpty { return maker.isEmpty ? "Nikon camera" : "\(maker) camera" }
        if maker.isEmpty || model.localizedCaseInsensitiveContains(maker) { return model }
        return "\(maker) \(model)"
    }
}
