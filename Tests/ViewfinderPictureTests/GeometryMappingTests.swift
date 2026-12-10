import CoreGraphics
import Foundation
import Testing

@testable import ViewfinderPicture

@Suite("Geometry mapping")
struct GeometryMappingTests {
    static let magnifies: [CGRect?] = [
        nil, CGRect(x: 0, y: 0, width: 0.5, height: 0.5), CGRect(x: 0.3, y: 0.2, width: 0.25, height: 0.25),
        CGRect(x: 0, y: 0.25, width: 1, height: 0.5),
    ]

    static var geometries: [PictureGeometry] {
        var all: [PictureGeometry] = []
        for h in [false, true] {
            for v in [false, true] {
                for d in [1.0, 1.33, 2.0] {
                    for m in magnifies {
                        all.append(PictureGeometry(flipHorizontal: h, flipVertical: v, desqueeze: d, magnify: m))
                    }
                }
            }
        }
        return all
    }

    @Test func roundTripsEveryCombination() {
        let points = [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.1, y: 0.9), CGPoint(x: 0.42, y: 0.3), CGPoint(x: 0.7, y: 0.6)]
        for g in Self.geometries {
            for p in points {
                if let shown = g.shownPoint(fromSource: p) {
                    let back = g.sourcePoint(fromShown: shown)
                    #expect(abs(back.x - p.x) < 1e-9 && abs(back.y - p.y) < 1e-9, "\(g) \(p)")
                }
                // Every point on screen maps back to a camera point that shows there.
                let source = g.sourcePoint(fromShown: p)
                let again = g.shownPoint(fromSource: source)
                #expect(again.map { abs($0.x - p.x) < 1e-9 && abs($0.y - p.y) < 1e-9 } == true, "\(g) \(p)")
            }
        }
    }

    @Test func roundTripsThroughEveryQuarterTurn() {
        // The app turns the shown picture last; its inverse runs first on a click.
        func turn(_ p: CGPoint, _ turns: Int) -> CGPoint {
            switch ((turns % 4) + 4) % 4 {
            case 1: CGPoint(x: 1 - p.y, y: p.x)
            case 2: CGPoint(x: 1 - p.x, y: 1 - p.y)
            case 3: CGPoint(x: p.y, y: 1 - p.x)
            default: p
            }
        }
        func unturn(_ p: CGPoint, _ turns: Int) -> CGPoint {
            switch ((turns % 4) + 4) % 4 {
            case 1: CGPoint(x: p.y, y: 1 - p.x)
            case 2: CGPoint(x: 1 - p.x, y: 1 - p.y)
            case 3: CGPoint(x: 1 - p.y, y: p.x)
            default: p
            }
        }
        let p = CGPoint(x: 0.4, y: 0.45)
        for g in Self.geometries {
            for turns in 0..<4 {
                guard let shown = g.shownPoint(fromSource: p) else { continue }
                let onScreen = turn(shown, turns)
                let back = g.sourcePoint(fromShown: unturn(onScreen, turns))
                #expect(abs(back.x - p.x) < 1e-9 && abs(back.y - p.y) < 1e-9)
            }
        }
    }

    @Test func pointsOutsideTheMagnifiedAreaAreHidden() {
        let g = PictureGeometry(magnify: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        #expect(g.shownPoint(fromSource: CGPoint(x: 0.75, y: 0.75)) == nil)
        #expect(g.shownPoint(fromSource: CGPoint(x: 0.25, y: 0.25)) == CGPoint(x: 0.5, y: 0.5))
        #expect(g.magnification == 2)
        #expect(g.shownSize(fromSource: CGSize(width: 0.1, height: 0.2)) == CGSize(width: 0.2, height: 0.4))
    }

    @Test func flipsMirrorPointsAndRoll() {
        let g = PictureGeometry(flipHorizontal: true)
        #expect(g.shownPoint(fromSource: CGPoint(x: 0.2, y: 0.3)) == CGPoint(x: 0.8, y: 0.3))
        #expect(g.shownRoll(4) == -4)
        #expect(PictureGeometry(flipHorizontal: true, flipVertical: true).shownRoll(4) == 4)
    }

    @Test func magnifyRectFollowsTheFocusPointAndStaysInside() throws {
        let rect = try #require(
            PictureGeometry.magnifyRect(zoom: 2, centredOn: CGPoint(x: 0.6, y: 0.5), flipHorizontal: false, flipVertical: false))
        #expect(abs(rect.midX - 0.6) < 1e-9 && rect.width == 0.5)
        // Near the corner it slides in rather than showing past the edge.
        let corner = try #require(
            PictureGeometry.magnifyRect(zoom: 4, centredOn: CGPoint(x: 0.02, y: 0.98), flipHorizontal: false, flipVertical: false))
        #expect(corner.minX == 0 && corner.maxY == 1)
        // With a flip, the rect is in the mirrored picture, and the focus point stays centred.
        let mirrored = try #require(
            PictureGeometry.magnifyRect(zoom: 2, centredOn: CGPoint(x: 0.4, y: 0.5), flipHorizontal: true, flipVertical: false))
        let g = PictureGeometry(flipHorizontal: true, magnify: mirrored)
        let centre = try #require(g.shownPoint(fromSource: CGPoint(x: 0.4, y: 0.5)))
        #expect(abs(centre.x - 0.5) < 1e-9 && abs(centre.y - 0.5) < 1e-9)
        #expect(PictureGeometry.magnifyRect(zoom: 1, centredOn: .zero, flipHorizontal: false, flipVertical: false) == nil)
    }

    /// The mapping against the compositor itself: a dot in the source lands where the mapping says.
    @Test func mappingMatchesRenderedPixels() {
        let size = 96
        let dot = CGPoint(x: 0.375, y: 0.3125)  // pixel (36, 30) of 96×96
        let source = Bitmap(width: size, height: size) { x, y in
            abs(x - 36) <= 1 && abs(y - 30) <= 1 ? (255, 255, 255) : (0, 0, 0)
        }
        let cases: [PictureGeometry] = [
            PictureGeometry(flipHorizontal: true),
            PictureGeometry(flipVertical: true, desqueeze: 1.5),
            PictureGeometry(magnify: CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.5)),
            PictureGeometry(flipHorizontal: true, flipVertical: true, magnify: CGRect(x: 0.4, y: 0.5, width: 0.5, height: 0.5)),
        ]
        for g in cases {
            var effects = PictureEffects()
            effects.geometry = g
            let out = render(source, effects)
            guard let shown = g.shownPoint(fromSource: CGPoint(x: dot.x + 0.5 / CGFloat(size), y: dot.y + 0.5 / CGFloat(size)))
            else {
                Issue.record("dot left the view for \(g)")
                continue
            }
            // Centroid of the bright pixels.
            var sx = 0.0, sy = 0.0, n = 0.0
            for y in 0..<out.height {
                for x in 0..<out.width where out.pixel(x, y).0 > 128 {
                    sx += Double(x) + 0.5
                    sy += Double(y) + 0.5
                    n += 1
                }
            }
            #expect(n > 0)
            let cx = sx / n / Double(out.width)
            let cy = sy / n / Double(out.height)
            #expect(abs(cx - Double(shown.x)) < 0.02 && abs(cy - Double(shown.y)) < 0.02, "\(g): \(cx),\(cy) vs \(shown)")
        }
    }
}
