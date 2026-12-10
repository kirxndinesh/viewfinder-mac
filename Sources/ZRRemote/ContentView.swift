import AppKit
import ViewfinderPicture
import SwiftUI
import ViewfinderNikon
import ViewfinderPTP

struct ContentView: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        Group {
            if controller.isConnected {
                MonitorView()
            } else {
                ConnectView()
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }
}

// MARK: - Monitor

/// The picture between two edge strips, the way a frame sits between the margins of a print:
/// status along the top edge, exposure along the bottom, and the inspector beside it.
private struct MonitorView: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var layout: LayoutStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            // Above the picture and inspector that follow it: views below may reach up into the
            // strip for hit-testing (clipping only clips drawing), and the strip's buttons must win.
            TopEdgeStrip()
                .zIndex(1)
            Seam()
            WarningsBar()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    FeedView()
                        .overlay { TallyBorder() }
                    Seam()
                    Group {
                        if controller.readings.isVideoMode == false {
                            PhotoStrip()
                        } else {
                            ExposureStrip()
                        }
                    }
                    .disabled(controller.controlsLocked)
                }
                if controller.sidebarVisible {
                    HStack(spacing: 0) {
                        Seam(axis: .vertical)
                        Group {
                            if layout.current.tilePages {
                                TileInspector()
                            } else {
                                Inspector()
                            }
                        }
                        .frame(width: Theme.inspectorWidth)
                    }
                    .transition(.move(edge: .trailing))
                }
            }
            .animation(MotionPreference(reduce: reduceMotion).spatial, value: controller.sidebarVisible)
            .clipped()
        }
        .background(Theme.picture)
    }
}

// MARK: Top edge strip

private struct TopEdgeStrip: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var feed: LiveFeed

    var body: some View {
        HStack(spacing: DS.Space.space12) {
            TallyBadge()
            // Timecode and frame rate come from the picture stream; while it's hidden they'd freeze.
            if let timecode = feed.timecode, feed.image != nil, !controller.pictureHidden {
                Text(timecode)
                    .font(.timecode)
                    .foregroundStyle(Theme.ink)
                    .allowsHitTesting(false)
                    .accessibilityLabel("Timecode \(timecode)")
            }
            Perforation()
                .allowsHitTesting(false)
            Text(cameraLine)
                .font(.edgePrint)
                .foregroundStyle(Theme.inkSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .allowsHitTesting(false)
            Spacer(minLength: DS.Space.space12)
            StatusReadouts()
            if !controller.sidebarVisible {
                if controller.readings.isVideoMode == false {
                    CompactShutterButton()
                } else {
                    CompactRecordButton()
                }
            }
            SidebarToggle()
        }
        .padding(.leading, Theme.windowButtonsInset)
        .padding(.trailing, DS.Space.space8)
        .frame(height: Theme.topStripHeight)
        .frame(maxWidth: .infinity)
        // The window drags by the strip's ground and its plain labels, which let clicks through.
        // Buttons sit in front of the ground, so a click that wobbles a point stays a click.
        .background { Theme.strip.dragsWindow() }
    }

    private var cameraLine: String {
        [controller.identity?.displayName ?? "Nikon camera", controller.currentHostLabel]
            .filter { !$0.isEmpty }
            .joined(separator: "  ")
    }
}

/// The camera's record state, read from across the room. Four states, each with its own word and
/// shape, so colour is never the only signal: recording, starting or stopping, standby, unknown.
private struct TallyBadge: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        let state = TallyState(recording: controller.isRecording, pending: controller.recordPending)
        HStack(spacing: DS.Space.space6) {
            switch state {
            case .recording:
                Circle().fill(Theme.onRecording).frame(width: DS.Space.space12, height: DS.Space.space12)
            case .pending:
                ProgressView().controlSize(.mini)
            case .standby, .unknown:
                Circle()
                    .strokeBorder(Theme.inkSecondary, lineWidth: DS.Radius.borderWidth1)
                    .frame(width: DS.Space.space12, height: DS.Space.space12)
            }
            Text(state.word)
                .font(DS.Typography.labelLg.weight(.heavy).width(.condensed))
        }
        .foregroundStyle(state == .recording ? Theme.onRecording : Theme.inkSecondary)
        .padding(.horizontal, DS.Space.space12)
        .frame(height: DS.Space.space24)
        .background {
            if state == .recording {
                DS.Radius.shape(DS.Radius.radiusControlSm).fill(Theme.recording)
            } else {
                DS.Radius.shape(DS.Radius.radiusControlSm)
                    .strokeBorder(Theme.edge, style: StrokeStyle(lineWidth: DS.Radius.borderWidth1, dash: state == .unknown ? [DS.Space.space2, DS.Space.space2] : []))
            }
        }
        .help(state.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.accessibilityLabel)
    }
}

/// While the camera records, a red border runs round the picture area, so the state reads from
/// across the room even with the inspector hidden. It lies over the area's outer edge, so the
/// picture never moves when recording starts, and clicks pass through to the picture. Snapshots
/// are made from the camera's frame, so it never appears in one.
private struct TallyBorder: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        if controller.isRecording == true {
            Rectangle()
                .strokeBorder(Theme.recording, lineWidth: Theme.tallyRule)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

enum TallyState: Equatable {
    case recording, pending, standby, unknown

    init(recording: Bool?, pending: Bool) {
        if pending {
            self = .pending
        } else {
            switch recording {
            case true?: self = .recording
            case false?: self = .standby
            case nil: self = .unknown
            }
        }
    }

    var word: String {
        switch self {
        case .recording: "REC"
        case .pending: "WAIT"
        case .standby: "STBY"
        case .unknown: "REC ?"
        }
    }

    var help: String {
        switch self {
        case .recording: "The camera is recording."
        case .pending: "Waiting for the camera to confirm."
        case .standby: "The camera is not recording."
        case .unknown: "The camera hasn't reported its record state yet."
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .recording: "Recording"
        case .pending: "Record command sent, waiting for the camera"
        case .standby: "Standby, not recording"
        case .unknown: "Record state not reported yet"
        }
    }
}

private struct StatusReadouts: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var feed: LiveFeed

