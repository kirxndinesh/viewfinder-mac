import Foundation
import Testing

@testable import ZRRemote

/// The welcome window's Recent list: order, limit, the list an update starts with, and its words.
@Suite("Recent cameras")
struct RecentCamerasTests {
    static func camera(_ host: String, _ name: String = "Nikon ZR", daysAgo: Int? = 0) -> RecentCamera {
        RecentCamera(host: host, name: name, lastUsed: daysAgo.map { Date(timeIntervalSince1970: 1_000_000 - Double($0) * 86_400) })
    }

    @Test func aConnectionMovesToTheTop() {
        let list = [Self.camera("10.0.0.2"), Self.camera("10.0.0.3")]
        let updated = RecentCameras.recording(Self.camera("10.0.0.3", "Nikon Z6III"), in: list)
        #expect(updated.map(\.host) == ["10.0.0.3", "10.0.0.2"])
        #expect(updated.first?.name == "Nikon Z6III")
    }

    @Test func theListKeepsOnlyTheNewest() {
        let list = (1...RecentCameras.limit).map { Self.camera("10.0.0.\($0)") }
        let updated = RecentCameras.recording(Self.camera("10.0.0.99"), in: list)
        #expect(updated.count == RecentCameras.limit)
        #expect(updated.first?.host == "10.0.0.99")
        #expect(!updated.contains { $0.host == "10.0.0.\(RecentCameras.limit)" })
    }

    @Test func removingTakesOnlyThatAddress() {
        let list = [Self.camera("10.0.0.2"), Self.camera("10.0.0.3")]
        #expect(RecentCameras.removing(host: "10.0.0.2", from: list).map(\.host) == ["10.0.0.3"])
    }

    @Test func anUpdateStartsWithThePairedCameras() {
        // The last address first, then the other paired ones; an unpaired last address is left out.
        let seeded = RecentCameras.seed(lastHost: "10.0.0.9", pairedHosts: ["10.0.0.4", "10.0.0.9"])
        #expect(seeded.map(\.host) == ["10.0.0.9", "10.0.0.4"])
        #expect(seeded.allSatisfy { $0.lastUsed == nil && $0.name == RecentCameras.unnamed })
        #expect(RecentCameras.seed(lastHost: "192.168.1.1", pairedHosts: []).isEmpty)
    }

    @Test func theNameCarriesTheMakerOnce() {
        #expect(RecentCameras.displayName(model: "ZR") == "Nikon ZR")
        #expect(RecentCameras.displayName(model: "NIKON Z 8") == "NIKON Z 8")
        #expect(RecentCameras.displayName(model: "  ") == RecentCameras.unnamed)
    }

    @Test func whenUsedReadsLikeAPerson() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_000_000)
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
        #expect(RecentCameras.whenUsed(now, now: now, calendar: calendar) == "Today")
        #expect(RecentCameras.whenUsed(ago(1), now: now, calendar: calendar) == "Yesterday")
        #expect(RecentCameras.whenUsed(ago(3), now: now, calendar: calendar) == "3 days ago")
        #expect(RecentCameras.whenUsed(nil, now: now, calendar: calendar) == nil)
    }

    @Test func theListSurvivesARelaunch() throws {
        let suite = "RecentCamerasTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let list = [Self.camera("10.0.0.2"), Self.camera("10.0.0.3", daysAgo: nil)]
        RecentCameras.save(list, defaults)
        #expect(RecentCameras.load(defaults) == list)
    }
}
