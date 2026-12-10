import Foundation
import Testing

@testable import ZRRemote

@Suite("Tile pages")
struct TilePagesTests {
    /// Every half unit of the grid is covered by exactly one tile.
    @Test(arguments: TilePage.allCases, TileArrangement.allCases)
    func tilesCoverTheGridOnce(page: TilePage, arrangement: TileArrangement) {
        let columns = Int(arrangement.columns * 2)
        let rows = Int(arrangement.rows * 2)
        var cover = Array(repeating: 0, count: columns * rows)
        for tile in page.tiles(arrangement) {
            let frame = tile.frame
            #expect(frame.maxX <= arrangement.columns && frame.maxY <= arrangement.rows, "\(tile.kind) at \(frame)")
            for y in Int(frame.minY * 2)..<Int(frame.maxY * 2) {
                for x in Int(frame.minX * 2)..<Int(frame.maxX * 2) where x < columns && y < rows {
                    cover[y * columns + x] += 1
                }
            }
        }
        #expect(cover.allSatisfy { $0 == 1 }, "page \(page.rawValue), \(arrangement)")
    }

    /// The tall arrangement moves tiles but never drops or adds one.
    @Test(arguments: TilePage.allCases)
    func bothArrangementsHoldTheSameTiles(page: TilePage) {
        func kinds(_ arrangement: TileArrangement) -> [String] {
            page.tiles(arrangement).map { String(describing: $0.kind) }.sorted()
        }
        #expect(kinds(.wide) == kinds(.tall))
    }

    /// No page leaves a blank, in either arrangement.
    @Test(arguments: TilePage.allCases, TileArrangement.allCases)
    func pagesHaveNoBlanks(page: TilePage, arrangement: TileArrangement) {
        let blanks = page.tiles(arrangement).filter {
            if case .empty = $0.kind { true } else { false }
        }
        #expect(blanks.isEmpty)
    }

    /// Each option has one place: no tile is on two pages, or twice on one.
    @Test func noTileIsOnTwoPages() {
        let all = TilePage.allCases.flatMap { $0.tiles(.wide) }.map { String(describing: $0.kind) }
        let repeated = Dictionary(grouping: all, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        #expect(repeated.isEmpty, "\(repeated)")
    }

    /// The front page holds what changes all day: record, the format, the exposure four, the scopes,
    /// and the switches for the picture flipped most, the virtual horizon and Rotate among them.
    @Test func theFrontPageHoldsTheEverydayControls() {
        let main = Set(TilePage.main.tiles(.wide).map { String(describing: $0.kind) })
        for kind in [TileKind.record, .frameRate, .frameSize, .iso, .shutter, .aperture, .whiteBalance,
                     .histogram, .waveform, .peaking, .zebras, .falseColor, .lut, .magnify, .level,
                     .lensMonitor(.rotation), .lensMonitor(.overlay(.thirds)), .lensMonitor(.overlay(.center))] {
            #expect(main.contains(String(describing: kind)), "\(kind)")
        }
    }

    /// Three pages; a page saved by the earlier four-page layout opens the first.
    @Test func threePages() {
        #expect(TilePage.allCases.map(\.rawValue) == [1, 2, 3])
        #expect(TilePage(rawValue: 4) == nil)
    }

    @Test func zoomMemoryKeepsThreeSlots() {
        #expect(ZoomMemory.slots(ZoomMemory.empty) == [nil, nil, nil])
        let stored = ZoomMemory.setting(1, to: 420, in: ZoomMemory.empty)
        #expect(stored == "-,420,-")
        #expect(ZoomMemory.slots(stored) == [nil, 420, nil])
        #expect(ZoomMemory.setting(1, to: nil, in: stored) == ZoomMemory.empty)
        // A value saved short or damaged reads as empty slots, and a slot out of range changes nothing.
        #expect(ZoomMemory.slots("7") == [7, nil, nil])
        #expect(ZoomMemory.slots("x,,9") == [nil, nil, 9])
        #expect(ZoomMemory.setting(5, to: 1, in: stored) == stored)
    }

    @Test func aTallInspectorGetsSixColumnsThatFillItsHeight() {
        // The inspector's tile space in a full-height window on a 14-inch MacBook Pro.
        let fit = TileFit.best(in: CGSize(width: 304, height: 806))
        #expect(fit.arrangement == .tall)
        #expect(fit.size.width <= 304 && fit.size.width > 300)
        #expect(fit.size.height <= 806 && fit.size.height > 798)
    }

    @Test func fullScreenAlsoGetsSixColumnsThatFillItsHeight() {
        // Full screen on the same Mac: no menu bar, so 33 points taller than a full-height window.
        let fit = TileFit.best(in: CGSize(width: 304, height: 839))
        #expect(fit.arrangement == .tall)
        #expect(fit.size.height <= 839 && fit.size.height > 831)
        #expect(abs(fit.row - fit.column) < 3)
    }

    @Test func aShortInspectorKeepsEightColumns() {
        let fit = TileFit.best(in: CGSize(width: 304, height: 420))
        #expect(fit.arrangement == .wide)
        #expect(fit.column == 38)
        #expect(fit.size.height <= 420 && fit.size.height > 410)
    }

    @Test func aVeryShortInspectorScrollsRatherThanSquash() {
        let fit = TileFit.best(in: CGSize(width: 304, height: 200))
        #expect(fit.arrangement == .wide)
        #expect(fit.row == TileMetrics.minimumRow)
    }
}
