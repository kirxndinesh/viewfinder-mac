import SwiftUI
import ViewfinderPicture

// Scope panels and framing guides. The numbers come from the picture module's `ScopeTap`; these
// views only draw them. Panels sit upright over the picture whatever its rotation.

/// The enabled scopes in a row along the bottom of the picture, shrunk to fit its width.
struct ScopesOverlay: View {
    @EnvironmentObject private var scopes: ScopeFeed
    @EnvironmentObject private var monitor: MonitorSettings
    /// The width the row may use.
    let maxWidth: CGFloat

    var body: some View {
        let options = monitor.options
        if options.scopeCount > 0, let bundle = scopes.bundle {
            let levels = LevelAxis.table(for: bundle.transfer, clipByte: bundle.clipByte)
            let wide = [options.histogram, options.waveform, options.parade].filter { $0 }.count
            // The vectorscope stays square; the others share what is left, 120 to 240 points each.
            let square: CGFloat = options.vectorscope ? min(140, max(100, maxWidth / 4)) : 0
            let remaining = maxWidth - square
            let width = wide > 0 ? min(240, max(120, remaining / CGFloat(wide))) : 0
            let height = min(120, max(80, width * 0.55))
            // Docked flush to the picture's bottom-left corner, separated by seams like the strips.
            HStack(alignment: .bottom, spacing: 0) {
                if options.histogram {
                    ScopePanel(title: "Histogram", size: CGSize(width: width, height: height)) {
                        HistogramScope(display: bundle.histogramCurves)
                    }
                }
                if options.waveform {
                    ScopePanel(title: "Waveform", size: CGSize(width: width, height: height)) {
                        WaveformScope(points: bundle.points, levels: levels)
                    }
                }
                if options.parade {
                    ScopePanel(title: "Parade", size: CGSize(width: width, height: height)) {
                        ParadeScope(points: bundle.points, levels: levels)
                    }
                }
                if options.vectorscope {
                    ScopePanel(title: "Vectorscope", size: CGSize(width: square, height: square)) {
                        VectorScope(points: bundle.vectorscopePoints)
                    }
                }
            }
            .frame(maxWidth: maxWidth, alignment: .leading)
        }
    }
}

private struct ScopePanel<Content: View>: View {
    let title: String
    let size: CGSize
    @ViewBuilder var content: Content

    var body: some View {
        ZStack(alignment: .topLeading) {
            content
                .padding(
                    EdgeInsets(
                        top: DS.Space.space16, leading: DS.Space.space6, bottom: DS.Space.space6,
                        trailing: DS.Space.space6))
            Text(title)
                .font(DS.Typography.labelSm.width(.condensed))
                .foregroundStyle(Theme.edgeInk)
                .padding(.horizontal, DS.Space.space6)
                .padding(.top, DS.Space.space2)
        }
        .frame(width: size.width, height: size.height)
        .background(Theme.scrim)
        .overlay(alignment: .top) { Seam() }
        .overlay(alignment: .trailing) { Seam(axis: .vertical) }
        // A click on a scope must not move the focus point underneath it.
        .contentShape(Rectangle())
        .onTapGesture {}
    }
}

/// Waveform axis: 0 at the bottom, 100 at the top, a little headroom for super-white.
private func levelY(_ level: Float, height: CGFloat) -> CGFloat {
    let clamped = min(max(CGFloat(level), -4), 108)
    return height - (clamped + 4) / 112 * height
}

private func drawLevelGrid(_ context: GraphicsContext, size: CGSize, columns: Int = 1) {
    for (level, opacity) in [(0, 0.35), (50, 0.2), (100, 0.35)] as [(Float, Double)] {
        var line = Path()
        let y = levelY(level, height: size.height)
        line.move(to: CGPoint(x: 0, y: y))
        line.addLine(to: CGPoint(x: size.width, y: y))
        context.stroke(line, with: .color(.white.opacity(opacity)), lineWidth: 0.5)
    }
    for column in 1..<max(columns, 1) {
        var line = Path()
        let x = size.width * CGFloat(column) / CGFloat(columns)
        line.move(to: CGPoint(x: x, y: 0))
        line.addLine(to: CGPoint(x: x, y: size.height))
        context.stroke(line, with: .color(.white.opacity(0.25)), lineWidth: 0.5)
    }
}