    var body: some View {
        HStack(spacing: DS.Space.space12) {
            if feed.framesPerSecond >= 0.5, feed.image != nil, !controller.pictureHidden {
                Text(String(format: "%.0f FPS", feed.framesPerSecond))
                    .font(.edgePrint)
                    .foregroundStyle(Theme.edgeInk)
                    .help("Live view frames per second on this Mac.")
                    .accessibilityLabel(String(format: "Live view %.0f frames per second", feed.framesPerSecond))
            }
            if let card = controller.storageLabel {
                Perforation()
                Label {
                    Text(card.uppercased())
                } icon: {
                    Image(systemName: "sdcard")
                }
                .font(.edgePrint)
                .foregroundStyle(Theme.edgeInk)
                .help("Card space")
                .accessibilityLabel("Card, \(card)")
            }
            if let battery = controller.battery, battery != .unknown {
                Perforation()
                let external = controller.readings.onExternalPower == true
                let bars = battery.filledBars
                let low = (battery == .critical || bars <= 1) && !external
                Label {
                    Text("\(bars)/\(NikonBattery.barCount)")
                } icon: {
                    Image(systemName: Self.batterySymbol(bars: bars, external: external))
                }
                .font(.edgePrint)
                .foregroundStyle(low ? Theme.warning : Theme.edgeInk)
                .help(external ? "Battery bars, on external power" : "Battery bars, as the camera shows them")
                .accessibilityLabel(
                    "Battery \(bars) of \(NikonBattery.barCount) bars" + (external ? ", external power" : ""))
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }

    static func batterySymbol(bars: Int, external: Bool) -> String {
        if external { return "battery.100percent.bolt" }
        switch bars {
        case 5...: return "battery.100percent"
        case 4: return "battery.75percent"
        case 3: return "battery.50percent"
        case 2: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
}

private struct CompactRecordButton: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        let recording = controller.isRecording == true
        Button {
            controller.toggleRecording()
        } label: {
            Label(recording ? "Stop" : "Record", systemImage: recording ? "stop.fill" : "record.circle")
        }
        .controlSize(.small)
        .disabled(controller.recordPending)
        .help(recording ? "Stop recording (⌘R)" : "Start recording (⌘R)")
    }
}

private struct SidebarToggle: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        Button {
            controller.toggleSidebar()
        } label: {
            Image(systemName: "sidebar.right")
                .frame(width: DS.Space.space24, height: DS.Space.space20)
                .contentShape(Rectangle())
        }
        .buttonStyle(StripIconButtonStyle(active: controller.sidebarVisible))
        .accessibilityLabel(controller.sidebarVisible ? "Hide inspector" : "Show inspector")
        .help(controller.sidebarVisible ? "Hide inspector (⌃⌘S)" : "Show inspector (⌃⌘S)")
    }
}

private struct StripIconButtonStyle: ButtonStyle {
    var active = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(active ? Theme.ink : Theme.inkSecondary)
            .background(
                DS.Radius.shape(DS.Radius.radiusControlSm)
                    .fill(configuration.isPressed ? Theme.cellPressed : (hovering ? Theme.cellHover : .clear))
            )
            .onHover { hovering = $0 }
    }
}

// MARK: Picture

private struct FeedView: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var feed: LiveFeed
    @EnvironmentObject private var monitor: MonitorSettings

    var body: some View {
        GeometryReader { geometry in
            let turns = controller.previewRotation.quarterTurns(camera: feed.cameraRotation)
            // `fitted` is where the picture lands on screen, after rotation. `upright` is the
            // picture's own size before it is turned: width and height swap for a quarter turn.
            let fitted = fittedRect(in: geometry.size, turns: turns)
            let upright =
                turns.isMultiple(of: 2)
                ? fitted.size : CGSize(width: fitted.height, height: fitted.width)
            // Flip, de-squeeze and magnify, exactly as the picture was drawn with them.
            let shape = monitor.geometry
            ZStack(alignment: .topLeading) {
                Theme.picture

                if let image = feed.image, !controller.pictureHidden {
                    // Picture and AF boxes turn together, so the boxes stay on their subjects.
                    ZStack(alignment: .topLeading) {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .interpolation(.medium)
                            .frame(width: upright.width, height: upright.height)
                        AFBoxesOverlay(rect: CGRect(origin: .zero, size: upright), geometry: shape)
                        if monitor.showHorizon, let level = feed.level {
                            HorizonOverlay(
                                roll: shape.shownRoll(level.signedRoll),
                                rect: CGRect(origin: .zero, size: upright))
                        }
                    }
                    .frame(width: upright.width, height: upright.height)
                    .rotationEffect(.degrees(Double(turns) * 90))
                    .position(x: fitted.midX, y: fitted.midY)

                    // Guides follow the picture as it appears, so a 9:16 guide fits a vertical shot.
                    // They frame the whole picture, so they step aside while it is magnified.
                    if monitor.magnify > 1 {
                        MagnifyBadge(level: monitor.magnify) { monitor.setMagnify(1) }
                            .offset(x: fitted.minX + DS.Space.space8, y: fitted.minY + DS.Space.space8)
                    } else {
                        GuidesOverlay(rect: fitted, options: monitor.options)
                    }
                }

                if controller.pictureHidden {
                    PictureMessage(systemImage: "eye.slash", text: "Picture hidden. Camera control stays live.")
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else if let status = feed.status ?? (feed.image == nil ? "Waiting for picture…" : nil) {
                    PictureMessage(systemImage: nil, text: status)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }

                if !controller.pictureHidden, monitor.showAudioMeters {
                    AudioMetersOverlay()
                        .frame(
                            width: geometry.size.width, height: geometry.size.height,
                            alignment: .topTrailing)
                }

                if !controller.pictureHidden {
                    ScopesOverlay(maxWidth: geometry.size.width)
                        .frame(
                            width: geometry.size.width, height: geometry.size.height,
                            alignment: .bottomLeading)
                }

                if let notice = controller.notice {
                    NoticeBanner(text: notice) { controller.notice = nil }
                        .padding(DS.Space.space16)
                        .frame(
                            width: geometry.size.width, height: geometry.size.height,
                            alignment: .top)
                }
            }
            // Overlays never widen the picture area, whatever they hold.
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                guard feed.image != nil, !controller.pictureHidden, fitted.contains(location)
                else { return }
                // Screen → the picture as drawn (undo the turn) → the camera's own picture (undo
                // magnify and flips).
                let shown = Self.cameraPoint(
                    onScreen: CGPoint(
                        x: (location.x - fitted.minX) / fitted.width,
                        y: (location.y - fitted.minY) / fitted.height),
                    turns: turns)
                let point = MonitorSettings.clampUnit(monitor.geometry.sourcePoint(fromShown: shown))
                controller.focus(atNormalized: point)
                // Magnify follows the focus point.
                monitor.moveMagnify(to: point)
            }
            .help("Click the picture to move the camera's focus point.")
        }
    }

    /// Maps a click on the turned picture (0...1 on each screen axis) back to the camera's own
    /// picture, undoing `turns` clockwise quarter turns.
    static func cameraPoint(onScreen p: CGPoint, turns: Int) -> CGPoint {
        switch ((turns % 4) + 4) % 4 {
        case 1: CGPoint(x: p.y, y: 1 - p.x)
        case 2: CGPoint(x: 1 - p.x, y: 1 - p.y)
        case 3: CGPoint(x: 1 - p.y, y: p.x)
        default: p
        }
    }

    private func fittedRect(in size: CGSize, turns: Int) -> CGRect {
        guard let image = feed.image, image.width > 0, image.height > 0, size.width > 0,
            size.height > 0
        else { return CGRect(origin: .zero, size: size) }
        let aspect =
            turns.isMultiple(of: 2)
            ? CGFloat(image.width) / CGFloat(image.height)
            : CGFloat(image.height) / CGFloat(image.width)
        var width = size.width
        var height = width / aspect
        if height > size.height {
            height = size.height
            width = height * aspect
        }
        return CGRect(
            x: (size.width - width) / 2, y: (size.height - height) / 2, width: width,
            height: height)
    }
}

