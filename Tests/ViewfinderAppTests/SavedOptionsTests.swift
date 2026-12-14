import Foundation
import Testing
import ViewfinderPicture

@testable import ZRRemote

@Suite("Saved monitor options")
struct SavedOptionsTests {
    /// What the app saved on this Mac before batch 2 (frame guide, flips and the rest didn't exist).
    static let savedBefore = #"{"vectorscope":false,"zebraLevel":95,"waveform":true,"lut":"nlog709","centerMark":false,"zebra":true,"frameGuide":"off","falseColorScale":"IRE","peakingColor":"Red","grid":true,"zebraMidtone":false,"peaking":true,"parade":false,"peakingSensitivity":"Low","histogram":false,"falseColor":false,"signal":"auto"}"#

    @Test func everyEarlierChoiceSurvives() {
        let o = MonitorOptions.decode(Data(Self.savedBefore.utf8))
        #expect(o.lut == "nlog709")
        #expect(o.peaking && o.peakingColor == .red && o.peakingSensitivity == .low)
        #expect(o.zebra && o.zebraLevel == 95 && !o.zebraMidtone)
        #expect(!o.falseColor && o.falseColorScale == .ire)
        #expect(o.waveform && !o.histogram && !o.parade && !o.vectorscope)
        #expect(o.signal == .auto && o.grid && !o.centerMark && o.frameGuide == .off)
        // New fields start at their defaults.
        #expect(!o.flipHorizontal && !o.flipVertical && o.desqueeze == 1 && !o.broadcastSafe)
        #expect(o.guides.count == 3 && o.activeGuides.isEmpty)
    }

    @Test func theOldSingleGuideBecomesTheFirstSlot() {
        let json = Self.savedBefore.replacingOccurrences(of: #""frameGuide":"off""#, with: #""frameGuide":"2.39:1""#)
        let o = MonitorOptions.decode(Data(json.utf8))
        #expect(o.guides[0].ratio == .scope)
        #expect(o.guides[0].shade == 0.5 && o.guides[1].ratio == .off)
    }

    @Test func oneBadValueDoesNotResetTheRest() {
        let json = Self.savedBefore.replacingOccurrences(of: #""peakingColor":"Red""#, with: #""peakingColor":"Mauve""#)
        let o = MonitorOptions.decode(Data(json.utf8))
        #expect(o.peakingColor == .red)  // the default, since Mauve isn't a colour here
        #expect(o.lut == "nlog709" && o.peaking && o.grid)
    }

    @Test func newChoicesRoundTrip() throws {
        var o = MonitorOptions()
        o.flipHorizontal = true
        o.desqueeze = 1.33
        o.broadcastSafe = true
        o.broadcastSafeRule = .videoLevels
        o.signal = .log3G10
        o.guides[1] = FrameGuideSpec(ratio: .custom, colour: .red, shade: 0.2)
        o.guides[1].customRatio = 2.76
        o.guides[1].offsetX = -0.5
        let data = try JSONEncoder().encode(o)
        #expect(MonitorOptions.decode(data) == o)
        // Older builds still find a frame guide they know.
        o.frameGuide = .custom
        let older = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(o)) as? [String: Any]
        #expect(older?["frameGuide"] as? String == "off")
    }

    @Test func guideAreaStaysInsideThePicture() throws {
        var g = FrameGuideSpec(ratio: .scope)
        let picture = CGRect(x: 10, y: 20, width: 160, height: 90)
        let centred = try #require(g.area(in: picture))
        #expect(abs(centred.width - 160) < 1e-9 && abs(centred.height - 160 / 2.39) < 1e-9)
        #expect(abs(centred.midY - picture.midY) < 1e-9)
        g.offsetY = 1
        let low = try #require(g.area(in: picture))
        #expect(abs(low.maxY - picture.maxY) < 1e-9)
        g.ratio = .custom
        g.customRatio = 1
        g.offsetX = -1
        let square = try #require(g.area(in: picture))
        #expect(square.minX == picture.minX && square.width == 90)
        #expect(FrameGuideSpec().area(in: picture) == nil)
    }
}