struct HistogramScope: View {
    let display: HistogramCurves

    var body: some View {
        Canvas { context, size in
            let channels: [([Float], Color)] = [
                (display.red, .red), (display.green, .green), (display.blue, .blue),
            ]
            let peak = max(
                display.luma.max() ?? 0, display.red.max() ?? 0, display.green.max() ?? 0,
                display.blue.max() ?? 0)
            guard peak > 0 else { return }
            func path(_ values: [Float], closed: Bool) -> Path {
                var path = Path()
                let count = values.count
                guard count > 1 else { return path }
                if closed { path.move(to: CGPoint(x: 0, y: size.height)) }
                for (index, value) in values.enumerated() {
                    let point = CGPoint(
                        x: size.width * CGFloat(index) / CGFloat(count - 1),
                        y: size.height - CGFloat(value / peak) * size.height)
                    if index == 0, !closed { path.move(to: point) } else { path.addLine(to: point) }
                }
                if closed {
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.closeSubpath()
                }
                return path
            }
            var additive = context
            additive.blendMode = .plusLighter
            for (values, color) in channels {
                additive.fill(path(values, closed: true), with: .color(color.opacity(0.4)))
            }
            context.stroke(path(display.luma, closed: false), with: .color(.white.opacity(0.85)), lineWidth: 1)
        }
    }
}

struct WaveformScope: View {
    let points: [TapPoint]
    let levels: [Float]

    var body: some View {
        Canvas { context, size in
            drawLevelGrid(context, size: size)
            var trace = Path()
            for point in points {
                trace.addRect(
                    CGRect(
                        x: point.xRatio * size.width,
                        y: levelY(levels[Int(point.luma)], height: size.height), width: 1.2, height: 1.2))
            }
            context.fill(trace, with: .color(DS.Colors.chartScopeTrace.opacity(0.5)))
        }
    }
}

private struct ParadeScope: View {
    let points: [TapPoint]
    let levels: [Float]

    var body: some View {
        Canvas { context, size in
            drawLevelGrid(context, size: size, columns: 3)
            let third = size.width / 3
            var red = Path()
            var green = Path()
            var blue = Path()
            for point in points {
                let x = point.xRatio * third
                red.addRect(
                    CGRect(x: x, y: levelY(levels[Int(point.red)], height: size.height), width: 1.2, height: 1.2))
                green.addRect(
                    CGRect(
                        x: third + x, y: levelY(levels[Int(point.green)], height: size.height), width: 1.2,
                        height: 1.2))
                blue.addRect(
                    CGRect(
                        x: 2 * third + x, y: levelY(levels[Int(point.blue)], height: size.height),
                        width: 1.2, height: 1.2))
            }
            context.fill(red, with: .color(DS.Colors.chartScopeRed.opacity(0.55)))
            context.fill(green, with: .color(DS.Colors.chartScopeGreen.opacity(0.55)))
            context.fill(blue, with: .color(DS.Colors.chartScopeBlue.opacity(0.65)))
        }
    }
}

private struct VectorScope: View {
    let points: [TapPoint]

    /// 75% colour bar targets, placed with the same Rec.709 Cb/Cr maths as the trace.
    private static let targets: [(String, UInt8, UInt8, UInt8)] = [
        ("R", 191, 0, 0), ("Yl", 191, 191, 0), ("G", 0, 191, 0),
        ("Cy", 0, 191, 191), ("B", 0, 0, 191), ("Mg", 191, 0, 191),
    ]

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = side / 2 - 2
            // Cb and Cr each reach ±0.5 at full saturation.
            let scale = radius / 0.5
            func position(cb: Double, cr: Double) -> CGPoint {
                CGPoint(x: center.x + cb * scale, y: center.y - cr * scale)
            }