private struct PictureMessage: View {
    let systemImage: String?
    let text: String

    var body: some View {
        HStack(spacing: DS.Space.space8) {
            if let systemImage {
                Image(systemName: systemImage).accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(text)
        }
        .font(.edgePrint)
        .foregroundStyle(Theme.edgeInk)
        .accessibilityElement(children: .combine)
    }
}

private struct NoticeBanner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.space8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Theme.edgeInk)
                .accessibilityHidden(true)
            Text(text)
                .font(DS.Typography.bodyMd)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .frame(width: DS.Space.space20, height: DS.Space.space20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(StripIconButtonStyle())
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, DS.Space.space12)
        .padding(.trailing, DS.Space.space6)
        .padding(.vertical, DS.Space.space6)
        .background(Theme.overlay, in: DS.Radius.shape(DS.Radius.radiusContainer))
        .overlay(DS.Radius.shape(DS.Radius.radiusContainer).strokeBorder(Theme.edge))
        .frame(maxWidth: DS.Space.space96 * 5)
        .accessibilityElement(children: .contain)
    }
}

/// The camera's own AF boxes from the live-view header, scaled onto the picture.
private struct AFBoxesOverlay: View {
    @EnvironmentObject private var feed: LiveFeed
    let rect: CGRect
    /// Boxes move with the picture: mirrored with a flip, enlarged with magnify, and hidden when
    /// magnify leaves them out of view.
    let geometry: PictureGeometry

