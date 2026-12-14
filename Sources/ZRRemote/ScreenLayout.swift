import Foundation
import SwiftUI

// Rearrangeable layout: the order and visibility of the exposure strip's menus and of the
// inspector's panels, and whether the inspector shows. Layouts can be saved by name and switched
// from the View menu. The record button, the picture and its edge strips never move.

/// A menu on the exposure strip along the bottom of the picture.
enum StripItem: String, CaseIterable, Codable, Identifiable {
    case iso, shutter, iris, whiteBalance, focus
    var id: Self { self }
    var label: String {
        switch self {
        case .iso: "ISO"
        case .shutter: "Shutter"
        case .iris: "Iris"
        case .whiteBalance: "White balance"
        case .focus: "Focus mode"
        }
    }
}

/// A panel of the inspector, below the record controls.
enum InspectorPanel: String, CaseIterable, Codable, Identifiable {
    case camera, recording, exposure, focus, audio, stabilisation, tools, picture, monitoring, log
    var id: Self { self }
    var label: String {
        switch self {
        case .camera: "Camera"
        case .recording: "Recording"
        case .exposure: "Exposure"
        case .focus: "Focus"
        case .audio: "Audio"
        case .stabilisation: "Stabilisation"
        case .tools: "Camera tools"
        case .picture: "Picture"
        case .monitoring: "Monitoring"
        case .log: "Connection log"
        }
    }
}

struct ScreenLayout: Codable, Equatable {
    var strip: [StripItem] = StripItem.allCases
    var hiddenStrip: Set<StripItem> = []
    var panels: [InspectorPanel] = InspectorPanel.allCases
    var hiddenPanels: Set<InspectorPanel> = []
    var inspectorVisible = true
    /// The inspector as pages of tiles instead of panels (View > Tile Pages).
    var tilePages = false

    static let standard = ScreenLayout()

    var visibleStrip: [StripItem] { strip.filter { !hiddenStrip.contains($0) } }
    var visiblePanels: [InspectorPanel] { panels.filter { !hiddenPanels.contains($0) } }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case strip, hiddenStrip, panels, hiddenPanels, inspectorVisible, tilePages
    }

    /// Items this build doesn't know are dropped; items a layout doesn't mention (added in a later
    /// build) go at the end, shown. A layout never loses a control.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func names(_ key: CodingKeys) -> [String] { (try? c.decodeIfPresent([String].self, forKey: key)) ?? nil ?? [] }
        strip = Self.complete(names(.strip).compactMap(StripItem.init(rawValue:)))
        hiddenStrip = Set(names(.hiddenStrip).compactMap(StripItem.init(rawValue:)))
        panels = Self.complete(names(.panels).compactMap(InspectorPanel.init(rawValue:)))
        hiddenPanels = Set(names(.hiddenPanels).compactMap(InspectorPanel.init(rawValue:)))
        inspectorVisible = (try? c.decodeIfPresent(Bool.self, forKey: .inspectorVisible)) ?? nil ?? true
        // Layouts saved before tile pages existed open with the panels.
        tilePages = (try? c.decodeIfPresent(Bool.self, forKey: .tilePages)) ?? nil ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(strip.map(\.rawValue), forKey: .strip)
        try c.encode(hiddenStrip.map(\.rawValue).sorted(), forKey: .hiddenStrip)
        try c.encode(panels.map(\.rawValue), forKey: .panels)
        try c.encode(hiddenPanels.map(\.rawValue).sorted(), forKey: .hiddenPanels)
        try c.encode(inspectorVisible, forKey: .inspectorVisible)
        try c.encode(tilePages, forKey: .tilePages)
    }

    static func complete<T: CaseIterable & Hashable>(_ known: [T]) -> [T] {
        var seen = Set<T>()
        var out = known.filter { seen.insert($0).inserted }
        for item in T.allCases where !seen.contains(item) { out.append(item) }
        return out
    }

    /// Moves one item up (−1) or down (+1).
    static func moved<T: Equatable>(_ list: [T], _ item: T, by step: Int) -> [T] {
        guard let i = list.firstIndex(of: item) else { return list }
        let j = i + step
        guard list.indices.contains(j) else { return list }
        var out = list
        out.swapAt(i, j)
        return out
    }
}

struct NamedLayout: Codable, Equatable, Identifiable {
    var name: String
    var layout: ScreenLayout
    var id: String { name }
}

@MainActor
final class LayoutStore: ObservableObject {
    @Published var current: ScreenLayout {
        didSet { if current != oldValue { Self.store(current, key: Self.currentKey) } }
    }
    @Published private(set) var saved: [NamedLayout]

    private static let currentKey = "screenLayout"
    private static let savedKey = "savedLayouts"

    init() {
        current = Self.read(ScreenLayout.self, key: Self.currentKey) ?? .standard
        saved = Self.read([NamedLayout].self, key: Self.savedKey) ?? []
    }

    /// Saves the current layout (with the inspector's state now) under `name`, replacing one of
    /// the same name.
    func save(as name: String, inspectorVisible: Bool) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var layout = current
        layout.inspectorVisible = inspectorVisible
        if let i = saved.firstIndex(where: { $0.name == name }) {
            saved[i].layout = layout
        } else {
            saved.append(NamedLayout(name: name, layout: layout))
        }
        Self.store(saved, key: Self.savedKey)
    }

    func apply(_ named: NamedLayout, to controller: CameraController) {
        current = named.layout
        controller.sidebarVisible = named.layout.inspectorVisible
    }

    func delete(_ name: String) {
        saved.removeAll { $0.name == name }
        Self.store(saved, key: Self.savedKey)
    }

    func reset() { current = .standard }

    private static func read<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func store<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }
}