            let ring = Path(
                ellipseIn: CGRect(
                    x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            context.stroke(ring, with: .color(.white.opacity(0.3)), lineWidth: 0.5)
            var cross = Path()
            cross.move(to: CGPoint(x: center.x - radius, y: center.y))
            cross.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            cross.move(to: CGPoint(x: center.x, y: center.y - radius))
            cross.addLine(to: CGPoint(x: center.x, y: center.y + radius))
            context.stroke(cross, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
            // Skin tone line, 123° from the +Cb axis.
            var skin = Path()
            let angle = 123.0 * Double.pi / 180
            skin.move(to: center)
            skin.addLine(to: CGPoint(x: center.x + cos(angle) * radius, y: center.y - sin(angle) * radius))
            context.stroke(skin, with: .color(Color.orange.opacity(0.55)), lineWidth: 0.75)

            for (label, r, g, b) in Self.targets {
                let chroma = VectorscopeChroma.rec709(red: r, green: g, blue: b)
                let spot = position(cb: chroma.cb, cr: chroma.cr)
                context.stroke(
                    Path(CGRect(x: spot.x - 3, y: spot.y - 3, width: 6, height: 6)),
                    with: .color(.white.opacity(0.45)), lineWidth: 0.75)
                context.draw(
                    Text(label).font(.system(size: 7)).foregroundStyle(.white.opacity(0.5)),
                    at: CGPoint(x: spot.x, y: spot.y - 8))
            }

            var trace = Path()
            for point in points {
                let chroma = VectorscopeChroma.rec709(red: point.red, green: point.green, blue: point.blue)
                let spot = position(cb: chroma.cb, cr: chroma.cr)
                trace.addRect(CGRect(x: spot.x - 0.6, y: spot.y - 0.6, width: 1.2, height: 1.2))
            }
            context.fill(trace, with: .color(DS.Colors.chartScopeTrace.opacity(0.5)))
        }
    }
}

/// Thirds, a centre mark and a frame guide, over the picture as it appears on screen.
struct GuidesOverlay: View {
    /// The picture's rectangle on screen, after rotation.
    let rect: CGRect
    let options: MonitorOptions

    var body: some View {
        Canvas { context, _ in
            let guides = options.guides.compactMap { guide in guide.area(in: rect).map { (guide, $0) } }
            // Shading first, so no guide's shade dims another guide's line.
            for (guide, area) in guides where guide.shade > 0.001 {
                var outside = Path(rect)
                outside.addRect(area)
                context.fill(
                    outside, with: .color(.black.opacity(min(guide.shade, 1))), style: FillStyle(eoFill: true))
            }
            for (guide, area) in guides {
                context.stroke(
                    Path(area), with: .color(guide.colour.lineColour.opacity(min(max(guide.opacity, 0.1), 1))),
                    lineWidth: 1)
            }
            // Thirds divide the first guide shown, or the whole picture.
            let area = guides.first?.1 ?? rect
            if options.grid {
                var grid = Path()
                for step in 1...2 {
                    let x = area.minX + area.width * CGFloat(step) / 3
                    let y = area.minY + area.height * CGFloat(step) / 3
                    grid.move(to: CGPoint(x: x, y: area.minY))
                    grid.addLine(to: CGPoint(x: x, y: area.maxY))
                    grid.move(to: CGPoint(x: area.minX, y: y))
                    grid.addLine(to: CGPoint(x: area.maxX, y: y))
                }
                context.stroke(grid, with: .color(.white.opacity(0.45)), lineWidth: 0.75)
            }
            if options.centerMark {
                var mark = Path()
                let arm: CGFloat = 10
                mark.move(to: CGPoint(x: rect.midX - arm, y: rect.midY))
                mark.addLine(to: CGPoint(x: rect.midX + arm, y: rect.midY))
                mark.move(to: CGPoint(x: rect.midX, y: rect.midY - arm))
                mark.addLine(to: CGPoint(x: rect.midX, y: rect.midY + arm))
                context.stroke(mark, with: .color(.white.opacity(0.85)), lineWidth: 1.25)
            }
        }
        .allowsHitTesting(false)
    }
}

extension GuideColour {
    /// Guide lines are drawn over the picture in the operator's chosen colour.
    var lineColour: Color {
        switch self {
        case .white: .white
        case .yellow: Color(red: 1, green: 0.85, blue: 0.2)
        case .cyan: Color(red: 0.3, green: 0.9, blue: 1)
        case .green: Color(red: 0.3, green: 0.95, blue: 0.4)
        case .red: Color(red: 1, green: 0.3, blue: 0.3)
        case .blue: Color(red: 0.35, green: 0.55, blue: 1)
        }
    }
}
