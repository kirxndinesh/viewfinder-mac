import AppKit
import IOKit.ps
import SwiftUI
import ViewfinderNikon
import ViewfinderPicture
import ViewfinderPTP

// Tile pages: the inspector as three pages of tiles, picked from tabs under the camera's name.
// Page 1 holds what changes or gets checked all day: record, format, the exposure four, the scopes
// and the monitoring switches. The other two hold everything else by kind, each option once:
// Camera (exposure settings, then recording and the cards) and Lens and monitoring
// (TilePageLens.swift). The look is Viewfinder's, the words are Nikon's, and every value comes
// from the camera or this Mac. Chosen from View > Tile Pages; the panels stay the default.
//
// Two arrangements of the same tiles fill the inspector: eight columns by ten rows, or six by
// sixteen for an inspector much taller than it is wide, such as a full-screen window. Whichever
// gives the squarer tiles is used, its rows stretched to fill the height. No page leaves a blank.

// MARK: - Settings read for the tiles

/// Settings the tile pages show that the controller doesn't already follow. Only the codes of a
/// page that has been on screen are read, once per connection; after that a code is read again when
/// the camera reports a change to it or Viewfinder writes it.
@MainActor
final class TileSettingsModel: ObservableObject {
    @Published private(set) var entries: [PTPPropertyCode: NikonMenuEntry] = [:]
    weak var controller: CameraController?
    private var tracked: Set<PTPPropertyCode> = []
    private var readTask: Task<Void, Never>?

    func tracks(_ code: PTPPropertyCode) -> Bool { tracked.contains(code) }

    /// Reads the codes not read yet on this connection, one round trip each.
    func show(_ codes: [PTPPropertyCode]) {
        guard let controller, let camera = controller.camera else { return }
        let missing = codes.filter { !tracked.contains($0) }
        guard !missing.isEmpty else { return }
        tracked.formUnion(missing)
        let supported = missing.filter { controller.identity?.supports($0) ?? true }
        let previous = readTask
        readTask = Task { [weak self] in
            await previous?.value
            for code in supported {
                if Task.isCancelled { return }
                let entry = await camera.menuEntry(code)
                guard let self, self.controller?.camera === camera else { return }
                if let entry { self.entries[code] = entry }
            }
        }
    }

    func refresh(_ code: PTPPropertyCode, on camera: NikonCamera) async {
        guard tracked.contains(code), let entry = await camera.menuEntry(code), controller?.camera === camera
        else { return }
        entries[code] = entry
    }

    func reset() {
        readTask?.cancel()
        readTask = nil
        entries = [:]
        tracked = []
    }
}

/// Codes only the tile pages read. The rest come from ``NikonCode``.
enum TileCode {
    static let exposureMode = PTPPropertyCode(0x500E)
    static let metering = PTPPropertyCode(0xD1AF)
    static let exposureCompensation = PTPPropertyCode(0xD1AB)
    static let autoISOMaximum = PTPPropertyCode(0xD0AE)
    static let highISONR = PTPPropertyCode(0xD236)
    static let extendedShutter = PTPPropertyCode(0x0001_D01B)
    static let flickerReduction = PTPPropertyCode(0xD034)
    static let highFrequencyFlicker = PTPPropertyCode(0x0001_D032)
    static let evSteps = PTPPropertyCode(0xD056)
    static let imageArea = PTPPropertyCode(0xD20F)
    static let dropFrame = PTPPropertyCode(0xD1FE)
    static let cameraID = PTPPropertyCode(0x0001_D0C1)
    static let reel = PTPPropertyCode(0x0001_D0C2)
    static let clipNumber = PTPPropertyCode(0x0001_D0C3)
    static let destination = PTPPropertyCode(0xD0A3)
}

// MARK: - Pages

/// When a setting applies: otherwise its tile is drawn dimmed, as the camera ignores it.
enum TileCondition {
    case autoISO, shutterSpeed, shutterAngle
}

enum TileKind {
    case frameSize, frameRate, shutterType, shutter, record
    case iso, histogram, whiteBalance, whiteBalanceTune
    case aperture, waveform, codec
    case audio, timecode, zebras, magnify, peaking, fullScreen, lut, falseColor
    case macPower, cameraBattery, level
    case playback, recordTimeLeft
    /// A camera setting, read and written through its own description.
    case setting(PTPPropertyCode, String, needs: TileCondition? = nil)
    case slot(Int), format(Int)
    case meter, nudge(Int), nudgeStep, flickerShutter
    /// The lens, live view and monitoring settings of the third page.
    case lensMonitor(LensMonitorTile)
    /// A blank spot. No page uses one now; the layout tests check that.
    case empty

    var code: PTPPropertyCode? {
        if case .setting(let code, _, _) = self { return code }
        return nil
    }

    /// Record and Playback keep working while settings are locked.
    var staysLive: Bool {
        switch self {
        case .record, .playback: true
        default: false
        }
    }
}

struct Tile: Identifiable {
    let kind: TileKind
    /// Position and size in grid units.
    let frame: CGRect
    var id: String { "\(frame.minX),\(frame.minY)" }

    init(_ kind: TileKind, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        self.kind = kind
        frame = CGRect(x: x, y: y, width: width, height: height)
    }
}

enum TilePage: Int, CaseIterable, Identifiable {
    case main = 1, camera, lensMonitoring

    var id: Int { rawValue }

    var name: String {
        switch self {
        case .main: "Main"
        case .camera: "Camera"
        case .lensMonitoring: "Lens and monitoring"
        }
    }

    /// The tab's title: short enough for a third of the inspector.
    var tabTitle: String {
        switch self {
        case .main: "Main"
        case .camera: "Camera"
        case .lensMonitoring: "Lens & Monitoring"
        }
    }

    func tiles(_ arrangement: TileArrangement) -> [Tile] {
        switch (self, arrangement) {
        case (.main, .wide): Self.mainTiles
        case (.camera, .wide): Self.cameraTiles
        case (.lensMonitoring, .wide): Self.lensTiles
        case (.main, .tall): Self.tallMainTiles
        case (.camera, .tall): Self.tallCameraTiles
        case (.lensMonitoring, .tall): Self.tallLensTiles
        }
    }

    /// Settings this page reads beyond its setting tiles: the camera ID in the Record tile.
    var codes: [PTPPropertyCode] {
        let own = tiles(.wide).compactMap(\.kind.code)
        switch self {
        case .main: return own + [TileCode.cameraID]
        case .camera, .lensMonitoring: return own
        }
    }

    var showsScopes: Bool { self == .main }

    // The wide arrangement: eight columns, ten rows.

