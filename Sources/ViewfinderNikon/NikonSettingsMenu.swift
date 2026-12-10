import Foundation
import ViewfinderPTP

/// How a menu row lets the operator change a setting, or why it can't.
public enum NikonMenuEditor: Sendable, Equatable {
    /// One of the camera's listed values.
    case pick([NikonChoice])
    /// A number between two limits, for ranges too long to list.
    case number(low: Int64, high: Int64, step: Int64)
    /// Free text, such as a camera ID or lens name.
    case text
    /// Shown but not offered for change, with the reason in the operator's words.
    case locked(String)
}

/// One setting as the camera describes it right now.
public struct NikonMenuEntry: Sendable, Identifiable, Equatable {
    public let code: PTPPropertyCode
    public let name: String
    public let group: NikonSettingGroup
    public let note: String?
    public let reportOnly: Bool
    /// Why the menu leaves this to another control, when it does.
    public let changedElsewhere: String?
    public let descriptor: PTPPropertyDescriptor?
    /// The value when the camera gave no description but answered a read.
    public let readValue: PTPValue?

    public var id: PTPPropertyCode { code }

    public init(code: PTPPropertyCode, descriptor: PTPPropertyDescriptor?, readValue: PTPValue? = nil) {
        let setting = NikonSettingCatalogue.setting(for: code)
        self.code = code
        self.name = setting?.name ?? NikonSettingCatalogue.name(for: code)
        self.group = setting?.group ?? .other
        self.note = setting?.note
        self.reportOnly = setting?.reportOnly ?? false
        self.changedElsewhere = setting?.changedElsewhere
        self.descriptor = descriptor
        self.readValue = readValue
    }

    /// The code as the menu shows it, such as 0xD1FB or 0x1D0C0.
    public var hexCode: String { String(format: "0x%X", code.rawValue) }

    public var value: PTPValue? { descriptor?.current ?? readValue }

    public var valueLabel: String {
        guard let value else { return "—" }
        return NikonSettingCatalogue.label(value, for: code)
    }

    /// Whether the value is shown as the camera's number because nothing names it yet.
    public var isUnnamedValue: Bool {
        guard let value else { return false }
        if case .string = value { return false }
        switch NikonSettingCatalogue.setting(for: code)?.format ?? .number {
        case .number: return true
        case .table(let names):
            guard let number = value.uint64Value ?? value.int64Value.map({ UInt64(bitPattern: $0) }) else { return false }
            return names[number] == nil
        default: return false
        }
    }

    public var editor: NikonMenuEditor {
        if reportOnly { return .locked("Reported by the camera") }
        if let changedElsewhere { return .locked(changedElsewhere) }
        guard let descriptor else {
            return .locked("The camera didn't describe this setting, so Viewfinder doesn't change it")
        }
        guard descriptor.isWritable else {
            return .locked("The camera won't change this in its current mode")
        }
        if case .string = descriptor.current { return .text }
        let listed = NikonSettingCatalogue.choices(descriptor)
        if !listed.isEmpty { return .pick(listed) }
        if case .range(let minimum, let maximum, let step) = descriptor.form,
            let low = minimum.int64Value, let high = maximum.int64Value, let by = step.int64Value, by > 0
        {
            return .number(low: low, high: high, step: by)
        }
        return .locked("The camera gave no list of values for this setting")
    }

    public var isChangeable: Bool {
        if case .locked = editor { return false }
        return true
    }

    /// Matches the name, group, note, value or code, ignoring case. Every word must match.
    public func matches(_ query: String) -> Bool {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let haystack = [name, group.rawValue, note ?? "", valueLabel, hexCode, String(format: "%x", code.rawValue)]
            .joined(separator: " ").lowercased()
        return words.allSatisfy { haystack.contains($0) }
    }

    /// The value for a typed number, shaped like the camera's own value.
    public func value(forNumber number: Int64) -> PTPValue? {
        guard case .number(let low, let high, let step) = editor, number >= low, number <= high,
            (number - low) % step == 0
        else { return nil }
        if case .signed = descriptor?.current { return .signed(number) }
        return number >= 0 ? .unsigned(UInt64(number)) : nil
    }
}

/// The whole camera menu, in catalogue order within each group, then unknown codes by number.
public struct NikonSettingsMenu: Sendable, Equatable {
    public private(set) var entries: [NikonMenuEntry]

    public init(entries: [NikonMenuEntry] = []) {
        self.entries = Self.sorted(entries)
    }

