import SwiftUI
import ViewfinderNikon
import ViewfinderPicture

// Page 3 of the tile pages, Lens and monitoring: the lens and power zoom with the peaking and
// magnify settings, then the live view and picture, the look and exposure aids, framing, and the overlay
// switches. Each tile shares its state with the panel that holds the same setting, so the two never
// disagree. The Main page keeps the on/off switches for peaking, zebras, false color, LUT and magnify,
// with thirds, center, the virtual horizon and Rotate; this page holds the switches' settings,
// dimmed while the switch is off.

/// A tile of page 3.
enum LensMonitorTile {
    case lens, zoom(Int), zoomSpeed, zoomMemory(Int), cameraZoom, cameraMonitor
    case liveViewSize, liveViewDetail, rotation, hidePicture, snapshot
    case lutChoice, signal, peakingStyle, zebraLevel, falseColorScale, broadcastSafe
    case frameGuide(Int), squeeze, magnifyLevel
    case overlay(OverlaySwitch)
}

/// Something Viewfinder draws on the picture or does to it, on or off.
enum OverlaySwitch {
    case parade, vectorscope, thirds, center, flipHorizontal, flipVertical, audioMeters

    var label: String {
        switch self {
        case .parade: "Parade"
        case .vectorscope: "Vectorscope"
        case .thirds: "Thirds"
        case .center: "Center"
        case .flipHorizontal: "Flip H"
        case .flipVertical: "Flip V"
        case .audioMeters: "Audio meters"
        }
    }

    var help: String {
        switch self {
        case .parade: "RGB parade over the picture (⌥⌘6)"
        case .vectorscope: "Vectorscope over the picture (⌥⌘7)"
        case .thirds: "Rule-of-thirds lines over the picture"
        case .center: "A center mark over the picture"
        case .flipHorizontal: "Mirrors the picture left to right, for a rig that flips it. AF boxes and click-to-focus follow."
        case .flipVertical: "Mirrors the picture top to bottom, for a rig that flips it. AF boxes and click-to-focus follow."
        case .audioMeters: "The camera's audio meters over the picture"
        }
    }

    /// The label on a tile one unit wide, a line per word; Vectorscope breaks where the word does.
    var lines: [String] {
        self == .vectorscope ? ["Vector-", "scope"] : label.split(separator: " ").map(String.init)
    }

    @MainActor var keyPath: ReferenceWritableKeyPath<MonitorSettings, Bool> {
        switch self {
        case .parade: \.options.parade
        case .vectorscope: \.options.vectorscope
        case .thirds: \.options.grid
        case .center: \.options.centerMark
        case .flipHorizontal: \.options.flipHorizontal
        case .flipVertical: \.options.flipVertical
        case .audioMeters: \.showAudioMeters
        }
    }
}

extension Tile {
    init(_ kind: LensMonitorTile, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        self.init(.lensMonitor(kind), x, y, width, height)
    }
}

extension TilePage {
    /// Eight columns: lens and focus across the top, then the live view, the look and exposure
    /// aids, the frame guides and squeeze, and a row of overlay and flip switches.
    static let lensTiles = [
        Tile(.lens, 0, 0, 2, 2), Tile(.cameraZoom, 2, 0, 2, 2),
        Tile(.zoom(-1), 4, 0, 1, 1), Tile(.zoom(1), 5, 0, 1, 1), Tile(.zoomSpeed, 4, 1, 2, 1),
        Tile(.peakingStyle, 6, 0, 2, 2),
        Tile(.zoomMemory(0), 0, 2, 2, 1), Tile(.zoomMemory(1), 2, 2, 2, 1), Tile(.zoomMemory(2), 4, 2, 2, 1),
        Tile(.magnifyLevel, 6, 2, 2, 1),
        Tile(.signal, 0, 3, 2, 2), Tile(.liveViewSize, 2, 3, 2, 2), Tile(.liveViewDetail, 4, 3, 2, 2),
        Tile(.cameraMonitor, 6, 3, 2, 1), Tile(.hidePicture, 6, 4, 2, 1),
        Tile(.lutChoice, 0, 5, 2, 2), Tile(.falseColorScale, 2, 5, 2, 2), Tile(.zebraLevel, 4, 5, 2, 2),
        Tile(.broadcastSafe, 6, 5, 2, 2),
        Tile(.frameGuide(0), 0, 7, 2, 2), Tile(.frameGuide(1), 2, 7, 2, 2), Tile(.frameGuide(2), 4, 7, 2, 2),
        Tile(.squeeze, 6, 7, 2, 2),
        Tile(.overlay(.parade), 0, 9, 2, 1), Tile(.overlay(.vectorscope), 2, 9, 2, 1),
        Tile(.overlay(.audioMeters), 4, 9, 2, 1),
        Tile(.overlay(.flipHorizontal), 6, 9, 1, 1), Tile(.overlay(.flipVertical), 7, 9, 1, 1),
    ]

