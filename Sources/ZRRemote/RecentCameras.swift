import Foundation

/// A Wi-Fi camera this Mac has connected to, for the welcome window's Recent list.
///
/// Only Wi-Fi cameras are kept: a camera on the cable connects by itself when it is plugged in,
/// so a remembered USB-C entry would be a row with nothing to press.
struct RecentCamera: Codable, Equatable, Identifiable, Sendable {
    var host: String
    var name: String
    /// Nil for an address carried over from before the list existed (paired, never dated).
    var lastUsed: Date?
    var id: String { host }
}

/// The Recent list's rules, kept apart from UserDefaults so they can be tested.
enum RecentCameras {
    static let defaultsKey = "recentCameras"
    static let limit = 6
    /// The name a camera gets before it has told us its model.
    static let unnamed = "Nikon camera"

    /// `camera` moves to the top; an older entry for the same address is replaced, and the list
    /// keeps the `limit` most recent.
    static func recording(_ camera: RecentCamera, in list: [RecentCamera]) -> [RecentCamera] {
        Array(([camera] + list.filter { $0.host != camera.host }).prefix(limit))
    }

    static func removing(host: String, from list: [RecentCamera]) -> [RecentCamera] {
        list.filter { $0.host != host }
    }

    /// The list a Mac starts with when it has none saved yet: the last address typed, then the
    /// other paired addresses, so an update doesn't lose the camera someone already uses.
    static func seed(lastHost: String?, pairedHosts: [String]) -> [RecentCamera] {
        var hosts: [String] = []
        if let lastHost, pairedHosts.contains(lastHost) { hosts.append(lastHost) }
        hosts += pairedHosts.sorted().filter { !hosts.contains($0) }
        return hosts.prefix(limit).map { RecentCamera(host: $0, name: unnamed, lastUsed: nil) }
    }

    /// "Nikon ZR" from the camera's own model string, which may or may not carry the maker.
    static func displayName(model: String) -> String {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return unnamed }
        return model.lowercased().hasPrefix("nikon") ? model : "Nikon \(model)"
    }

    /// "Today", "Yesterday", "3 days ago"; nothing when the date isn't known (an address carried
    /// over from before the list existed: its row already says "paired").
    static func whenUsed(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let date else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2..<7: return "\(days) days ago"
        default: return date.formatted(.dateTime.day().month(.abbreviated))
        }
    }

    static func load(_ defaults: UserDefaults = .standard) -> [RecentCamera]? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode([RecentCamera].self, from: data)
    }

    static func save(_ list: [RecentCamera], _ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: defaultsKey) }
    }
}