    /// The codes to read for a camera: everything it advertises, standard and vendor. A camera
    /// whose lists came back empty gets the catalogue's codes instead.
    public static func codes(for info: NikonCameraInfo?) -> [PTPPropertyCode] {
        guard let info, !(info.standardProperties.isEmpty && info.vendorProperties.isEmpty) else {
            return NikonSettingCatalogue.all.map(\.code)
        }
        var seen = Set<PTPPropertyCode>()
        var codes: [PTPPropertyCode] = []
        for code in info.standardProperties.sorted(by: { $0.rawValue < $1.rawValue })
            + info.vendorProperties.sorted(by: { $0.rawValue < $1.rawValue })
        {
            // A vendor list may carry 0xD1AA both as itself and widened; keep one.
            if seen.insert(code).inserted { codes.append(code) }
        }
        return codes
    }

    public mutating func update(_ entry: NikonMenuEntry) {
        if let index = entries.firstIndex(where: { $0.code == entry.code }) {
            entries[index] = entry
        } else {
            entries = Self.sorted(entries + [entry])
        }
    }

    public func entry(_ code: PTPPropertyCode) -> NikonMenuEntry? {
        entries.first { $0.code == code }
    }

    /// Groups that have at least one entry matching `query`, in the catalogue's group order.
    public func sections(matching query: String) -> [(group: NikonSettingGroup, entries: [NikonMenuEntry])] {
        let matching = entries.filter { $0.matches(query) }
        return NikonSettingGroup.allCases.compactMap { group in
            let rows = matching.filter { $0.group == group }
            return rows.isEmpty ? nil : (group, rows)
        }
    }

    static func sorted(_ entries: [NikonMenuEntry]) -> [NikonMenuEntry] {
        let order = Dictionary(
            NikonSettingCatalogue.all.enumerated().map { ($0.element.code, $0.offset) },
            uniquingKeysWith: { first, _ in first })
        return entries.sorted { lhs, rhs in
            switch (order[lhs.code], order[rhs.code]) {
            case let (left?, right?): return left < right
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return lhs.code.rawValue < rhs.code.rawValue
            }
        }
    }

    public static func == (lhs: NikonSettingsMenu, rhs: NikonSettingsMenu) -> Bool { lhs.entries == rhs.entries }
}

// MARK: Presets

/// A saved group of settings, written to a file and sent back to a camera later.
public struct NikonPreset: Codable, Sendable, Equatable {
    public struct Setting: Codable, Sendable, Equatable {
        public let code: UInt32
        /// The name when it was saved, so a file stays readable on its own.
        public let name: String
        public let value: StoredValue
        /// The value as the menu showed it when saved.
        public let label: String
    }

    /// A camera value in a form JSON keeps exactly.
    public enum StoredValue: Codable, Sendable, Equatable {
        case signed(Int64)
        case unsigned(UInt64)
        case text(String)

        public init?(_ value: PTPValue) {
            switch value {
            case .signed(let number): self = .signed(number)
            case .unsigned(let number): self = .unsigned(number)
            case .string(let text): self = .text(text)
            case .wide, .array: return nil
            }
        }

        public var ptpValue: PTPValue {
            switch self {
            case .signed(let number): .signed(number)
            case .unsigned(let number): .unsigned(number)
            case .text(let text): .string(text)
            }
        }
    }

    public static let fileExtension = "vfpreset"
    public static let currentVersion = 1

    public var version: Int
    public var name: String
    public var camera: String
    public var saved: Date
    public var groups: [String]
    public var settings: [Setting]
    /// App-side monitoring settings, kept as the app encodes them. Nil when not saved.
    public var monitoring: Data?

    public init(
        name: String, camera: String, saved: Date = Date(), groups: [NikonSettingGroup], settings: [Setting],
        monitoring: Data? = nil
    ) {
        self.version = Self.currentVersion
        self.name = name
        self.camera = camera
        // Whole seconds, as the file stores them, so a saved preset reads back equal.
        self.saved = Date(timeIntervalSince1970: saved.timeIntervalSince1970.rounded(.down))
        self.groups = groups.map(\.rawValue)
        self.settings = settings
        self.monitoring = monitoring
    }

    /// Settings in the chosen groups that the camera would let the operator change now.
    public static func capture(
        _ menu: NikonSettingsMenu, groups: Set<NikonSettingGroup>, name: String, camera: String,
        monitoring: Data? = nil
    ) -> NikonPreset {
        let settings = menu.entries.compactMap { entry -> Setting? in
            guard groups.contains(entry.group), entry.isChangeable, let value = entry.value,
                let stored = StoredValue(value)
            else { return nil }
            return Setting(code: entry.code.rawValue, name: entry.name, value: stored, label: entry.valueLabel)
        }
        let ordered = NikonSettingGroup.allCases.filter(groups.contains)
        return NikonPreset(
            name: name, camera: camera, groups: ordered, settings: settings, monitoring: monitoring)
    }