    /// Six columns, the same tiles: the live view settings and the switches grow into the extra rows.
    static let tallLensTiles = [
        Tile(.lens, 0, 0, 2, 2), Tile(.cameraZoom, 2, 0, 2, 2), Tile(.peakingStyle, 4, 0, 2, 2),
        Tile(.zoom(-1), 0, 2, 1, 1), Tile(.zoom(1), 1, 2, 1, 1), Tile(.zoomSpeed, 2, 2, 2, 1),
        Tile(.magnifyLevel, 4, 2, 2, 1),
        Tile(.zoomMemory(0), 0, 3, 2, 1), Tile(.zoomMemory(1), 2, 3, 2, 1), Tile(.zoomMemory(2), 4, 3, 2, 1),
        Tile(.liveViewSize, 0, 4, 3, 2), Tile(.liveViewDetail, 3, 4, 3, 2),
        Tile(.hidePicture, 0, 6, 3, 1), Tile(.cameraMonitor, 3, 6, 3, 1),
        Tile(.signal, 0, 7, 2, 2), Tile(.lutChoice, 2, 7, 2, 2), Tile(.falseColorScale, 4, 7, 2, 2),
        Tile(.zebraLevel, 0, 9, 2, 2), Tile(.broadcastSafe, 2, 9, 2, 2), Tile(.squeeze, 4, 9, 2, 2),
        Tile(.frameGuide(0), 0, 11, 2, 2), Tile(.frameGuide(1), 2, 11, 2, 2), Tile(.frameGuide(2), 4, 11, 2, 2),
        Tile(.overlay(.parade), 0, 13, 3, 1.5), Tile(.overlay(.vectorscope), 3, 13, 3, 1.5),
        Tile(.overlay(.flipHorizontal), 0, 14.5, 2, 1.5), Tile(.overlay(.flipVertical), 2, 14.5, 2, 1.5),
        Tile(.overlay(.audioMeters), 4, 14.5, 2, 1.5),
    ]
}

// MARK: - The tiles

struct LensMonitorTileView: View {
    let kind: LensMonitorTile
    let size: TileValueSize
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var monitor: MonitorSettings
    @AppStorage("zoomSpeed") private var zoomSpeed = Int(NikonZoomSpeed.medium.rawValue)