    /// Format, timecode and the takes across the top beside Record; the exposure four; the two
    /// scopes; then audio beside the virtual horizon and Rotate, and the eight switches flipped
    /// most: the exposure and focus aids in one row, the look and framing in the next.
    private static let mainTiles: [Tile] = [
        Tile(.frameSize, 0, 0, 2, 1), Tile(.timecode, 2, 0, 2, 1), Tile(.playback, 4, 0, 2, 1),
        Tile(.record, 6, 0, 2, 2),
        Tile(.frameRate, 0, 1, 2, 1), Tile(.recordTimeLeft, 2, 1, 2, 1), Tile(.lensMonitor(.snapshot), 4, 1, 2, 1),
        Tile(.iso, 0, 2, 2, 2), Tile(.shutter, 2, 2, 2, 2), Tile(.aperture, 4, 2, 2, 2),
        Tile(.whiteBalance, 6, 2, 2, 1.5), Tile(.whiteBalanceTune, 6, 3.5, 2, 0.5),
        Tile(.histogram, 0, 4, 4, 3), Tile(.waveform, 4, 4, 4, 3),
        Tile(.audio, 0, 7, 2, 3),
        Tile(.level, 2, 7, 3, 1), Tile(.lensMonitor(.rotation), 5, 7, 3, 1),
        Tile(.peaking, 2, 8, 1.5, 1), Tile(.zebras, 3.5, 8, 1.5, 1), Tile(.falseColor, 5, 8, 1.5, 1),
        Tile(.magnify, 6.5, 8, 1.5, 1),
        Tile(.lut, 2, 9, 1.5, 1), Tile(.lensMonitor(.overlay(.thirds)), 3.5, 9, 1.5, 1),
        Tile(.lensMonitor(.overlay(.center)), 5, 9, 1.5, 1), Tile(.fullScreen, 6.5, 9, 1.5, 1),
    ]

    /// Exposure first (the meter beside the settings it reads, then shutter and flicker), then
    /// recording: format and timecode, clip naming and power, and the two cards across the foot.
    private static let cameraTiles: [Tile] = [
        Tile(.meter, 0, 0, 2, 3),
        Tile(.setting(TileCode.exposureMode, "Exposure mode"), 2, 0, 2, 1),
        Tile(.setting(TileCode.metering, "Metering"), 4, 0, 2, 1),
        Tile(.setting(TileCode.exposureCompensation, "Exp. comp."), 6, 0, 2, 1),
        Tile(.setting(TileCode.autoISOMaximum, "Max. sensitivity", needs: .autoISO), 2, 1, 2, 1),
        Tile(.setting(TileCode.highISONR, "High ISO NR"), 4, 1, 2, 1),
        Tile(.setting(TileCode.evSteps, "EV steps"), 6, 1, 2, 1),
        Tile(.shutterType, 2, 2, 2, 1),
        Tile(.setting(TileCode.extendedShutter, "Ext. shutter speeds", needs: .shutterSpeed), 4, 2, 2, 1),
        Tile(.setting(TileCode.flickerReduction, "Flicker reduction"), 6, 2, 2, 1),
        Tile(.setting(TileCode.highFrequencyFlicker, "High-freq. flicker", needs: .shutterSpeed), 0, 3, 2, 1),
        Tile(.flickerShutter, 2, 3, 2, 1), Tile(.nudge(-1), 4, 3, 1, 1), Tile(.nudge(1), 5, 3, 1, 1),
        Tile(.nudgeStep, 6, 3, 2, 1),
        Tile(.codec, 0, 4, 2, 1), Tile(.setting(TileCode.imageArea, "Area"), 2, 4, 2, 1),
        Tile(.setting(TileCode.dropFrame, "Drop frame"), 4, 4, 2, 1),
        Tile(.setting(TileCode.destination, "Destination"), 6, 4, 2, 1),
        Tile(.setting(TileCode.cameraID, "Camera ID"), 0, 5, 2, 1), Tile(.setting(TileCode.reel, "Reel"), 2, 5, 2, 1),
        Tile(.setting(TileCode.clipNumber, "Clip"), 4, 5, 2, 1),
        Tile(.cameraBattery, 6, 5, 1, 1), Tile(.macPower, 7, 5, 1, 1),
        Tile(.slot(1), 0, 6, 4, 3), Tile(.slot(2), 4, 6, 4, 3),
        Tile(.format(1), 0, 9, 4, 1), Tile(.format(2), 4, 9, 4, 1),
    ]

    // The tall arrangement: six columns, sixteen rows.

    private static let tallMainTiles: [Tile] = [
        Tile(.frameSize, 0, 0, 2, 1), Tile(.timecode, 2, 0, 2, 1), Tile(.record, 4, 0, 2, 2),
        Tile(.frameRate, 0, 1, 2, 1), Tile(.recordTimeLeft, 2, 1, 2, 1),
        Tile(.iso, 0, 2, 2, 2), Tile(.shutter, 2, 2, 2, 2), Tile(.aperture, 4, 2, 2, 2),
        Tile(.whiteBalance, 0, 4, 2, 1.5), Tile(.whiteBalanceTune, 0, 5.5, 2, 0.5),
        Tile(.playback, 2, 4, 2, 1), Tile(.lensMonitor(.snapshot), 2, 5, 2, 1), Tile(.audio, 4, 4, 2, 2),
        Tile(.histogram, 0, 6, 6, 3),
        Tile(.waveform, 0, 9, 6, 3),
        Tile(.level, 0, 12, 3, 1), Tile(.lensMonitor(.rotation), 3, 12, 3, 1),
        Tile(.peaking, 0, 13, 1.5, 1.5), Tile(.zebras, 1.5, 13, 1.5, 1.5), Tile(.falseColor, 3, 13, 1.5, 1.5),
        Tile(.magnify, 4.5, 13, 1.5, 1.5),
        Tile(.lut, 0, 14.5, 1.5, 1.5), Tile(.lensMonitor(.overlay(.thirds)), 1.5, 14.5, 1.5, 1.5),
        Tile(.lensMonitor(.overlay(.center)), 3, 14.5, 1.5, 1.5), Tile(.fullScreen, 4.5, 14.5, 1.5, 1.5),
    ]

    private static let tallCameraTiles: [Tile] = [
        Tile(.meter, 0, 0, 2, 4),
        Tile(.setting(TileCode.exposureMode, "Exposure mode"), 2, 0, 2, 1),
        Tile(.setting(TileCode.metering, "Metering"), 4, 0, 2, 1),
        Tile(.setting(TileCode.exposureCompensation, "Exp. comp."), 2, 1, 2, 1),
        Tile(.setting(TileCode.autoISOMaximum, "Max. sensitivity", needs: .autoISO), 4, 1, 2, 1),
        Tile(.setting(TileCode.highISONR, "High ISO NR"), 2, 2, 2, 1),
        Tile(.setting(TileCode.evSteps, "EV steps"), 4, 2, 2, 1),
        Tile(.shutterType, 2, 3, 2, 1),
        Tile(.setting(TileCode.extendedShutter, "Ext. shutter speeds", needs: .shutterSpeed), 4, 3, 2, 1),
        Tile(.setting(TileCode.flickerReduction, "Flicker reduction"), 0, 4, 2, 1),
        Tile(.setting(TileCode.highFrequencyFlicker, "High-freq. flicker", needs: .shutterSpeed), 2, 4, 2, 1),
        Tile(.flickerShutter, 4, 4, 2, 1),
        Tile(.nudge(-1), 0, 5, 1.5, 1), Tile(.nudge(1), 1.5, 5, 1.5, 1), Tile(.nudgeStep, 3, 5, 3, 1),
        Tile(.codec, 0, 6, 2, 1), Tile(.setting(TileCode.imageArea, "Area"), 2, 6, 2, 1),
        Tile(.setting(TileCode.dropFrame, "Drop frame"), 4, 6, 2, 1),
        Tile(.setting(TileCode.cameraID, "Camera ID"), 0, 7, 2, 1), Tile(.setting(TileCode.reel, "Reel"), 2, 7, 2, 1),
        Tile(.setting(TileCode.clipNumber, "Clip"), 4, 7, 2, 1),
        Tile(.setting(TileCode.destination, "Destination"), 0, 8, 2, 1),
        Tile(.cameraBattery, 2, 8, 2, 1), Tile(.macPower, 4, 8, 2, 1),
        Tile(.slot(1), 0, 9, 6, 2.5), Tile(.format(1), 0, 11.5, 6, 1),
        Tile(.slot(2), 0, 12.5, 6, 2.5), Tile(.format(2), 0, 15, 6, 1),
    ]
}

