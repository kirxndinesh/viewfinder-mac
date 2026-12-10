import Foundation
import Testing
import ViewfinderNikon

@testable import ZRRemote

@Suite("Warnings bar")
struct WarningsTests {
    typealias Card = OnSetWarnings.Card

    static let roomy = Card(slot: 1, freeBytes: 97_000_000_000, capacityBytes: 128_000_000_000, minutesLeft: 26, reportedFull: false)

    @Test func quietWhenAllIsWell() {
        let i = OnSetWarnings.Inputs(cards: [Self.roomy], battery: .bars(4), onExternalPower: false)
        #expect(OnSetWarnings.evaluate(i).isEmpty)
        var off = i
        off.connected = false
        off.cards = []
        #expect(OnSetWarnings.evaluate(off).isEmpty)
    }

    @Test func noCardOnlyOnceStorageWasRead() {
        var i = OnSetWarnings.Inputs()
        i.cardsRead = false
        #expect(OnSetWarnings.evaluate(i).isEmpty)
        i.cardsRead = true
        #expect(OnSetWarnings.evaluate(i).map(\.kind) == [.noCard])
    }

    @Test func cardsFullAndLow() {
        var full = Self.roomy
        full.reportedFull = true
        var low = Self.roomy
        low.slot = 2
        low.minutesLeft = 6
        let kinds = OnSetWarnings.evaluate(.init(cards: [full, low])).map(\.kind)
        #expect(kinds == [.cardFull, .cardLow])
        #expect(OnSetWarnings.evaluate(.init(cards: [low])).first?.text == "Card 2: about 6 min left")
        var nearlyEmpty = Self.roomy
        nearlyEmpty.minutesLeft = nil
        nearlyEmpty.freeBytes = 2_000_000_000
        #expect(OnSetWarnings.evaluate(.init(cards: [nearlyEmpty])).first?.text == "Card 1 almost full")
    }

    @Test func batteryOnlyWhenNotOnExternalPower() {
        #expect(OnSetWarnings.evaluate(.init(cards: [Self.roomy], battery: .bars(1), onExternalPower: false)).map(\.kind) == [.batteryLow])
        #expect(OnSetWarnings.evaluate(.init(cards: [Self.roomy], battery: .bars(1), onExternalPower: true)).isEmpty)
        #expect(OnSetWarnings.evaluate(.init(cards: [Self.roomy], battery: .critical)).first?.text == "Battery critical")
    }

    @Test func refusedRecordClearsOnceRolling() {
        var i = OnSetWarnings.Inputs(cards: [Self.roomy], recordRefused: true, isRecording: false)
        #expect(OnSetWarnings.evaluate(i).map(\.kind) == [.recordRefused])
        i.isRecording = true
        #expect(OnSetWarnings.evaluate(i).isEmpty)
    }

    @Test func cameraWarningBitsAreShownRawNotNamed() {
        let w = OnSetWarnings.evaluate(.init(cards: [Self.roomy], cameraWarningBits: 0x40))
        #expect(w.map(\.text) == ["Camera warning 0x40"])
        #expect(!w[0].text.localizedCaseInsensitiveContains("heat"))
    }
}

@Suite("Screen layouts")
struct LayoutTests {
    @Test func unknownItemsDropAndMissingOnesAppear() throws {
        let json = #"{"strip":["focus","iso","zoom"],"hiddenStrip":["iso","zoom"],"panels":["log","camera"],"hiddenPanels":[],"inspectorVisible":false}"#
        let layout = try JSONDecoder().decode(ScreenLayout.self, from: Data(json.utf8))
        #expect(layout.strip == [.focus, .iso, .shutter, .iris, .whiteBalance])
        #expect(layout.visibleStrip == [.focus, .shutter, .iris, .whiteBalance])
        #expect(layout.panels.prefix(2) == [.log, .camera] && layout.panels.count == InspectorPanel.allCases.count)
        #expect(!layout.inspectorVisible)
    }

    @Test func roundTripsAndMoves() throws {
        var layout = ScreenLayout()
        layout.strip = ScreenLayout.moved(layout.strip, .focus, by: -1)
        #expect(layout.strip == [.iso, .shutter, .iris, .focus, .whiteBalance])
        #expect(ScreenLayout.moved(layout.strip, .iso, by: -1) == layout.strip)
        layout.hiddenPanels = [.audio]
        let back = try JSONDecoder().decode(ScreenLayout.self, from: JSONEncoder().encode(layout))
        #expect(back == layout)
        #expect(!back.visiblePanels.contains(.audio))
    }
}