    var body: some View {
        switch kind {
        case .lens:
            TileReadout(
                face: TileFace(
                    label: "Lens", value: controller.focalLengthLabel ?? "—",
                    detail: controller.zoomPosition.map { ["Zoom position \($0)"] } ?? [], size: size,
                    dim: controller.focalLengthLabel == nil),
                help: "The focal length the camera reports, and the power zoom's position when it has one.")
        case .zoom(let direction): ZoomTile(direction: direction)
        case .zoomSpeed:
            let options = [(value: 1, label: "Slow"), (value: 2, label: "Medium"), (value: 3, label: "Fast")]
            TileMenu(
                face: TileFace(
                    label: "Zoom speed", value: options.first { $0.value == zoomSpeed }?.label ?? "Medium", size: size,
                    dim: !controller.offers(.powerZoom)),
                help: "How fast Wide and Tele move the power zoom"
            ) {
                TileOptionList(options: options, selected: zoomSpeed) { zoomSpeed = $0 }
            }
        case .zoomMemory(let slot): ZoomMemoryTile(slot: slot)
        case .cameraZoom: CameraZoomTile(size: size)
        case .cameraMonitor:
            let off = controller.monitorIsOff ?? false
            TileSwitch(
                label: "Monitor off", isOn: off,
                help: controller.offers(.monitorOff)
                    ? "Turns the camera's own screen off or back on. Shows what the camera reports. Parameters unverified."
                    : "This camera doesn't list turning its monitor off.",
                lines: size == .small ? ["Monitor", "off"] : nil
            ) {
                controller.run(tool: .monitor(off: !off))
            }
            .disabled(!controller.offers(.monitorOff))
        case .liveViewSize:
            TileMenu(
                face: TileFace(label: "Live view size", value: controller.streamPreset.label, size: size),
                help: "How big a picture the camera sends: Fast is smaller and quicker over Wi-Fi, Quality is larger."
            ) {
                TileOptionList(options: StreamSize.allCases.map { ($0, $0.label) }, selected: controller.streamPreset) {
                    controller.streamPreset = $0
                }
            }
        case .liveViewDetail:
            TileMenu(
                face: TileFace(label: "Live view detail", value: controller.qualityBias.label, size: size),
                help: "How much the camera compresses the picture it sends: Fast is quickest, Quality is sharpest."
            ) {
                TileOptionList(options: StreamDetail.allCases.map { ($0, $0.label) }, selected: controller.qualityBias) {
                    controller.qualityBias = $0
                }
            }
        case .rotation:
            TileMenu(
                face: TileFace(label: "Rotate", value: controller.previewRotation.label, size: size),
                help: "Turns the picture on this Mac only. ⌘[ and ⌘] turn it a quarter turn."
            ) {
                TileOptionList(
                    options: PreviewRotation.allCases.map { ($0, $0.label) }, selected: controller.previewRotation
                ) {
                    controller.previewRotation = $0
                }
            }
        case .hidePicture:
            TileSwitch(
                label: "Hide picture", isOn: controller.pictureHidden,
                help: "Stops live view to save camera heat and Wi-Fi. Control stays. ⇧⌘H"
            ) {
                controller.pictureHidden.toggle()
            }
        case .snapshot:
            Button {
                Snapshot.save(controller: controller)
            } label: {
                HStack(spacing: DS.Space.space6) {
                    Image(systemName: "camera").font(DS.Typography.labelLg)
                    Text("SNAPSHOT").font(.edgePrint).lineLimit(1).minimumScaleFactor(0.5)
                }
                .foregroundStyle(controller.isConnected ? Theme.ink : Theme.inkDisabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(TileChrome())
            }
            .buttonStyle(.plain)
            .disabled(!controller.isConnected)
            .help("Saves the picture as shown, with guides, settings and timecode burned in (⌥⌘S)")
        case .lutChoice:
            TileMenu(
                face: TileFace(label: "LUT", value: monitor.lutName, size: size),
                help: "Choose the LUT. The LUT tile on the Main page turns it on and off (⌥⌘L)."
            ) {
                LUTMenuItems(monitor: monitor)
            }
        case .signal:
            let auto = monitor.options.signal == .auto
            TileMenu(
                face: TileFace(
                    label: "Signal", value: auto ? "Auto" : monitor.options.signal.label,
                    detail: auto ? [(monitor.cameraTransfer ?? .rec709).label] : [], size: size),
                help: "How peaking, zebras, false color and the scopes read the picture. Auto follows the tone the camera records in."
            ) {
                Picker("Signal", selection: $monitor.options.signal) {
                    SignalPickerItems(monitor: monitor)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        case .peakingStyle:
            TileMenu(
                face: TileFace(
                    label: "Peaking",
                    value: "\(monitor.options.peakingColor.rawValue) · \(monitor.options.peakingSensitivity.rawValue)",
                    size: size, dim: !monitor.options.peaking),
                help: "Peaking color and sensitivity. The Peaking tile on the Main page turns it on (⌥⌘1)."
            ) {
                Section("Color") {
                    TileOptionList(
                        options: PeakingColour.allCases.map { ($0, $0.rawValue) }, selected: monitor.options.peakingColor
                    ) {
                        monitor.options.peakingColor = $0
                    }
                }
                Section("Sensitivity") {
                    TileOptionList(
                        options: PeakingSensitivity.allCases.map { ($0, $0.rawValue) },
                        selected: monitor.options.peakingSensitivity
                    ) {
                        monitor.options.peakingSensitivity = $0
                    }
                }
            }
        case .zebraLevel:
            TileMenu(
                face: TileFace(
                    label: "Zebras above", value: "\(Int(monitor.options.zebraLevel)) IRE",
                    detail: monitor.options.zebraMidtone ? ["and 55 IRE"] : [], size: size, dim: !monitor.options.zebra),
                help: "Where the zebras start, and a band around 55 IRE for skin tones. The Zebras tile on the Main page turns them on (⌥⌘2)."
            ) {
                TileOptionList(
                    options: MonitorOptions.zebraLevels.map { ($0, "Above \(Int($0)) IRE") }, selected: monitor.options.zebraLevel
                ) {
                    monitor.options.zebraLevel = $0
                }
                Divider()
                Toggle("55 IRE Band", isOn: $monitor.options.zebraMidtone)
            }
        case .falseColorScale:
            TileMenu(
                face: TileFace(
                    label: "False color scale", value: monitor.options.falseColorScale.menuLabel, size: size,
                    dim: !monitor.options.falseColor),
                help: "Which scale false color paints. The False color tile on the Main page turns it on (⌥⌘3)."
            ) {
                TileOptionList(
                    options: FalseColourScale.allCases.map { ($0, $0.menuLabel) }, selected: monitor.options.falseColorScale
                ) {
                    monitor.options.falseColorScale = $0
                }
            }
        case .broadcastSafe:
            let on = monitor.options.broadcastSafe
            TileMenu(
                face: TileFace(
                    label: "Broadcast safe", value: on ? Self.shortLabel(monitor.options.broadcastSafeRule) : "Off",
                    size: size),
                help: "Marks levels outside the legal range for broadcast (⌥⌘8)"
            ) {
                Button {
                    monitor.options.broadcastSafe = false
                } label: {
                    if on { Text("Off") } else { Label("Off", systemImage: "checkmark") }
                }
                Divider()
                TileOptionList(
                    options: BroadcastSafeRule.allCases.map { ($0, $0.label) },
                    selected: on ? monitor.options.broadcastSafeRule : nil
                ) {
                    monitor.options.broadcastSafeRule = $0
                    monitor.options.broadcastSafe = true
                }
            }
        case .frameGuide(let slot):
            let guide = monitor.options.guides[slot]
            TileMenu(
                face: TileFace(
                    label: "Frame guide \(slot + 1)",
                    value: guide.ratio == .custom ? String(format: "%.2f:1", guide.customRatio) : guide.ratio.label,
                    size: size, dim: guide.ratio == .off),
                help: "Frame guide \(slot + 1). Its color, shading and position are in the Monitoring panel."
            ) {
                TileOptionList(options: FrameGuide.allCases.map { ($0, $0.label) }, selected: guide.ratio) {
                    monitor.options.guides[slot].ratio = $0
                }
            }
        case .squeeze:
            let factor = monitor.options.desqueeze
            TileMenu(
                face: TileFace(
                    label: "Squeeze", value: factor <= 1 ? "Off" : MonitorSettings.factorLabel(factor), size: size,
                    dim: factor <= 1),
                help: "Stretches an anamorphic picture back to its shape"
            ) {
                TileOptionList(
                    options: MonitorOptions.desqueezeFactors.map { ($0, $0 <= 1 ? "Off" : MonitorSettings.factorLabel($0)) },
                    selected: factor
                ) {
                    monitor.options.desqueeze = $0
                }
            }
        case .magnifyLevel:
            let level = monitor.magnify
            TileMenu(
                face: TileFace(
                    label: "Magnify", value: level > 1 ? MonitorSettings.magnifyLabel(level) : "Off", size: size,
                    dim: level <= 1),
                help: "Zooms the picture on this Mac around the focus point (⌥⌘9). The Magnify tile on the Main page turns it on and off."
            ) {
                TileOptionList(
                    options: [(1.0, "Off")] + MonitorSettings.magnifyLevels.map { ($0, MonitorSettings.magnifyLabel($0)) },
                    selected: level
                ) {
                    monitor.setMagnify($0, centre: controller.feed.focusCentre)
                }
            }
        case .overlay(let overlay):
            TileSwitch(
                label: overlay.label, isOn: monitor[keyPath: overlay.keyPath], help: overlay.help,
                lines: size == .small ? overlay.lines : nil
            ) {
                monitor[keyPath: overlay.keyPath].toggle()
            }
        }
    }

    private static func shortLabel(_ rule: BroadcastSafeRule) -> String {
        switch rule {
        case .composite120: "−20…120 IRE"
        case .composite110: "−10…110 IRE"
        case .videoLevels: "EBU R103"
        }
    }
}

/// Choices from a fixed list, the current one checked.
private struct TileOptionList<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    let selected: Value?
    let onSelect: (Value) -> Void

    var body: some View {
        ForEach(options.indices, id: \.self) { index in
            let option = options[index]
            Button {
                onSelect(option.value)
            } label: {
                if option.value == selected { Label(option.label, systemImage: "checkmark") } else { Text(option.label) }
            }
        }
    }
}

/// One step of the power zoom, at the zoom speed.
private struct ZoomTile: View {
    let direction: Int
    @EnvironmentObject private var controller: CameraController
    @AppStorage("zoomSpeed") private var speed = Int(NikonZoomSpeed.medium.rawValue)
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let wide = direction < 0
        let usable = controller.offers(.powerZoom) && !controller.isCameraZoomed
        Button {
            controller.run(tool: .zoom(wide ? .wide : .tele, NikonZoomSpeed(rawValue: UInt32(speed)) ?? .medium))
        } label: {
            VStack(spacing: DS.Space.space2) {
                Image(systemName: wide ? "minus.magnifyingglass" : "plus.magnifyingglass")
                    .font(DS.Typography.labelLg)
                Text(wide ? "WIDE" : "TELE").font(.edgePrint)
            }
            .foregroundStyle(usable && enabled ? Theme.ink : Theme.inkDisabled)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(TileChrome())
        }
        .buttonStyle(.plain)
        .disabled(!usable)
        .help(help(wide: wide))
        .accessibilityLabel(wide ? "Zoom out" : "Zoom in")
    }

    private func help(wide: Bool) -> String {
        if !controller.offers(.powerZoom) { return "This camera doesn't list power zoom." }
        if controller.isCameraZoomed {
            return "Off while the camera's own zoom magnifies, as on the camera. Set Camera zoom back to the whole frame."
        }
        return "\(wide ? "Zooms out" : "Zooms in") one step. Parameters unverified."
    }
}

/// A remembered zoom position: a click zooms back to it, or stores the current one in an empty
/// slot. Shared with the Camera tools panel.
private struct ZoomMemoryTile: View {
    let slot: Int
    @EnvironmentObject private var controller: CameraController
    @AppStorage("zoomMemory") private var memory = ZoomMemory.empty
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let stored = ZoomMemory.slots(memory)[slot]
        let usable = controller.offers(.powerZoom) && !controller.isCameraZoomed
            && (stored != nil || controller.zoomPosition != nil)
        Button {
            if let stored {
                controller.run(tool: .recallZoom(stored))
            } else {
                memory = ZoomMemory.setting(slot, to: controller.zoomPosition, in: memory)
            }
        } label: {
            VStack(spacing: DS.Space.space2) {
                Text("M\(slot + 1)")
                    .font(DS.Typography.labelMd.width(.condensed))
                    .foregroundStyle(usable && enabled ? Theme.ink : Theme.inkDisabled)
                Text(stored.map(String.init) ?? "EMPTY")
                    .font(.edgePrint.monospacedDigit())
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(TileChrome())
        }
        .buttonStyle(.plain)
        .disabled(!usable)
        .contextMenu {
            Button("Store Current Position") { memory = ZoomMemory.setting(slot, to: controller.zoomPosition, in: memory) }
                .disabled(controller.zoomPosition == nil)
            Button("Clear") { memory = ZoomMemory.setting(slot, to: nil, in: memory) }
                .disabled(stored == nil)
        }
        .help(
            stored.map { "Zooms back to \($0). Right-click to store the current position or clear it." }
                ?? "Empty: a click stores the current zoom position. Parameters unverified.")
        .accessibilityLabel("Zoom memory \(slot + 1)")
        .accessibilityValue(stored.map(String.init) ?? "Empty")
    }
}

/// The camera's own zoom, in real sensor pixels: steps as the camera numbers them.
private struct CameraZoomTile: View {
    let size: TileValueSize
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        let choices = controller.cameraZoomChoices
        if let first = choices.first {
            let current = choices.first { $0.value.sameNumber(as: controller.cameraZoom ?? .unsigned(.max)) } ?? first
            TileMenu(
                face: TileFace(label: "Camera zoom", value: current.label, size: size),
                help: "The camera's own zoom: real sensor pixels, steps shown as the camera's numbers. Viewfinder sets it back to the first step before recording. Parameters unverified on a real ZR."
            ) {
                ForEach(choices) { choice in
                    Button {
                        controller.setCameraZoom(choice.value)
                    } label: {
                        if choice == current { Label(choice.label, systemImage: "checkmark") } else { Text(choice.label) }
                    }
                }
            }
        } else {
            TileReadout(
                face: TileFace(label: "Camera zoom", value: "—", size: size, dim: true),
                help: "The camera hasn't listed its zoom steps.")
        }
    }
}