    var body: some View {
        if let focus = feed.focus, focus.width > 0, focus.height > 0 {
            let w = CGFloat(focus.width)
            let h = CGFloat(focus.height)
            ForEach(Array(focus.boxes.enumerated()), id: \.offset) { index, box in
                if let centre = geometry.shownPoint(
                    fromSource: CGPoint(x: CGFloat(box.centerX) / w, y: CGFloat(box.centerY) / h))
                {
                    let size = geometry.shownSize(
                        fromSource: CGSize(width: CGFloat(box.width) / w, height: CGFloat(box.height) / h))
                    let selected = focus.selected >= focus.boxes.count || focus.selected == index
                    let color: Color =
                        focus.inFocus && selected
                        ? Theme.focusFound : (selected ? Theme.ink : Theme.inkSecondary)
                    Rectangle()
                        .strokeBorder(
                            color, lineWidth: selected ? DS.Radius.borderWidth2 : DS.Radius.borderWidth1
                        )
                        .frame(
                            width: max(DS.Space.space8, size.width * rect.width),
                            height: max(DS.Space.space8, size.height * rect.height)
                        )
                        .position(
                            x: rect.minX + centre.x * rect.width,
                            y: rect.minY + centre.y * rect.height)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// Says the picture is magnified, and turns it off. Magnify zooms the picture this Mac receives;
/// the camera's own display zoom (real sensor pixels) is in Camera Tools.
private struct MagnifyBadge: View {
    let level: Double
    let turnOff: () -> Void

    var body: some View {
        Button(action: turnOff) {
            HStack(spacing: DS.Space.space4) {
                Image(systemName: "plus.magnifyingglass").accessibilityHidden(true)
                Text("MAGNIFY \(MonitorSettings.magnifyLabel(level))")
                Image(systemName: "xmark").accessibilityHidden(true)
            }
            .font(.edgePrint)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, DS.Space.space8)
            .padding(.vertical, DS.Space.space4)
            .background(Theme.overlay, in: DS.Radius.shape(DS.Radius.radiusContainer))
            .overlay(DS.Radius.shape(DS.Radius.radiusContainer).strokeBorder(Theme.edge))
        }
        .buttonStyle(.plain)
        .help("Magnified on this Mac. Click the picture to focus there; the magnified area follows. Click here or press ⌥⌘9 to turn it off.")
        .accessibilityLabel("Magnify \(MonitorSettings.magnifyLabel(level)). Turn off")
    }
}

// MARK: Exposure strip

/// The bottom edge: exposure as the camera reports it, each value a menu, so exposure stays in
/// reach with the inspector hidden. Active assists are printed at the right end.
private struct ExposureStrip: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var monitor: MonitorSettings
    @EnvironmentObject private var layout: LayoutStore

    var body: some View {
        HStack(spacing: DS.Space.space4) {
            ForEach(Array(layout.current.visibleStrip.enumerated()), id: \.element) { index, item in
                if index > 0 { Perforation() }
                menu(for: item)
            }
            Spacer(minLength: DS.Space.space12)
            ViewThatFits(in: .horizontal) {
                AssistTags(tags: assistTags)
                AssistTags(tags: Array(assistTags.prefix(2)))
                AssistTags(tags: Array(assistTags.prefix(1)))
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .padding(.horizontal, DS.Space.space8)
        .frame(height: Theme.bottomStripHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.strip)
    }

    @ViewBuilder
    private func menu(for item: StripItem) -> some View {
        switch item {
        case .iso:
            StripMenu(
                label: "ISO", spoken: "ISO", value: controller.isoLabel, selected: controller.isoSelection,
                options: controller.isoOptions
            ) { controller.set(.iso, to: $0) }
        case .shutter:
            StripMenu(
                label: controller.readings.shutterMode == .speed ? "SHUTTER" : "ANGLE",
                spoken: controller.readings.shutterMode == .speed ? "Shutter speed" : "Shutter angle",
                value: controller.shutterLabel ?? "—", selected: controller.shutterLabel,
                options: controller.shutterOptions
            ) { controller.set(.shutter, to: $0) }
        case .iris:
            StripMenu(
                label: "IRIS", spoken: "Iris", value: controller.readings.fNumber ?? "—",
                selected: controller.readings.fNumber,
                options: controller.apertureOptions
            ) { controller.set(.aperture, to: $0) }
        case .whiteBalance:
            StripMenu(
                label: "WB", spoken: "White balance", value: controller.whiteBalanceLabel ?? "—",
                selected: controller.whiteBalanceLabel,
                options: controller.whiteBalancePresets,
                secondaryTitle: "Color Temperature",
                secondaryOptions: controller.kelvinOptions
            ) { controller.set(.whiteBalance, to: $0) }
        case .focus:
            StripMenu(
                label: "FOCUS", spoken: "Focus mode", value: controller.readings.focusMode ?? "—",
                selected: controller.readings.focusMode,
                options: controller.focusModeOptions
            ) { controller.setFocusMode($0) }
        }
    }

    private var assistTags: [String] {
        let options = monitor.options
        var tags: [String] = []
        // What changes the picture's shape first: it is the easiest to forget.
        if monitor.magnify > 1 { tags.append("MAG " + MonitorSettings.magnifyLabel(monitor.magnify)) }
        if options.flipHorizontal || options.flipVertical {
            tags.append(options.flipHorizontal && options.flipVertical ? "FLIP H+V" : options.flipHorizontal ? "FLIP H" : "FLIP V")
        }
        if options.desqueeze > 1.001 { tags.append("SQZ " + MonitorSettings.factorLabel(options.desqueeze)) }
        if !options.lut.isEmpty { tags.append("LUT " + monitor.lutName) }
        if options.peaking { tags.append("PEAK") }
        if options.zebra { tags.append("ZEBRA \(Int(options.zebraLevel))") }
        if options.falseColor { tags.append("FALSE COLOR") }
        if options.broadcastSafe { tags.append("SAFE") }
        for guide in options.activeGuides { tags.append(MonitorSettings.guideLabel(guide)) }
        return tags
    }
}

private struct AssistTags: View {
    let tags: [String]

    var body: some View {
        HStack(spacing: DS.Space.space8) {
            ForEach(tags, id: \.self) { tag in
                Text(tag.uppercased())
                    .font(.edgePrint)
                    .foregroundStyle(Theme.edgeInk)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Monitoring on: " + tags.joined(separator: ", "))
    }
}

/// Photo mode's bottom strip: the photo settings, and the last picture taken.
private struct PhotoStrip: View {
    @EnvironmentObject private var photo: PhotoMode
    /// The values and choices live in the controller's readings; watching it redraws the strip.
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        HStack(spacing: DS.Space.space4) {
            ViewThatFits(in: .horizontal) {
                menus(PhotoMode.stripCodes)
                menus(Array(PhotoMode.stripCodes.prefix(6)))
                menus(Array(PhotoMode.stripCodes.prefix(4)))
            }
            Spacer(minLength: DS.Space.space12)
            if let review = photo.review {
                HStack(spacing: DS.Space.space8) {
                    Text(review.name)
                        .font(.edgePrint)
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(1)
                    Image(nsImage: review.image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(height: Theme.bottomStripHeight - DS.Space.space12)
                        .clipShape(DS.Radius.shape(DS.Radius.radiusDetail))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Last picture: \(review.name)")
            }
        }
        .padding(.horizontal, DS.Space.space8)
        .frame(height: Theme.bottomStripHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.strip)
    }

    private func menus(_ entries: [(code: PTPPropertyCode, label: String, spoken: String)]) -> some View {
        HStack(spacing: DS.Space.space4) {
            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                if index > 0 { Perforation() }
                StripMenu(
                    label: entry.label, spoken: entry.spoken, value: photo.shown(entry.code) ?? "—",
                    selected: photo.value(entry.code), options: photo.options(entry.code)
                ) { photo.choose($0, for: entry.code) }
            }
        }
        .fixedSize()
    }
}

/// One exposure value in the bottom strip: small label, large value, opens the camera's choices.
private struct StripMenu: View {
    let label: String
    /// What VoiceOver and the tooltip say: the strip's short label written out.
    let spoken: String
    let value: String
    let selected: String?
    let options: [String]
    var secondaryTitle: String? = nil
    var secondaryOptions: [String] = []
    let onSelect: (String) -> Void

    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    private var empty: Bool { options.isEmpty && secondaryOptions.isEmpty }

    var body: some View {
        Menu {
            SettingMenuItems(
                selected: selected, options: options, secondaryTitle: secondaryTitle,
                secondaryOptions: secondaryOptions, onSelect: onSelect)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.space6) {
                Text(label)
                    .font(.edgePrint)
                    .foregroundStyle(Theme.inkSecondary)
                Text(value)
                    .font(.edgeValue)
                    .foregroundStyle(empty ? Theme.inkSecondary : Theme.ink)
                    .monospacedDigit()
                // No chevron while the strip is locked: the value stays readable but doesn't open.
                Image(systemName: "chevron.down")
                    .font(DS.Typography.labelSm)
                    .foregroundStyle(hovering ? Theme.ink : Theme.inkSecondary)
                    .opacity(enabled ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, DS.Space.space8)
            .frame(height: DS.Space.space32)
            .background(
                DS.Radius.shape(DS.Radius.radiusControl).fill(hovering && !empty && enabled ? Theme.cellHover : .clear)
            )
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(spoken) \(value)")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(empty)
        .onHover { hovering = $0 }
        .help(empty ? "Waiting for the camera to list its \(spoken.lowercased()) values." : "Change \(spoken.lowercased())")
        .accessibilityLabel("\(spoken) \(value)")
    }
}

/// The camera's advertised values with the current one checked, plus an optional submenu.
private struct SettingMenuItems: View {
    let selected: String?
    let options: [String]
    let secondaryTitle: String?
    let secondaryOptions: [String]
    let onSelect: (String) -> Void

    var body: some View {
        if options.isEmpty && secondaryOptions.isEmpty {
            Text("Waiting for the camera…")
        }
        ForEach(options, id: \.self) { option in
            Button {
                onSelect(option)
            } label: {
                if option == selected {
                    Label(option, systemImage: "checkmark")
                } else {
                    Text(option)
                }
            }
        }
        if let secondaryTitle, !secondaryOptions.isEmpty {
            Divider()
            Menu(secondaryTitle) {
                ForEach(secondaryOptions, id: \.self) { option in
                    Button {
                        onSelect(option)
                    } label: {
                        if option == selected {
                            Label(option, systemImage: "checkmark")
                        } else {
                            Text(option)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Inspector

private struct Inspector: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var layout: LayoutStore

    @ViewBuilder
    private func section(_ panel: InspectorPanel) -> some View {
        switch panel {
        case .camera: CameraSection()
        case .recording: RecordingSection()
        case .exposure: ExposureSettingsSection()
        case .focus: FocusSection()
        case .audio: AudioSection()
        case .stabilisation: StabilisationSection()
        case .tools: CameraToolsSection()
        case .picture: PictureSection()
        case .monitoring: MonitoringSection()
        case .log: ConnectionLog()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: DS.Space.space16) {
                        header
                        CaptureModePicker()
                            .disabled(controller.controlsLocked)
                        if controller.readings.isVideoMode == false {
                            ShutterControl()
                        } else {
                            RecordControl()
                        }
                    }
                    .inspectorSection()
                    // Order and visibility from the layout (View > Customize Layout).
                    ForEach(layout.current.visiblePanels) { panel in
                        Seam()
                        section(panel).inspectorSection()
                            .disabled(controller.controlsLocked && panel != .log)
                    }
                }
                .toggleStyle(EdgeCheckboxStyle())
            }
            .scrollContentBackground(.hidden)
            Seam()
            // Apart from everything else, so it is never clicked on the way to something nearby.
            HStack {
                Button("Disconnect") { Task { await controller.disconnect() } }
                    .help("Ends live view and frees the camera for another controller. Never stops a recording.")
                Spacer()
            }
            .padding(.horizontal, DS.Space.space16)
            .padding(.vertical, DS.Space.space12)
        }
        .background(Theme.panel)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Space.space2) {
            if controller.controlsLocked {
                HStack {
                    Label("Settings locked", systemImage: "lock.fill")
                        .font(DS.Typography.labelMd)
                        .foregroundStyle(Theme.edgeInk)
                    Spacer()
                    Button("Unlock") { controller.controlsLocked = false }
                        .controlSize(.small)
                        .help("Let clicks change settings again (⌃⌘K)")
                }
                .padding(.bottom, DS.Space.space8)
            }
            Text(controller.identity?.displayName ?? "Nikon camera")
                .font(DS.Typography.headlineSm)
                .foregroundStyle(Theme.ink)
            Text(
                [controller.identity?.model, controller.currentHostLabel]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
            )
            .font(DS.Typography.bodySm.monospacedDigit())
            .foregroundStyle(Theme.inkSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    func inspectorSection() -> some View {
        self
            .padding(.horizontal, DS.Space.space16)
            .padding(.vertical, DS.Space.space20)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The one primary action. It turns solid red only while the camera reports recording, so the
/// button and the tally in the top strip agree.
private struct RecordControl: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        let state = TallyState(recording: controller.isRecording, pending: controller.recordPending)
        Button {
            controller.toggleRecording()
        } label: {
            HStack(spacing: DS.Space.space12) {
                Group {
                    switch state {
                    case .pending:
                        ProgressView().controlSize(.small)
                    case .recording:
                        DS.Radius.shape(DS.Radius.radiusDetail)
                            .fill(Theme.onRecording)
                            .frame(width: DS.Space.space12, height: DS.Space.space12)
                    case .standby, .unknown:
                        Circle()
                            .fill(Theme.recording)
                            .frame(width: DS.Space.space16, height: DS.Space.space16)
                    }
                }
                .frame(width: DS.Space.space20)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title(state))
                        .font(DS.Typography.titleLg)
                    if let detail = detail(state) {
                        Text(detail)
                            .font(DS.Typography.labelSm)
                            .opacity(0.8)
                    }
                }
                Spacer()
                Text("⌘R")
                    .font(DS.Typography.labelMd.monospacedDigit())
                    .opacity(0.7)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(state == .recording ? Theme.onRecording : Theme.ink)
            .padding(.horizontal, DS.Space.space16)
            .frame(height: DS.Space.space48 + DS.Space.space4)
            .contentShape(Rectangle())
        }
        .buttonStyle(RecordButtonStyle(recording: state == .recording))
        .disabled(controller.recordPending)
        .help(state.help)
        .accessibilityLabel(title(state))
        .accessibilityValue(state.accessibilityLabel)
    }

    private func title(_ state: TallyState) -> String {
        switch state {
        case .recording: "Stop"
        case .pending: controller.isRecording == true ? "Stopping…" : "Starting…"
        case .standby, .unknown: "Record"
        }
    }

    private func detail(_ state: TallyState) -> String? {
        switch state {
        case .recording: "Recording on the camera"
        case .unknown: "State not reported yet"
        case .standby, .pending: nil
        }
    }
}

/// Video or photo: the camera's photo/video selector. Parameters unverified on a ZR.
private struct CaptureModePicker: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var photo: PhotoMode

    var body: some View {
        Picker("Capture", selection: Binding(get: { photo.isPhotoMode }, set: { photo.setPhotoMode($0) })) {
            Text("Video").tag(false)
            Text("Photo").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(controller.isRecording == true || photo.running != nil || photo.switching
            || controller.readings.isVideoMode == nil)
        .help("Switches the camera between video and photo (parameters unverified on a ZR)")
    }
}

/// The shutter. Press and hold: one frame, or a burst while held in a continuous drive; Bulb
/// stays open while held; Time opens on one press and closes on the next.
private struct ShutterControl: View {
    @EnvironmentObject private var photo: PhotoMode
    @EnvironmentObject private var controller: CameraController
    @State private var pressed = false

    var body: some View {
        let mode = photo.running ?? photo.pressMode
        let active = photo.running != nil
        HStack(spacing: DS.Space.space12) {
            ZStack {
                Circle().strokeBorder(Theme.ink, lineWidth: DS.Radius.borderWidth2)
                Circle().fill(active || pressed ? Theme.ink : Color.clear).padding(DS.Space.space4)
            }
            .frame(width: DS.Space.space20, height: DS.Space.space20)
            VStack(alignment: .leading, spacing: 0) {
                Text(title(mode, active: active)).font(DS.Typography.titleLg)
                detail(mode, active: active)
                    .font(DS.Typography.labelSm)
                    .opacity(0.8)
            }
            Spacer()
            Text("⌘⇧P")
                .font(DS.Typography.labelMd.monospacedDigit())
                .opacity(0.7)
                .accessibilityHidden(true)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, DS.Space.space16)
        .frame(height: DS.Space.space48 + DS.Space.space4)
        .background(DS.Radius.shape(DS.Radius.radiusContainer).fill(pressed ? Theme.cellPressed : Theme.cell))
        .overlay(
            DS.Radius.shape(DS.Radius.radiusContainer)
                .strokeBorder(active ? Theme.ink : Theme.edge, lineWidth: DS.Radius.borderWidth1)
        )
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressed else { return }
                    pressed = true
                    photo.shutterDown()
                }
                .onEnded { _ in
                    pressed = false
                    photo.shutterUp()
                }
        )
        .opacity(controller.isRecording == true ? 0.5 : 1)
        .help(help(mode))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Shutter")
        .accessibilityAction { photo.releaseOnce() }
    }

    private func title(_ mode: NikonPressMode, active: Bool) -> String {
        switch (mode, active) {
        case (.time, true): "Close Shutter"
        case (.bulb, true): "Exposing…"
        case (.burst, true): "Shooting…"
        case (_, true): "Taking…"
        default: "Shutter"
        }
    }

    @ViewBuilder private func detail(_ mode: NikonPressMode, active: Bool) -> some View {
        if active, let opened = photo.openedAt {
            TimelineView(.periodic(from: opened, by: 0.1)) { context in
                Text("Open \(String(format: "%.1f", context.date.timeIntervalSince(opened))) s")
                    .monospacedDigit()
            }
        } else if active, mode == .burst {
            Text("\(photo.frames) frame\(photo.frames == 1 ? "" : "s")").monospacedDigit()
        } else {
            Text(hint(mode))
        }
    }

    private func hint(_ mode: NikonPressMode) -> String {
        switch mode {
        case .single: "Press for one frame"
        case .burst: "Hold for a burst (30 frames at most)"
        case .bulb: "Bulb: open while held"
        case .time: "Time: press to open, again to close"
        }
    }

    private func help(_ mode: NikonPressMode) -> String {
        hint(mode) + ". The exposure ends if the app loses focus. Parameters unverified on a ZR."
    }
}

private struct CompactShutterButton: View {
    @EnvironmentObject private var photo: PhotoMode

    var body: some View {
        Button {
            photo.releaseOnce()
        } label: {
            Label(photo.running == .time ? "Close" : "Shutter", systemImage: "camera.shutter.button")
        }
        .controlSize(.small)
        .help("Release the shutter (⌘⇧P)")
    }
}

private struct RecordButtonStyle: ButtonStyle {
    let recording: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color =
            recording
            ? Theme.recording
            : (configuration.isPressed ? Theme.cellPressed : (hovering ? Theme.cellHover : Theme.cell))
        configuration.label
            .background(DS.Radius.shape(DS.Radius.radiusContainer).fill(fill))
            .overlay(
                DS.Radius.shape(DS.Radius.radiusContainer)
                    .strokeBorder(recording ? Theme.recording : Theme.edge, lineWidth: DS.Radius.borderWidth1)
            )
            .opacity(configuration.isPressed && recording ? 0.85 : 1)
            .onHover { hovering = $0 }
    }
}

private struct CameraSection: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space12) {
            SectionHeading("Camera")
            VStack(spacing: DS.Space.space8) {
                ReadoutRow(title: "Battery", value: controller.batteryLabel)
                ForEach(controller.cardLines, id: \.title) { line in
                    ReadoutRow(title: line.title, value: line.value)
                }
                if controller.cardLines.isEmpty {
                    ReadoutRow(title: "Card", value: nil)
                }
                ReadoutRow(title: "Format", value: controller.formatLabel.isEmpty ? nil : controller.formatLabel)
                ReadoutRow(title: "Lens", value: controller.focalLengthLabel)
                if let mode = controller.readings.exposureMode {
                    ReadoutRow(title: "Exposure mode", value: mode)
                }
            }
            if let warning = controller.warningLabel {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(DS.Typography.bodyMd)
                    .foregroundStyle(Theme.warning)
            }
            HStack {
                Button("Set camera clock") { controller.setCameraClock() }
                    .disabled(controller.isRecording == true)
                    .help("Sets the camera's date and time to this Mac's. Not while recording.")
                Spacer()
            }
            Text("ISO, shutter, iris, white balance and focus are along the bottom of the picture. Recording time left is an estimate.")
                .font(DS.Typography.labelSm)
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PictureSection: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space12) {
            SectionHeading("Live view")
            LabeledRow("Size") {
                EdgeSegmented(
                    title: "Size", selection: $controller.streamPreset,
                    options: StreamSize.allCases.map { (value: $0, label: $0.label) })
            }
            LabeledRow("Detail") {
                EdgeSegmented(
                    title: "Detail", selection: $controller.qualityBias,
                    options: StreamDetail.allCases.map { (value: $0, label: $0.label) })
            }
            LabeledRow("Rotate") {
                EdgeSegmented(
                    title: "Rotate", selection: $controller.previewRotation,
                    options: PreviewRotation.allCases.map { (value: $0, label: $0.label) })
            }
            .help("Turns the picture on this Mac only. ⌘[ and ⌘] turn it a quarter turn.")
            if controller.previewRotation == .auto {
                AutoRotationNote()
            }
            if !controller.cameraZoomChoices.isEmpty {
                LabeledRow("Cam zoom") {
                    Picker("Camera zoom", selection: Binding(
                        get: {
                            controller.cameraZoomChoices.first { $0.value.sameNumber(as: controller.cameraZoom ?? .unsigned(.max)) }?.value
                                ?? controller.cameraZoomChoices[0].value
                        },
                        set: { controller.setCameraZoom($0) }
                    )) {
                        ForEach(controller.cameraZoomChoices) { choice in
                            Text(choice.label).tag(choice.value)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .help("The camera's own zoom: real sensor pixels, steps shown as the camera's numbers. Viewfinder sets it back to the first step before recording. Parameters unverified on a real ZR.")
            }
            Toggle("Hide picture, keep control", isOn: $controller.pictureHidden)
                .help("Stops live view to save camera heat and Wi-Fi. ⇧⌘H")
            Text("Click the picture to move the focus point.")
                .font(DS.Typography.labelSm)
                .foregroundStyle(Theme.inkSecondary)
        }
    }
}

/// What the camera reports while Auto is on. A separate view so only this line follows the feed.
private struct AutoRotationNote: View {
    @EnvironmentObject private var feed: LiveFeed

    var body: some View {
        Text("Camera reports \(feed.cameraRotation.label). If the picture is still sideways, pick an angle.")
            .font(DS.Typography.labelSm)
            .foregroundStyle(Theme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// LUT, exposure and focus assists, scopes and guides (OpenZCine's monitoring tools).
private struct MonitoringSection: View {
    @EnvironmentObject private var monitor: MonitorSettings
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space12) {
            SectionHeading("Monitoring")

            LabeledRow("LUT") {
                Menu {
                    LUTMenuItems(monitor: monitor)
                } label: {
                    Text(monitor.lutName)
                }
                .menuStyle(.button)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let message = monitor.lutMessage {
                Text(message)
                    .font(DS.Typography.labelSm)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            LabeledRow("Signal") {
                Picker("Signal", selection: $monitor.options.signal) {
                    SignalPickerItems(monitor: monitor)
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .help(
                "How peaking, zebras, false color and the scopes read the picture. Auto follows the tone the camera records in."
            )
            if monitor.options.signal == .auto, monitor.cameraTransfer == nil {
                Text("The camera hasn't reported its tone, so Auto reads the picture as Rec.709.")
                    .font(DS.Typography.labelSm)
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SubHeading("Assists")
            Toggle("Focus peaking", isOn: $monitor.options.peaking)
            if monitor.options.peaking {
                HStack(spacing: DS.Space.space8) {
                    Picker("Color", selection: $monitor.options.peakingColor) {
                        ForEach(PeakingColour.allCases) { color in
                            Text(color.rawValue).tag(color)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    EdgeSegmented(
                        title: "Sensitivity", selection: $monitor.options.peakingSensitivity,
                        options: PeakingSensitivity.allCases.map { (value: $0, label: $0.rawValue) })
                }
                .padding(.leading, DS.Space.space20)
            }

            Toggle("Zebras", isOn: $monitor.options.zebra)
            if monitor.options.zebra {
                HStack(spacing: DS.Space.space8) {
                    Picker("Level", selection: $monitor.options.zebraLevel) {
                        ForEach(MonitorOptions.zebraLevels, id: \.self) { level in
                            Text("Above \(Int(level)) IRE").tag(level)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Toggle("55 IRE band", isOn: $monitor.options.zebraMidtone)
                        .help("Also stripes mid-tones around 55 IRE, a common skin-tone check.")
                }
                .padding(.leading, DS.Space.space20)
            }

            Toggle("False color", isOn: $monitor.options.falseColor)
            if monitor.options.falseColor {
                Picker("Scale", selection: $monitor.options.falseColorScale) {
                    ForEach(FalseColourScale.allCases, id: \.self) { scale in
                        Text(scale.menuLabel).tag(scale)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .padding(.leading, DS.Space.space20)
            }

            Toggle("Broadcast safe", isOn: $monitor.options.broadcastSafe)
                .help("Marks levels outside the legal range for broadcast.")
            if monitor.options.broadcastSafe {
                Picker("Limits", selection: $monitor.options.broadcastSafeRule) {
                    ForEach(BroadcastSafeRule.allCases) { rule in
                        Text(rule.label).tag(rule)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .padding(.leading, DS.Space.space20)
            }

            SubHeading("Scopes")
            Grid(horizontalSpacing: DS.Space.space6, verticalSpacing: DS.Space.space6) {
                GridRow {
                    scopeToggle("Histogram", $monitor.options.histogram)
                    scopeToggle("Waveform", $monitor.options.waveform)
                }
                GridRow {
                    scopeToggle("Parade", $monitor.options.parade)
                    scopeToggle("Vectorscope", $monitor.options.vectorscope)
                }
            }

            SubHeading("Guides")
            HStack(spacing: DS.Space.space6) {
                scopeToggle("Thirds", $monitor.options.grid)
                scopeToggle("Center", $monitor.options.centerMark)
            }
            ForEach(0..<MonitorOptions.guideCount, id: \.self) { slot in
                GuideSlotEditor(guide: $monitor.options.guides[slot], number: slot + 1)
            }

            SubHeading("View")
            HStack(spacing: DS.Space.space6) {
                scopeToggle("Flip H", $monitor.options.flipHorizontal)
                scopeToggle("Flip V", $monitor.options.flipVertical)
            }
            .help("Mirrors the picture for a rig that flips it. AF boxes and click-to-focus follow.")
            LabeledRow("Squeeze") {
                Picker("De-squeeze", selection: $monitor.options.desqueeze) {
                    ForEach(MonitorOptions.desqueezeFactors, id: \.self) { factor in
                        Text(factor <= 1 ? "Off" : MonitorSettings.factorLabel(factor)).tag(factor)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .help("Stretches an anamorphic picture back to its shape.")
            LabeledRow("Magnify") {
                Picker(
                    "Magnify",
                    selection: Binding(
                        get: { monitor.magnify },
                        set: { monitor.setMagnify($0, centre: controller.feed.focusCentre) })
                ) {
                    Text("Off").tag(1.0)
                    ForEach(MonitorSettings.magnifyLevels, id: \.self) { level in
                        Text(MonitorSettings.magnifyLabel(level)).tag(level)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .help("Zooms the picture on this Mac around the focus point (⌥⌘9). For real sensor pixels use the camera's own zoom in Camera Tools.")

            SubHeading("Snapshot")
            HStack(spacing: DS.Space.space8) {
                Button("Save Snapshot") { Snapshot.save(controller: controller) }
                    .disabled(!controller.isConnected)
                Toggle("With scopes", isOn: $monitor.options.snapshotScopes)
            }
            .help("Saves the picture as shown, with guides, settings and timecode burned in (⌥⌘S).")

            SubHeading("From the camera")
            HStack(spacing: DS.Space.space6) {
                scopeToggle("Virtual horizon", $monitor.showHorizon)
                    .help("The camera's level as a bar across the middle of the picture (⌥⌘0)")
                scopeToggle("Audio meters", $monitor.showAudioMeters)
            }

            Text("Drawn on this Mac only. Nothing reaches the camera or the recording. ⌥⌘1 to ⌥⌘8 switch the assists and scopes, ⌥⌘0 the virtual horizon.")
                .font(DS.Typography.labelSm)
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { monitor.refreshImportedLUTs() }
    }

    private func scopeToggle(_ title: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title).frame(maxWidth: .infinity)
        }
        .toggleStyle(EdgeChipToggleStyle())
    }
}

struct SubHeading: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased())
            .font(.edgePrint)
            .foregroundStyle(Theme.edgeInk)
            .padding(.top, DS.Space.space4)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A label column and a control, aligned down the inspector.
struct LabeledRow<Control: View>: View {
    let title: String
    @ViewBuilder var control: Control

    init(_ title: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.control = control()
    }

    var body: some View {
        HStack(spacing: DS.Space.space8) {
            Text(title.uppercased())
                .font(.edgePrint)
                .foregroundStyle(Theme.inkSecondary)
                .frame(width: DS.Space.space48 + DS.Space.space6, alignment: .leading)
                .accessibilityLabel(title)
            control
        }
    }
}

struct ReadoutRow: View {
    let title: String
    let value: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased())
                .font(.edgePrint)
                .foregroundStyle(Theme.inkSecondary)
                .accessibilityLabel(title)
            Spacer()
            Text(value ?? "—")
                .font(.edgeValue)
                .foregroundStyle(value == nil ? Theme.inkSecondary : Theme.ink)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Shared with the app menus

/// The LUT choices, shared by the inspector menu and the Monitoring menu.
struct LUTMenuItems: View {
    @ObservedObject var monitor: MonitorSettings

    var body: some View {
        Picker(
            "LUT",
            selection: Binding(get: { monitor.options.lut }, set: { monitor.selectLUT($0) })
        ) {
            Text("None").tag("")
            Text("N-Log → Rec.709 (generated)").tag("nlog709")
            Text("Log3G10 → Rec.709 (generated, for R3D NE)").tag("log3g10709")
            ForEach(CreativeLook.allCases) { look in
                Text("Look: \(look.rawValue)").tag("look:" + look.rawValue)
            }
            ForEach(monitor.importedLUTs, id: \.self) { file in
                Text(MonitorSettings.name(forLUT: "file:" + file)).tag("file:" + file)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        Button("Load .cube LUT…") { monitor.importLUTs() }
        if monitor.options.lut.hasPrefix("file:") {
            Button("Remove \(monitor.lutName)") { monitor.removeSelectedLUT() }
        }
        Button("Show LUT Folder") { monitor.revealLUTFolder() }
    }
}

/// Signal choices; Auto names what it resolved to.
struct SignalPickerItems: View {
    @ObservedObject var monitor: MonitorSettings

    var body: some View {
        ForEach(MonitorSignal.allCases) { signal in
            Text(signal == .auto ? "Auto (\((monitor.cameraTransfer ?? .rec709).label))" : signal.label)
                .tag(signal)
        }
    }
}

/// One frame-guide slot: its ratio, and when on, its colour, shading and position.
private struct GuideSlotEditor: View {
    @Binding var guide: FrameGuideSpec
    let number: Int
    @State private var styling = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space6) {
            LabeledRow("Frame \(number)") {
                HStack(spacing: DS.Space.space6) {
                    Picker("Frame guide \(number)", selection: $guide.ratio) {
                        ForEach(FrameGuide.allCases) { ratio in
                            Text(ratio.label).tag(ratio)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if guide.ratio != .off {
                        Button {
                            styling.toggle()
                        } label: {
                            Image(systemName: styling ? "chevron.up" : "slider.horizontal.3")
                                .frame(width: DS.Space.space20, height: DS.Space.space20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(StripIconButtonStyle())
                        .help("Colour, shading and position of guide \(number)")
                        .accessibilityLabel(styling ? "Hide guide \(number) style" : "Guide \(number) style")
                    }
                }
            }
            if guide.ratio == .custom {
                LabeledRow("Ratio") {
                    TextField("Width to height", value: $guide.customRatio, format: .number.precision(.fractionLength(0...3)))
                        .frame(width: DS.Space.space48 + DS.Space.space16)
                    Text(": 1").foregroundStyle(Theme.inkSecondary)
                }
                .help("Width to height, from 0.2 to 5. 2.76 is Ultra Panavision.")
            }
            if styling, guide.ratio != .off {
                VStack(alignment: .leading, spacing: DS.Space.space6) {
                    LabeledRow("Colour") {
                        Picker("Line colour", selection: $guide.colour) {
                            ForEach(GuideColour.allCases) { colour in
                                Text(colour.rawValue).tag(colour)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    LabeledRow("Line") {
                        Slider(value: $guide.opacity, in: 0.1...1).accessibilityLabel("Line opacity")
                    }
                    LabeledRow("Shade") {
                        Slider(value: $guide.shade, in: 0...1).accessibilityLabel("Shading outside the guide")
                    }
                    LabeledRow("Left–right") {
                        Slider(value: $guide.offsetX, in: -1...1).accessibilityLabel("Horizontal position")
                    }
                    LabeledRow("Up–down") {
                        Slider(value: $guide.offsetY, in: -1...1).accessibilityLabel("Vertical position")
                    }
                    if guide.offsetX != 0 || guide.offsetY != 0 {
                        Button("Centre guide \(number)") {
                            guide.offsetX = 0
                            guide.offsetY = 0
                        }
                    }
                }
                .padding(.leading, DS.Space.space8)
            }
        }
    }
}

extension LiveFeed {
    /// The camera's selected AF point, normalised (top left origin); nil when none is reported.
    var focusCentre: CGPoint? {
        guard let focus, focus.width > 0, focus.height > 0, !focus.boxes.isEmpty else { return nil }
        let box = focus.boxes.indices.contains(focus.selected) ? focus.boxes[focus.selected] : focus.boxes[0]
        return CGPoint(x: CGFloat(box.centerX) / CGFloat(focus.width), y: CGFloat(box.centerY) / CGFloat(focus.height))
    }
}

extension MonitorSettings {
    /// "2×", "1.5×".
    static func magnifyLabel(_ level: Double) -> String { factorLabel(level) }

    static func factorLabel(_ factor: Double) -> String {
        let text = factor.rounded() == factor ? String(Int(factor)) : String(format: "%g", factor)
        return text + "×"
    }

    static func guideLabel(_ guide: FrameGuideSpec) -> String {
        guide.ratio == .custom
            ? String(format: "%g:1", (guide.customRatio * 100).rounded() / 100) : guide.ratio.label
    }
}

/// What stops a take, under the top edge: no card, a full or nearly full card, a low battery, a
/// refused Record, a camera warning. Shown only while a condition holds; each can be dismissed
/// until it changes.
private struct WarningsBar: View {
    @EnvironmentObject private var controller: CameraController
    @State private var dismissed: Set<String> = []

    var body: some View {
        let warnings = controller.onSetWarnings.filter { !dismissed.contains($0.id) }
        if !warnings.isEmpty {
            VStack(spacing: 0) {
                HStack(spacing: DS.Space.space16) {
                    ForEach(warnings) { warning in
                        HStack(spacing: DS.Space.space6) {
                            Image(systemName: warning.symbol).accessibilityHidden(true)
                            Text(warning.text.uppercased()).lineLimit(1).fixedSize()
                            Button {
                                dismissed.insert(warning.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .frame(width: DS.Space.space16, height: DS.Space.space16)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(StripIconButtonStyle())
                            .accessibilityLabel("Dismiss \(warning.text)")
                        }
                        .font(.edgePrint)
                        .foregroundStyle(Theme.warning)
                        .help(warning.detail)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Warning: \(warning.text). \(warning.detail)")
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, DS.Space.space12)
                .frame(height: Theme.bottomStripHeight - DS.Space.space8)
                .frame(maxWidth: .infinity)
                // A colour background reaches into the title-bar safe area by default, which this
                // bar sits just inside; it would paint over the top strip.
                .background(Theme.strip, ignoresSafeAreaEdges: [])
                Seam()
            }
            .onChange(of: warnings.map(\.id)) { _, ids in
                // A dismissed warning that cleared can come back next time.
                dismissed.formIntersection(Set(controller.onSetWarnings.map(\.id)))
                _ = ids
            }
        }
    }
}