    /// The order to send settings in: ones that change what other settings offer go first.
    public var sendOrder: [Setting] {
        let first: [UInt32] = [
            0x500E,        // exposure mode
            0xD0AF,        // video file type: frame sizes and tone modes depend on it
            0xD0A0,        // frame size and rate
            0x0001_D074,   // shutter type: speed or angle
            0xD23A,        // white balance mode before its Kelvin and fine-tune
            0xD093,        // non-CPU lens number before that lens's data
            0x0001_D04D,   // audio input before its sensitivity
        ]
        let rank = Dictionary(uniqueKeysWithValues: first.enumerated().map { ($0.element, $0.offset) })
        return settings.enumerated().sorted { lhs, rhs in
            let left = rank[lhs.element.code] ?? first.count + lhs.offset
            let right = rank[rhs.element.code] ?? first.count + rhs.offset
            return left < right
        }.map(\.element)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> NikonPreset {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let preset = try decoder.decode(NikonPreset.self, from: data)
        guard preset.version <= currentVersion else { throw NikonPresetError.newerVersion(preset.version) }
        return preset
    }
}

public enum NikonPresetError: Error, Equatable, CustomStringConvertible {
    case newerVersion(Int)

    public var description: String {
        switch self {
        case .newerVersion(let version):
            "This preset was saved by a newer Viewfinder (format \(version)). Update Viewfinder to load it."
        }
    }
}

/// How one preset setting went when it was sent.
public enum NikonPresetOutcome: Sendable, Equatable {
    case applied
    case alreadySet
    case notOffered(String)
    case refused(String)
}

// MARK: Reading the menu and sending presets

extension NikonCamera {
    /// Reads one menu row: the camera's description of the setting, or just its value when the
    /// camera won't describe it. Nil when the camera answers neither.
    public func menuEntry(_ code: PTPPropertyCode) async -> NikonMenuEntry? {
        if let descriptor = try? await session.describe(code) {
            return NikonMenuEntry(code: code, descriptor: descriptor)
        }
        guard let data = try? await session.rawValue(of: code) else { return nil }
        return NikonMenuEntry(code: code, descriptor: nil, readValue: NikonMenuEntry.plainValue(data))
    }

    /// Reads every code in turn. `progress` gets (done, total) after each one.
    public func readMenu(
        _ codes: [PTPPropertyCode], progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> NikonSettingsMenu {
        var entries: [NikonMenuEntry] = []
        for (index, code) in codes.enumerated() {
            if Task.isCancelled { break }
            if let entry = await menuEntry(code) { entries.append(entry) }
            progress?(index + 1, codes.count)
        }
        return NikonSettingsMenu(entries: entries)
    }

    /// Sends a preset's settings in ``NikonPreset/sendOrder``, each checked against the camera's
    /// description as it stands at that moment, and reports how each one went. A setting the
    /// camera doesn't offer, or won't take now, is skipped rather than forced.
    public func send(_ preset: NikonPreset) async -> [(NikonPreset.Setting, NikonPresetOutcome)] {
        var outcomes: [(NikonPreset.Setting, NikonPresetOutcome)] = []
        for setting in preset.sendOrder {
            let code = PTPPropertyCode(setting.code)
            let value = setting.value.ptpValue
            guard let descriptor = try? await session.describe(code) else {
                outcomes.append((setting, .notOffered("This camera doesn't have this setting")))
                continue
            }
            if descriptor.current.sameNumber(as: value) || descriptor.current == value {
                outcomes.append((setting, .alreadySet))
                continue
            }
            do {
                try await session.set(code, to: value)
                outcomes.append((setting, .applied))
            } catch PTPSessionError.notWritable {
                outcomes.append((setting, .notOffered("The camera won't change it in its current mode")))
            } catch PTPSessionError.valueNotAllowed {
                outcomes.append((setting, .notOffered("The camera doesn't offer \(setting.label) right now")))
            } catch {
                outcomes.append((setting, .refused(String(describing: error))))
            }
        }
        return outcomes
    }
}

extension NikonMenuEntry {
    /// A value read without a description: whole numbers of 1, 2, 4 or 8 bytes, otherwise a PTP
    /// string when the bytes form one.
    static func plainValue(_ data: Data) -> PTPValue? {
        if [1, 2, 4, 8].contains(data.count) {
            var number: UInt64 = 0
            for (index, byte) in data.enumerated() { number |= UInt64(byte) << (8 * UInt64(index)) }
            return .unsigned(number)
        }
        return try? PTPValue.decode(data, as: .string)
    }
}