/// How the tiles are laid out: eight columns, or six for a tall inspector.
enum TileArrangement: CaseIterable {
    case wide, tall

    var columns: CGFloat { self == .wide ? 8 : 6 }
    var rows: CGFloat { self == .wide ? 10 : 16 }
}

/// The arrangement and the size of one grid unit for the space the inspector gives the tiles.
struct TileFit: Equatable {
    let arrangement: TileArrangement
    let column: CGFloat
    let row: CGFloat

    var size: CGSize { CGSize(width: column * arrangement.columns, height: row * arrangement.rows) }

    /// The arrangement whose tiles come out closest to square in this space. Columns fill the width
    /// and rows the height, so nothing is left empty; a row is never shorter than
    /// `TileMetrics.minimumRow`, and below that the tiles scroll. Sizes land on half points so the
    /// seams stay sharp.
    static func best(in space: CGSize) -> TileFit {
        let fits = TileArrangement.allCases.map { arrangement in
            TileFit(
                arrangement: arrangement,
                column: halfPoints(space.width / arrangement.columns),
                row: max(TileMetrics.minimumRow, halfPoints(space.height / arrangement.rows)))
        }
        return fits.min { distortion($0) < distortion($1) } ?? fits[0]
    }

    private static func halfPoints(_ value: CGFloat) -> CGFloat { (value * 2).rounded(.down) / 2 }

    private static func distortion(_ fit: TileFit) -> CGFloat {
        guard fit.column > 0 else { return .infinity }
        return abs(log(fit.row / fit.column))
    }
}

// MARK: - The inspector of tiles

struct TileInspector: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var monitor: MonitorSettings
    @AppStorage("tilePage") private var pageNumber = TilePage.main.rawValue

    private var page: TilePage { TilePage(rawValue: pageNumber) ?? .main }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, DS.Space.space16)
                .padding(.top, DS.Space.space12)
                .padding(.bottom, DS.Space.space4)
            TilePageTabs(pageNumber: $pageNumber)
                .padding(.horizontal, DS.Space.space8)
            Seam()
            GeometryReader { space in
                let inset = TileMetrics.inset
                let fit = TileFit.best(
                    in: CGSize(width: space.size.width - inset * 2, height: space.size.height - inset * 2))
                ScrollView {
                    TileGrid(page: page, fit: fit)
                        .padding(inset)
                        .frame(minWidth: space.size.width, minHeight: space.size.height)
                }
                .scrollContentBackground(.hidden)
                .scrollBounceBehavior(.basedOnSize)
            }
            Seam()
            HStack {
                Button("Disconnect") { Task { await controller.disconnect() } }
                    .help("Ends live view and frees the camera for another controller. Never stops a recording.")
                Spacer()
            }
            .padding(.horizontal, DS.Space.space16)
            .padding(.vertical, DS.Space.space12)
        }
        .background(Theme.panel)
        .environmentObject(controller.tileSettings)
        .environmentObject(controller.cardBrowser)
        .onAppear { show(page) }
        .onChange(of: pageNumber) { _, _ in show(page) }
        .onChange(of: controller.isConnected) { _, _ in show(page) }
        .onDisappear { monitor.tileScopes = false }
    }

    private func show(_ page: TilePage) {
        controller.tileSettings.show(page.codes)
        monitor.tileScopes = page.showsScopes
    }

    private var header: some View {
        HStack(alignment: .center, spacing: DS.Space.space8) {
            Text(controller.identity?.displayName ?? "Nikon camera")
                .font(DS.Typography.headlineSm)
                .foregroundStyle(Theme.ink)
            Spacer()
            Button {
                controller.controlsLocked.toggle()
            } label: {
                Image(systemName: controller.controlsLocked ? "lock.fill" : "lock.open")
                    .font(DS.Typography.labelLg)
                    .foregroundStyle(controller.controlsLocked ? Theme.edgeInk : Theme.inkSecondary)
                    .frame(width: DS.Space.space32, height: DS.Space.space32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.controlsLocked ? "Unlock settings" : "Lock settings")
            .help(
                controller.controlsLocked
                    ? "Settings are locked: tiles, panels and the exposure strip ignore clicks. Record still works. Click to unlock (⌃⌘K)."
                    : "Lock the settings so a stray click can't change them. Record still works (⌃⌘K).")
        }
    }
}

/// The pages as tabs across the top of the tiles: the page on screen in ink over an edge-ink rule
/// that sits on the seam, the others in secondary ink. ⌃⌘1 to ⌃⌘3 switch pages from the keyboard.
private struct TilePageTabs: View {
    @Binding var pageNumber: Int

    var body: some View {
        // A number no page has (one saved by the earlier four-page layout) shows the first page.
        let current = TilePage(rawValue: pageNumber) ?? .main
        HStack(spacing: 0) {
            ForEach(TilePage.allCases) { page in
                TilePageTab(page: page, selected: page == current) {
                    pageNumber = page.rawValue
                }
            }
        }
        .frame(height: DS.Space.space32)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tile pages")
    }
}

private struct TilePageTab: View {
    let page: TilePage
    let selected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            Text(page.tabTitle)
                .font(DS.Typography.labelLg.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.ink : Theme.inkSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(hovering && !selected ? Theme.cellHover : .clear)
                .overlay(alignment: .bottom) {
                    if selected {
                        Rectangle()
                            .fill(Theme.edgeInk)
                            .frame(height: DS.Radius.borderWidthSelected)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .keyboardShortcut(KeyEquivalent(Character(String(page.rawValue))), modifiers: [.command, .control])
        .help("\(page.name) (⌃⌘\(page.rawValue))")
        .accessibilityLabel(page.tabTitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

enum TileMetrics {
    static let inset = DS.Space.space8
    /// The shortest a row of tiles gets before the page scrolls instead.
    static let minimumRow = DS.Space.space32
    /// The seam between tiles.
    static let gap = Theme.hairline
}

private struct TileGrid: View {
    let page: TilePage
    let fit: TileFit
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(page.tiles(fit.arrangement)) { tile in
                TileView(tile: tile)
                    .disabled(controller.controlsLocked && !tile.kind.staysLive)
                    .frame(
                        width: tile.frame.width * fit.column - TileMetrics.gap,
                        height: tile.frame.height * fit.row - TileMetrics.gap)
                    .clipped()
                    .offset(x: tile.frame.minX * fit.column, y: tile.frame.minY * fit.row)
            }
        }
        .frame(width: fit.size.width, height: fit.size.height, alignment: .topLeading)
    }
}

// MARK: - Tile chrome

enum TileValueSize {
    case large, medium, small

    init(_ frame: CGRect) {
        self = frame.height >= 2 ? .large : (frame.width >= 2 ? .medium : .small)
    }

    var font: Font {
        switch self {
        case .large: DS.Typography.headlineLg.width(.condensed)
        case .medium: Font.edgeValue
        case .small: DS.Typography.labelMd.width(.condensed)
        }
    }
}

/// The ground of a tile: sunken, raised and lettered in edge ink when on, lighter under the pointer.
struct TileChrome: ViewModifier {
    var active = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .padding(DS.Space.space4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(active ? Theme.cell : (hovering && enabled ? Theme.cellHover : Theme.strip))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// A setting's name in edge print over its value.
struct TileFace: View {
    let label: String
    let value: String
    var detail: [String] = []
    var size: TileValueSize = .large
    var dim = false
    var active = false
    var valueColour: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label.uppercased())
                .font(.edgePrint)
                .foregroundStyle(active ? Theme.edgeInk : Theme.inkSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 0)
            Text(value)
                .font(size.font.monospacedDigit())
                .foregroundStyle(valueColour ?? (dim ? Theme.inkDisabled : (active ? Theme.edgeInk : Theme.ink)))
                .lineLimit(1)
                .minimumScaleFactor(0.35)
            ForEach(detail, id: \.self) { line in
                Text(line)
                    .font(DS.Typography.labelSm.monospacedDigit())
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(([value] + detail).joined(separator: ", "))
    }
}

/// A tile that opens the camera's own list of values.
struct TileMenu<Items: View>: View {
    let face: TileFace
    let help: String
    @ViewBuilder var items: Items

    var body: some View {
        Menu {
            items
        } label: {
            face.modifier(TileChrome())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(help)
    }
}

/// The values of a list, the current one checked.
struct TileChoices: View {
    let selected: String?
    let options: [String]
    let onSelect: (String) -> Void

    var body: some View {
        if options.isEmpty { Text("Waiting for the camera…") }
        ForEach(options, id: \.self) { option in
            Button {
                onSelect(option)
            } label: {
                if option == selected { Label(option, systemImage: "checkmark") } else { Text(option) }
            }
        }
    }
}

/// An on/off switch for something Viewfinder does to the picture.
struct TileSwitch: View {
    let label: String
    let isOn: Bool
    let help: String
    /// For a tile one unit wide: the label's lines, each kept whole and scaled down to fit rather
    /// than hyphenated wherever the width runs out.
    var lines: [String]? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text((lines?.joined(separator: "\n") ?? label).uppercased())
                .font(.edgePrint)
                .foregroundStyle(isOn ? Theme.edgeInk : Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(lines?.count ?? (label.contains(" ") ? 2 : 1))
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(TileChrome(active: isOn))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// A plain readout: no action.
struct TileReadout: View {
    let face: TileFace
    var help = ""

    var body: some View {
        face.modifier(TileChrome()).help(help)
    }
}

// MARK: - One tile

private struct TileView: View {
    let tile: Tile
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var monitor: MonitorSettings
    @Environment(\.openWindow) private var openWindow

    private var size: TileValueSize { TileValueSize(tile.frame) }

    var body: some View {
        switch tile.kind {
        case .record: RecordTile()
        case .frameSize:
            formatMenu(
                label: "Frame size", value: controller.readings.screenSize.map { "\($0.width)×\($0.height)" },
                help: "Change the frame size. The rate stays where the new size offers it. Not while recording."
            ) { FrameSizeMenuItems() }
        case .frameRate:
            formatMenu(
                label: "Frame rate", value: controller.frameRateLabel,
                help: "Change the frame rate. Every rate the camera lists for its codec, by frame size. Not while recording."
            ) { FrameRateMenuItems() }
        case .shutterType: ShutterTypeTile()
        case .shutter:
            let speed = controller.readings.shutterMode == .speed
            TileMenu(
                face: TileFace(label: speed ? "Shutter speed" : "Shutter angle", value: controller.shutterLabel ?? "—", size: size),
                help: speed ? "Change the shutter speed" : "Change the shutter angle"
            ) {
                TileChoices(selected: controller.shutterLabel, options: controller.shutterOptions) {
                    controller.set(.shutter, to: $0)
                }
            }
        case .iso:
            TileMenu(face: TileFace(label: "ISO", value: controller.isoLabel, size: size), help: "Change the ISO") {
                TileChoices(selected: controller.isoSelection, options: controller.isoOptions) { controller.set(.iso, to: $0) }
            }
        case .aperture:
            TileMenu(
                face: TileFace(label: "Aperture", value: controller.readings.fNumber ?? "—", size: size),
                help: "Change the aperture"
            ) {
                TileChoices(selected: controller.readings.fNumber, options: controller.apertureOptions) {
                    controller.set(.aperture, to: $0)
                }
            }
        case .whiteBalance:
            TileMenu(
                face: TileFace(label: "White balance", value: controller.whiteBalanceLabel ?? "—", size: .large),
                help: "Change the white balance"
            ) {
                TileChoices(selected: controller.whiteBalanceLabel, options: controller.whiteBalancePresets) {
                    controller.set(.whiteBalance, to: $0)
                }
                if !controller.kelvinOptions.isEmpty {
                    Divider()
                    Menu("Color Temperature") {
                        TileChoices(selected: controller.whiteBalanceLabel, options: controller.kelvinOptions) {
                            controller.set(.whiteBalance, to: $0)
                        }
                    }
                }
            }
        case .whiteBalanceTune:
            let tune = controller.whiteBalanceTune
            Text(tune.map { "A-B \($0.amberBlue)  G-M \($0.greenMagenta)" } ?? "Fine-tune —")
                .font(DS.Typography.labelSm.monospacedDigit())
                .foregroundStyle(Theme.inkSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.strip)
                .help("White balance fine-tuning, amber–blue and green–magenta. Change it in the panels.")
                .accessibilityLabel("White balance fine-tuning")
        case .codec: CodecTile(size: size)
        case .histogram: ScopeTile(kind: .histogram)
        case .waveform: ScopeTile(kind: .waveform)
        case .audio: AudioTile()
        case .timecode: TimecodeTile(size: size)
        case .zebras:
            TileSwitch(label: "Zebras", isOn: monitor.options.zebra, help: "Zebras over the picture (⌥⌘2)") {
                monitor.options.zebra.toggle()
            }
        case .peaking:
            TileSwitch(label: "Peaking", isOn: monitor.options.peaking, help: "Focus peaking over the picture (⌥⌘1)") {
                monitor.options.peaking.toggle()
            }
        case .falseColor:
            TileSwitch(label: "False color", isOn: monitor.options.falseColor, help: "False color over the picture (⌥⌘3)") {
                monitor.options.falseColor.toggle()
            }
        case .lut:
            TileSwitch(
                label: "LUT", isOn: !monitor.options.lut.isEmpty,
                help: monitor.options.lut.isEmpty ? "Turn the last LUT back on" : "Turn off \(monitor.lutName)"
            ) {
                monitor.toggleLUT()
            }
        case .magnify:
            TileSwitch(
                label: "Magnify", isOn: monitor.magnify > 1, help: "Magnify the picture around the focus point (⌥⌘9)"
            ) {
                monitor.toggleMagnify(centre: controller.feed.focusCentre)
            }
        case .fullScreen:
            TileSwitch(label: "Full screen", isOn: false, help: "Fill the screen with the window (⌃⌘F)") {
                NSApp.mainWindow?.toggleFullScreen(nil)
            }
        case .lensMonitor(let kind): LensMonitorTileView(kind: kind, size: size)
        case .macPower: MacPowerTile()
        case .cameraBattery: CameraBatteryTile()
        case .level: LevelTile()
        case .playback:
            Button {
                openWindow(id: "cards")
            } label: {
                HStack(spacing: DS.Space.space6) {
                    Image(systemName: "play.fill").font(DS.Typography.labelLg)
                    Text("PLAYBACK").font(.edgePrint)
                }
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(TileChrome())
            }
            .buttonStyle(.plain)
            .help("Open the clips on the camera's cards to play or download them (⇧⌘K)")
        case .recordTimeLeft:
            let minutes = controller.cards.first.flatMap { controller.recordMinutes(freeBytes: $0.info.freeSpaceInBytes) }
            TileReadout(
                face: TileFace(
                    label: "Rec time left", value: minutes.map { String(format: "%d h %02d min", $0 / 60, $0 % 60) } ?? "—",
                    size: size),
                help: "Recording time left on the first card at the current format: an estimate")
        case .setting(let code, let label, let needs):
            SettingTile(code: code, label: label, needs: needs, size: size)
        case .slot(let slot): SlotTile(slot: slot, roomy: tile.frame.height >= 2.5)
        case .format(let slot): FormatTile(slot: slot)
        case .meter: MeterTile()
        case .nudge(let direction): NudgeTile(direction: direction)
        case .nudgeStep: NudgeStepTile()
        case .flickerShutter:
            TileReadout(
                face: TileFace(
                    label: "Flicker shutter", value: controller.flickerShutterValue.map(String.init) ?? "—", size: size,
                    dim: !controller.offers(.flickerReductionShutter)),
                help: "The flicker-reduction shutter as the camera reports it, its own number. Nudge it with − and +. Parameters unverified.")
        case .empty:
            Text("—")
                .font(.edgePrint)
                .foregroundStyle(Theme.inkDisabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.strip)
                .accessibilityHidden(true)
        }
    }

    private func formatMenu<Items: View>(
        label: String, value: String?, help: String, @ViewBuilder items: () -> Items
    ) -> some View {
        TileMenu(face: TileFace(label: label, value: value ?? "—", size: size), help: help, items: items)
            .disabled(controller.isRecording == true)
    }
}

// MARK: - Tiles

private struct RecordTile: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var settings: TileSettingsModel

    var body: some View {
        let state = TallyState(recording: controller.isRecording, pending: controller.recordPending)
        let recording = state == .recording
        let photo = controller.readings.isVideoMode == false
        let id = settings.entries[TileCode.cameraID]?.valueLabel
        let name = [controller.identity?.displayName ?? "Camera", id.flatMap { $0 == "—" ? nil : $0 }]
            .compactMap { $0 }.joined(separator: " ")
        Button {
            controller.toggleRecording()
        } label: {
            VStack(spacing: DS.Space.space6) {
                Text(name.uppercased())
                    .font(.edgePrint)
                    .foregroundStyle(recording ? Theme.onRecording : Theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                ZStack {
                    // Tally red stays off the tile in standby but for the record dot, as on the
                    // Record button beside the inspector.
                    Circle()
                        .strokeBorder(recording ? Theme.onRecording : Theme.edge, lineWidth: DS.Radius.borderWidth2)
                    switch state {
                    case .pending:
                        ProgressView().controlSize(.small)
                    case .recording:
                        DS.Radius.shape(DS.Radius.radiusDetail)
                            .fill(Theme.onRecording)
                            .frame(width: DS.Space.space12, height: DS.Space.space12)
                    case .standby, .unknown:
                        Circle()
                            .fill(photo ? Theme.inkDisabled : Theme.recording)
                            .frame(width: DS.Space.space16, height: DS.Space.space16)
                    }
                }
                .frame(width: DS.Space.space40, height: DS.Space.space40)
                Text(photo ? "PHOTO MODE" : (recording ? "STOP" : "REC"))
                    .font(.edgePrint)
                    .foregroundStyle(recording ? Theme.onRecording : Theme.inkSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(recording ? Theme.recording : Theme.strip)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(controller.recordPending || photo)
        .help(photo ? "The camera is in photo mode. Switch to video from the Camera menu." : state.help)
        .accessibilityLabel(recording ? "Stop recording" : "Record")
        .accessibilityValue(state.accessibilityLabel)
    }
}

/// The shutter as a disc, the open part drawn in ink; it opens the shutter type.
private struct ShutterTypeTile: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        let mode = controller.readings.shutterMode
        let fraction = mode == .speed ? nil : controller.readings.shutterAngleRaw.map { Double($0) / 36000 }
        Menu {
            Button {
                controller.setShutterMode(.angle)
            } label: {
                if mode == .angle { Label("Shutter angle", systemImage: "checkmark") } else { Text("Shutter angle") }
            }
            Button {
                controller.setShutterMode(.speed)
            } label: {
                if mode == .speed { Label("Shutter speed", systemImage: "checkmark") } else { Text("Shutter speed") }
            }
        } label: {
            HStack(spacing: DS.Space.space6) {
                ShutterDisc(fraction: fraction)
                    .frame(width: DS.Space.space24, height: DS.Space.space24)
                VStack(alignment: .leading, spacing: 0) {
                    Text("SHUTTER").font(.edgePrint).foregroundStyle(Theme.inkSecondary)
                    Text(mode == .speed ? "Speed" : (mode == .angle ? "Angle" : "—"))
                        .font(DS.Typography.labelMd.width(.condensed))
                        .foregroundStyle(Theme.ink)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .modifier(TileChrome())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Shutter angle or shutter speed")
        .accessibilityLabel("Shutter type")
        .accessibilityValue(mode == .speed ? "Shutter speed" : "Shutter angle")
    }
}

private struct ShutterDisc: View {
    /// The open part of a turn, 0…1; nil draws the disc alone.
    let fraction: Double?

    var body: some View {
        ZStack {
            Circle().fill(Theme.edge)
            if let fraction {
                Sector(fraction: min(max(fraction, 0), 1)).fill(Theme.ink)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct Sector: Shape {
    let fraction: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        path.move(to: centre)
        path.addArc(
            center: centre, radius: min(rect.width, rect.height) / 2, startAngle: .degrees(-90),
            endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
        path.closeSubpath()
        return path
    }
}

private struct CodecTile: View {
    let size: TileValueSize
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        let label = controller.readings.fileType?.label ?? "—"
        Menu {
            ForEach(controller.codecFamilies, id: \.label) { family in
                if family.depths.count > 1 {
                    Menu(family.label) {
                        ForEach(family.depths, id: \.raw) { mode in button(mode, title: mode.bitDepthLabel) }
                    }
                } else if let mode = family.depths.first {
                    button(mode, title: family.label)
                }
            }
        } label: {
            TileFace(label: "Codec", value: label, size: size).modifier(TileChrome())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(!controller.hasCodecChoices || controller.isRecording == true)
        .help("Change the codec and bit depth. Not while recording.")
    }

    private func button(_ mode: CodecChoice, title: String) -> some View {
        Button {
            controller.setCodec(raw: mode.raw)
        } label: {
            if mode.raw == controller.rawFileType { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

private struct ScopeTile: View {
    enum Kind { case histogram, waveform }
    let kind: Kind
    @EnvironmentObject private var scopes: ScopeFeed
    @EnvironmentObject private var monitor: MonitorSettings

    var body: some View {
        let shown = kind == .histogram ? monitor.options.histogram : monitor.options.waveform
        Button {
            if kind == .histogram { monitor.options.histogram.toggle() } else { monitor.options.waveform.toggle() }
        } label: {
            ZStack(alignment: .topLeading) {
                Group {
                    if let bundle = scopes.bundle {
                        switch kind {
                        case .histogram:
                            HistogramScope(display: bundle.histogramCurves)
                        case .waveform:
                            WaveformScope(
                                points: bundle.points,
                                levels: LevelAxis.table(for: bundle.transfer, clipByte: bundle.clipByte))
                        }
                    } else {
                        Color.clear
                    }
                }
                .padding(.top, DS.Space.space16)
                HStack {
                    Text(kind == .histogram ? "HISTOGRAM" : "WAVEFORM")
                        .font(.edgePrint)
                        .foregroundStyle(shown ? Theme.edgeInk : Theme.inkSecondary)
                    Spacer()
                    Image(systemName: shown ? "rectangle.inset.filled" : "rectangle.inset.bottomleft.filled")
                        .font(DS.Typography.labelSm)
                        .foregroundStyle(shown ? Theme.edgeInk : Theme.inkSecondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(TileChrome(active: shown))
        }
        .buttonStyle(.plain)
        .help(shown ? "Hide it over the picture" : "Show it over the picture as well")
        .accessibilityLabel(kind == .histogram ? "Histogram" : "Waveform")
        .accessibilityValue(shown ? "Shown over the picture" : "In the tile only")
    }
}

/// Feeds at frame rate, so each lives in its own small view.
private struct TimecodeTile: View {
    let size: TileValueSize
    @EnvironmentObject private var feed: LiveFeed

    var body: some View {
        TileReadout(
            face: TileFace(label: "Timecode", value: feed.timecode ?? "--:--:--:--", size: size),
            help: "The camera's timecode, from the live-view header")
    }
}

private struct AudioTile: View {
    @EnvironmentObject private var feed: LiveFeed

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space4) {
            Text("AUDIO").font(.edgePrint).foregroundStyle(Theme.inkSecondary)
            HStack(alignment: .bottom, spacing: DS.Space.space8) {
                meter("L", current: feed.sound?.left, peak: feed.sound?.peakLeft)
                meter("R", current: feed.sound?.right, peak: feed.sound?.peakRight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .modifier(TileChrome())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Audio level")
        .accessibilityValue(
            feed.sound.map { "left \($0.left), right \($0.right) of \(NikonAudioLevels.fullScale)" } ?? "Not reported")
        .help("The camera's audio meters, from the live-view header. The top two steps are near clipping.")
    }

    private func meter(_ channel: String, current: Int?, peak: Int?) -> some View {
        let segments = NikonAudioLevels.fullScale
        return VStack(spacing: DS.Space.space2) {
            VStack(spacing: Theme.hairline) {
                ForEach((1...segments).reversed(), id: \.self) { index in
                    let lit = index <= (current ?? 0)
                    let hot = index > segments - 2
                    Rectangle()
                        .fill(lit ? (hot ? Theme.warning : Theme.ink) : (index == peak ? Theme.inkSecondary : Theme.edge))
                }
            }
            Text(channel).font(.edgePrint).foregroundStyle(Theme.inkSecondary)
        }
    }
}

/// The camera's virtual horizon: its roll as a small bar and in degrees. A click shows or hides
/// the same bar across the middle of the picture (⌥⌘0); the tile is lit while that bar is on.
private struct LevelTile: View {
    @EnvironmentObject private var feed: LiveFeed
    @EnvironmentObject private var monitor: MonitorSettings

    var body: some View {
        let roll = feed.level?.signedRoll
        let level = roll.map { abs($0) < 0.5 } ?? false
        let colour = level ? Theme.focusFound : Theme.ink
        let on = monitor.showHorizon
        Button {
            monitor.showHorizon.toggle()
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text("VIRTUAL HORIZON")
                    .font(.edgePrint)
                    .foregroundStyle(on ? Theme.edgeInk : Theme.inkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                ZStack {
                    HStack {
                        Rectangle().fill(Theme.inkSecondary).frame(width: DS.Space.space8, height: Theme.hairline)
                        Spacer()
                        Rectangle().fill(Theme.inkSecondary).frame(width: DS.Space.space8, height: Theme.hairline)
                    }
                    if let roll {
                        Capsule()
                            .fill(colour)
                            .frame(width: DS.Space.space40, height: DS.Radius.borderWidth2)
                            .rotationEffect(.degrees(roll))
                    }
                }
                .frame(maxHeight: .infinity)
                Text(roll.map { String(format: "%.1f°", $0) } ?? "—")
                    .font(DS.Typography.labelSm.monospacedDigit())
                    .foregroundStyle(roll == nil ? Theme.inkDisabled : colour)
            }
            .modifier(TileChrome(active: on))
        }
        .buttonStyle(.plain)
        // Label and value on the button itself: wrapping a button in a new accessibility element
        // would take its press action away from VoiceOver.
        .accessibilityLabel("Virtual horizon")
        .accessibilityValue(
            (on ? "Shown on the picture. " : "")
                + (roll.map { level ? "Level" : String(format: "Tilted %.1f degrees", $0) } ?? "Not reported"))
        .help(
            "The camera's own level, from the live-view header. Click to "
                + (on ? "hide the bar in the middle of the picture (⌥⌘0)." : "show it as a bar in the middle of the picture (⌥⌘0)."))
    }
}

private struct MacPowerTile: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let power = MacPower.read()
            VStack(spacing: DS.Space.space2) {
                Image(systemName: power.symbol)
                    .font(DS.Typography.labelLg)
                    .foregroundStyle(power.low ? Theme.warning : Theme.ink)
                Text(power.percent.map { "MAC \($0)%" } ?? "MAC")
                    .font(.edgePrint.monospacedDigit())
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(TileChrome())
            .help(power.help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("This Mac's battery")
            .accessibilityValue(power.help)
        }
    }
}

/// This Mac's battery, read from the power sources the system lists.
enum MacPower {
    struct Reading {
        var hasBattery = false
        var percent: Int?
        var charging = false
        var onBattery = false

        var low: Bool { onBattery && (percent ?? 100) <= 20 }

        var symbol: String {
            guard hasBattery, let percent else { return "powerplug" }
            if charging { return "battery.100percent.bolt" }
            switch percent {
            case ..<13: return "battery.0percent"
            case ..<38: return "battery.25percent"
            case ..<63: return "battery.50percent"
            case ..<88: return "battery.75percent"
            default: return "battery.100percent"
            }
        }

        var help: String {
            guard hasBattery, let percent else { return "This Mac runs on mains power" }
            return "This Mac's battery: \(percent)%" + (charging ? ", charging" : onBattery ? ", on battery" : ", on power")
        }
    }

    static func read() -> Reading {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return Reading() }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = description[kIOPSMaxCapacityKey] as? Int ?? 0
            return Reading(
                hasBattery: true,
                percent: maximum > 0 ? current * 100 / maximum : nil,
                charging: description[kIOPSIsChargingKey] as? Bool ?? false,
                onBattery: description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue)
        }
        return Reading()
    }
}

private struct CameraBatteryTile: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        let (symbol, text, low): (String, String, Bool) = {
            switch controller.battery {
            case .bars(let count)?:
                let percent = count * 20
                let symbol =
                    percent >= 88 ? "battery.100percent" : percent >= 63 ? "battery.75percent"
                    : percent >= 38 ? "battery.50percent" : percent >= 13 ? "battery.25percent" : "battery.0percent"
                return (symbol, "\(count)/5", count <= 1)
            case .critical?: return ("battery.0percent", "LOW", true)
            default: return ("battery.0percent", "—", false)
            }
        }()
        let external = controller.readings.onExternalPower == true
        VStack(spacing: DS.Space.space2) {
            Image(systemName: external ? "powerplug" : symbol)
                .font(DS.Typography.labelLg)
                .foregroundStyle(low ? Theme.warning : Theme.ink)
            Text("CAM \(text)")
                .font(.edgePrint.monospacedDigit())
                .foregroundStyle(Theme.inkSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(TileChrome())
        .help("The camera's battery: \(controller.batteryLabel ?? "not reported")")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Camera battery")
        .accessibilityValue(controller.batteryLabel ?? "Not reported")
    }
}

/// A camera setting, from its own description: a list opens a menu, a number or text an editor,
/// and a setting the camera won't change now says why.
private struct SettingTile: View {
    let code: PTPPropertyCode
    let label: String
    let needs: TileCondition?
    let size: TileValueSize
    @EnvironmentObject private var settings: TileSettingsModel
    @EnvironmentObject private var controller: CameraController
    @State private var editing = false
    @State private var text = ""

    private var applies: Bool {
        switch needs {
        case nil: true
        case .autoISO?: controller.readings.isoAuto == true
        case .shutterSpeed?: controller.readings.shutterMode == .speed
        case .shutterAngle?: controller.readings.shutterMode != .speed
        }
    }

    var body: some View {
        let entry = settings.entries[code]
        let face = TileFace(label: label, value: entry?.valueLabel ?? "—", size: size, dim: entry == nil || !applies)
        let name = entry?.name ?? NikonSettingCatalogue.name(for: code)
        switch entry?.editor {
        case .pick(let choices)?:
            Menu {
                ForEach(choices) { choice in
                    Button {
                        controller.enqueue(code, choice.value)
                    } label: {
                        if let value = entry?.value, choice.value.sameNumber(as: value) {
                            Label(choice.label, systemImage: "checkmark")
                        } else {
                            Text(choice.label)
                        }
                    }
                }
            } label: {
                face.modifier(TileChrome())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help(help(name, entry: entry))
        case .number?, .text?:
            Button {
                text = entry?.valueLabel == "—" ? "" : (entry?.valueLabel ?? "")
                editing = true
            } label: {
                face.modifier(TileChrome())
            }
            .buttonStyle(.plain)
            .help(help(name, entry: entry))
            .popover(isPresented: $editing, arrowEdge: .bottom) {
                if let entry { editor(entry) }
            }
        case .locked(let reason)?:
            TileReadout(face: face, help: "\(name): \(reason)")
        case nil:
            TileReadout(face: face, help: "\(name): the camera hasn't reported this setting")
        }
    }

    private func help(_ name: String, entry: NikonMenuEntry?) -> String {
        var parts = ["Change \(name.lowercased())"]
        if let note = entry?.note { parts.append(note) }
        if !applies { parts.append("The camera ignores it at the moment") }
        if entry?.isUnnamedValue == true { parts.append("Shown as the camera's number: these options' names aren't sourced yet") }
        return parts.joined(separator: ". ") + "."
    }

    @ViewBuilder private func editor(_ entry: NikonMenuEntry) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.space8) {
            Text(entry.name).font(DS.Typography.titleSm)
            TextField(entry.name, text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: DS.Space.space96 * 2)
                .onSubmit { send(entry) }
            if case .number(let low, let high, let step) = entry.editor {
                Text("\(low)–\(high)\(step > 1 ? " by \(step)" : "")")
                    .font(DS.Typography.bodySm.monospacedDigit())
                    .foregroundStyle(Theme.inkSecondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { editing = false }
                Button("Set") { send(entry) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Space.space16)
    }

    private func send(_ entry: NikonMenuEntry) {
        switch entry.editor {
        case .text:
            controller.enqueue(code, .string(text))
        case .number:
            guard let typed = Int64(text.trimmingCharacters(in: .whitespaces)), let value = entry.value(forNumber: typed) else {
                controller.notice = "\(entry.name) takes a whole number in the range shown."
                return
            }
            controller.enqueue(code, value)
        default:
            break
        }
        editing = false
    }
}

private struct SlotTile: View {
    let slot: Int
    /// Tall enough to show the card's space as a bar and its recording time.
    var roomy = false
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var cards: CardBrowserModel
    /// A click on a card switches every card between space free and space used.
    @AppStorage("cardSpaceShowsUsed") private var showsUsed = false

    var body: some View {
        if let card = controller.cards.first(where: { $0.slot == slot }) {
            let help = cards.listedOnce
                ? CameraToolsSection.describe(card)
                : CameraToolsSection.describe(card) + ". Open Cards (⇧⌘K) to count its clips and photos."
            if roomy {
                Button {
                    showsUsed.toggle()
                } label: {
                    CardPanel(
                        label: label(card), capacity: card.info.maxCapacity,
                        free: min(card.info.freeSpaceInBytes, card.info.maxCapacity),
                        minutes: controller.recordMinutes(freeBytes: card.info.freeSpaceInBytes),
                        counts: counts(card), showsUsed: showsUsed
                    )
                    .modifier(TileChrome())
                }
                .buttonStyle(.plain)
                .help(help + "\nClick to show the space \(showsUsed ? "free" : "used").")
                .accessibilityHint("Switches between space free and space used")
            } else {
                TileReadout(
                    face: TileFace(
                        label: label(card), value: CameraToolsSection.size(card.info.maxCapacity),
                        detail: freeLine(card).map { [$0] + counts(card) } ?? counts(card), size: .large),
                    help: help)
            }
        } else {
            TileReadout(
                face: TileFace(label: "Slot \(slot)", value: controller.cardsRead ? "No card" : "—", size: .large, dim: true),
                help: "The card in slot \(slot)")
        }
    }

    private func label(_ card: CardSlot) -> String {
        let kind = card.info.storageDescription.trimmingCharacters(in: .whitespaces)
        return kind.isEmpty ? "Slot \(slot)" : "Slot \(slot) · \(kind)"
    }

    private func freeLine(_ card: CardSlot) -> String? {
        let capacity = card.info.maxCapacity
        guard capacity > 0, capacity != .max else { return nil }
        let free = min(card.info.freeSpaceInBytes, capacity)
        return "\(Int((Double(free) / Double(capacity) * 100).rounded()))% free"
    }

    /// Clips and photos, once the Cards window has listed the cards.
    private func counts(_ card: CardSlot) -> [String] {
        guard cards.listedOnce else { return [] }
        let items = cards.items.filter { $0.storageID == card.storageID }
        return ["\(items.filter { $0.kind.isMovie }.count) clips", "\(items.filter { $0.kind.isStill }.count) photos"]
    }
}

/// A card at full width: its size, a bar of the space used, what is free and how long it can still record.
private struct CardPanel: View {
    let label: String
    let capacity: UInt64
    let free: UInt64
    let minutes: Int?
    let counts: [String]
    var showsUsed = false

    var body: some View {
        let known = capacity > 0 && capacity != .max
        let freeShare = known ? Double(free) / Double(capacity) : 0
        // The same thresholds as the on-set warnings.
        let low = known
            && (free < OnSetWarnings.fullBytes || freeShare < 0.03 || (minutes ?? .max) < OnSetWarnings.lowMinutes)
        VStack(alignment: .leading, spacing: DS.Space.space8) {
            Text(label.uppercased())
                .font(.edgePrint)
                .foregroundStyle(Theme.inkSecondary)
            Spacer(minLength: 0)
            Text(known ? CameraToolsSection.size(capacity) : "—")
                .font(TileValueSize.large.font.monospacedDigit())
                .foregroundStyle(Theme.ink)
            if known {
                CardSpaceBar(used: 1 - freeShare, low: low)
                    .frame(height: DS.Space.space8)
            }
            VStack(alignment: .leading, spacing: DS.Space.space2) {
                if known {
                    Text(
                        showsUsed
                            ? "\(Int(((1 - freeShare) * 100).rounded()))% used · \(CameraToolsSection.size(capacity - free))"
                            : "\(Int((freeShare * 100).rounded()))% free · \(CameraToolsSection.size(free))")
                        .foregroundStyle(low ? Theme.warning : Theme.ink)
                }
                if let minutes {
                    Text(String(format: "%d h %02d min left at this format", max(minutes, 0) / 60, max(minutes, 0) % 60))
                }
                if !counts.isEmpty {
                    Text(counts.joined(separator: " · "))
                }
            }
            .font(DS.Typography.labelMd.monospacedDigit())
            .foregroundStyle(Theme.inkSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Used space filled in ink from the left, free space left as a hairline-coloured track.
private struct CardSpaceBar: View {
    let used: Double
    let low: Bool

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.edge)
                Rectangle()
                    .fill(low ? Theme.warning : Theme.ink)
                    .frame(width: proxy.size.width * min(max(used, 0), 1))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Opens the same confirmation as Camera tools > Format Card: nothing is erased on one click.
private struct FormatTile: View {
    let slot: Int
    @EnvironmentObject private var controller: CameraController
    @State private var confirming = false

    var body: some View {
        let card = controller.cards.first(where: { $0.slot == slot })
        let usable = card != nil && controller.offers(.formatCard) && controller.isRecording == false
        Button {
            confirming = true
        } label: {
            TileFace(
                label: "Slot \(slot)", value: "Format…", size: .medium,
                valueColour: usable ? Theme.danger : Theme.inkDisabled
            )
            .modifier(TileChrome())
        }
        .buttonStyle(.plain)
        .disabled(!usable)
        .accessibilityLabel("Format the card in slot \(slot)")
        .help(
            card == nil
                ? "No card in slot \(slot)"
                : !controller.offers(.formatCard)
                    ? "This camera doesn't list format"
                    : controller.isRecording != false ? "Not while the camera is recording" : "Erase every clip on the card in slot \(slot)")
        .confirmationDialog("Format the card in slot \(slot)?", isPresented: $confirming, titleVisibility: .visible) {
            if let card {
                Button("Format Slot \(slot)", role: .destructive) {
                    controller.run(tool: .format(storageID: card.storageID))
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let card {
                Text("\(CameraToolsSection.describe(card)). Everything on it is erased, and this can't be undone.")
            }
        }
    }
}

/// The camera's exposure indicator on a scale of ±3 stops.
private struct MeterTile: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        let stops = controller.exposureMeterStops
        HStack(spacing: DS.Space.space6) {
            GeometryReader { proxy in
                let height = proxy.size.height
                ZStack(alignment: .top) {
                    Rectangle().fill(Theme.edge).frame(width: DS.Radius.borderWidth2)
                    ForEach(-3...3, id: \.self) { stop in
                        Rectangle()
                            .fill(stop == 0 ? Theme.ink : Theme.inkSecondary)
                            .frame(width: stop == 0 ? DS.Space.space16 : DS.Space.space8, height: Theme.hairline)
                            .offset(y: height * CGFloat(3 - stop) / 6)
                    }
                    if let stops {
                        Rectangle()
                            .fill(Theme.edgeInk)
                            .frame(width: DS.Space.space24, height: DS.Radius.borderWidth2)
                            .offset(y: height * CGFloat(3 - min(max(stops, -3), 3)) / 6 - DS.Radius.borderWidth2 / 2)
                    }
                }
                .frame(width: proxy.size.width)
            }
            .frame(width: DS.Space.space24)
            VStack(alignment: .leading, spacing: 0) {
                Text("METER").font(.edgePrint).foregroundStyle(Theme.inkSecondary)
                Spacer(minLength: 0)
                Text(stops.map { String(format: "%+.1f", $0) } ?? "—")
                    .font(Font.edgeValue.monospacedDigit())
                    .foregroundStyle(stops == nil ? Theme.inkDisabled : Theme.ink)
                Text("EV").font(.edgePrint).foregroundStyle(Theme.inkSecondary)
                Spacer(minLength: 0)
            }
        }
        .modifier(TileChrome())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Exposure meter")
        .accessibilityValue(stops.map { String(format: "%+.1f stops", $0) } ?? "Off")
        .help("The camera's exposure indicator, while it is lit")
    }
}

/// − and + step the flicker-reduction shutter by the nudge step. Parameters unverified.
private struct NudgeTile: View {
    let direction: Int
    @EnvironmentObject private var controller: CameraController
    @AppStorage("nudgeStep") private var step = 1

    var body: some View {
        Button {
            guard let current = controller.flickerShutterValue else { return }
            let next = max(0, min(Int64(UInt32.max), Int64(current) + Int64(direction * step)))
            controller.run(tool: .flickerShutter(UInt32(next)))
        } label: {
            Image(systemName: direction < 0 ? "minus" : "plus")
                .font(DS.Typography.labelLg)
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(TileChrome())
        }
        .buttonStyle(.plain)
        .disabled(controller.flickerShutterValue == nil || !controller.offers(.flickerReductionShutter))
        .help(
            "\(direction < 0 ? "Lower" : "Raise") the flicker-reduction shutter by \(step). Parameters unverified.")
        .accessibilityLabel(direction < 0 ? "Nudge flicker shutter down" : "Nudge flicker shutter up")
    }
}

private struct NudgeStepTile: View {
    @AppStorage("nudgeStep") private var step = 1
    static let steps = [1, 2, 5, 10, 50]

    var body: some View {
        TileMenu(face: TileFace(label: "Nudge step", value: "\(step)", size: .medium), help: "How far − and + move") {
            TileChoices(selected: "\(step)", options: Self.steps.map(String.init)) { step = Int($0) ?? 1 }
        }
    }
}
