import AppKit
import OpenCineMedia
import OpenCineNikon
import SwiftUI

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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            TopEdgeStrip()
            Seam()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    FeedView()
                    Seam()
                    ExposureStrip()
                }
                if controller.sidebarVisible {
                    HStack(spacing: 0) {
                        Seam(axis: .vertical)
                        Inspector()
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
                    .accessibilityLabel("Timecode \(timecode)")
            }
            Perforation()
            Text(cameraLine)
                .font(.edgePrint)
                .foregroundStyle(Theme.inkSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: DS.Space.space12)
            StatusReadouts()
            if !controller.sidebarVisible {
                CompactRecordButton()
            }
            SidebarToggle()
        }
        .padding(.leading, Theme.windowButtonsInset)
        .padding(.trailing, DS.Space.space8)
        .frame(height: Theme.topStripHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.strip)
        .overlay(alignment: .bottom) { TallyRule() }
        .contentShape(Rectangle())
        .dragsWindow()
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

/// While the camera records, a red rule runs along each strip where it meets the picture, so the
/// state reads from across the room even with the inspector hidden. It never covers the picture.
private struct TallyRule: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        if controller.isRecording == true {
            Rectangle()
                .fill(Theme.recording)
                .frame(height: Theme.tallyRule)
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
            if controller.properties.warningStatus.isOverheating {
                Label("TEMP", systemImage: "thermometer.high")
                    .font(.edgePrint)
                    .foregroundStyle(Theme.warning)
                    .help("The camera reports a temperature warning.")
                    .accessibilityLabel("Camera temperature warning")
            }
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
            if let battery = controller.properties.batteryPercent {
                Perforation()
                let external = controller.properties.onExternalPower == true
                Label {
                    Text("\(battery)%")
                } icon: {
                    Image(systemName: Self.batterySymbol(battery, external: external))
                }
                .font(.edgePrint)
                .foregroundStyle(battery <= 15 && !external ? Theme.warning : Theme.edgeInk)
                .help(external ? "Battery, on external power" : "Battery")
                .accessibilityLabel("Battery \(battery) percent" + (external ? ", external power" : ""))
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }

    static func batterySymbol(_ percent: Int, external: Bool) -> String {
        if external { return "battery.100percent.bolt" }
        switch percent {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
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
            ZStack(alignment: .topLeading) {
                Theme.picture

                if let image = feed.image, !controller.pictureHidden {
                    // Picture and AF boxes turn together, so the boxes stay on their subjects.
                    ZStack(alignment: .topLeading) {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .interpolation(.medium)
                            .frame(width: upright.width, height: upright.height)
                        AFBoxesOverlay(rect: CGRect(origin: .zero, size: upright))
                    }
                    .frame(width: upright.width, height: upright.height)
                    .rotationEffect(.degrees(Double(turns) * 90))
                    .position(x: fitted.midX, y: fitted.midY)

                    // Guides follow the picture as it appears, so a 9:16 guide fits a vertical shot.
                    GuidesOverlay(rect: fitted, options: monitor.options)
                }

                if controller.pictureHidden {
                    PictureMessage(systemImage: "eye.slash", text: "Picture hidden. Camera control stays live.")
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else if let status = feed.status ?? (feed.image == nil ? "Waiting for picture…" : nil) {
                    PictureMessage(systemImage: nil, text: status)
                        .frame(width: geometry.size.width, height: geometry.size.height)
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
                controller.focus(
                    atNormalized: Self.cameraPoint(
                        onScreen: CGPoint(
                            x: (location.x - fitted.minX) / fitted.width,
                            y: (location.y - fitted.minY) / fitted.height),
                        turns: turns))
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

    var body: some View {
        if let focus = feed.focus, focus.coordinateWidth > 0, focus.coordinateHeight > 0 {
            let sx = rect.width / CGFloat(focus.coordinateWidth)
            let sy = rect.height / CGFloat(focus.coordinateHeight)
            ForEach(Array(focus.boxes.enumerated()), id: \.offset) { index, box in
                let selected = focus.selectedBoxIndex == nil || focus.selectedBoxIndex == index
                let color: Color =
                    focus.focusResult == .focused && selected
                    ? Theme.focusFound : (selected ? Theme.ink : Theme.inkSecondary)
                Rectangle()
                    .strokeBorder(
                        color, lineWidth: selected ? DS.Radius.borderWidth2 : DS.Radius.borderWidth1
                    )
                    .frame(
                        width: max(DS.Space.space8, CGFloat(box.width) * sx),
                        height: max(DS.Space.space8, CGFloat(box.height) * sy)
                    )
                    .position(
                        x: rect.minX + CGFloat(box.centerX) * sx,
                        y: rect.minY + CGFloat(box.centerY) * sy)
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: Exposure strip

/// The bottom edge: exposure as the camera reports it, each value a menu, so exposure stays in
/// reach with the inspector hidden. Active assists are printed at the right end.
private struct ExposureStrip: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var monitor: MonitorSettings

    var body: some View {
        HStack(spacing: DS.Space.space4) {
            StripMenu(
                label: "ISO", spoken: "ISO", value: controller.isoLabel, selected: controller.isoSelection,
                options: controller.isoOptions
            ) { controller.set(.iso, to: $0) }
            Perforation()
            StripMenu(
                label: controller.properties.shutterMode == .speed ? "SHUTTER" : "ANGLE",
                spoken: controller.properties.shutterMode == .speed ? "Shutter speed" : "Shutter angle",
                value: controller.shutterLabel ?? "—", selected: controller.shutterLabel,
                options: controller.shutterOptions
            ) { controller.set(.shutter, to: $0) }
            Perforation()
            StripMenu(
                label: "IRIS", spoken: "Iris", value: controller.properties.fNumber ?? "—",
                selected: controller.properties.fNumber,
                options: controller.apertureOptions
            ) { controller.set(.aperture, to: $0) }
            Perforation()
            StripMenu(
                label: "WB", spoken: "White balance", value: controller.whiteBalanceLabel ?? "—",
                selected: controller.whiteBalanceLabel,
                options: controller.whiteBalancePresets,
                secondaryTitle: "Color Temperature",
                secondaryOptions: WhiteBalanceKelvinPolicy.kelvinOptions
            ) { controller.set(.whiteBalance, to: $0) }
            Perforation()
            StripMenu(
                label: "FOCUS", spoken: "Focus mode", value: controller.properties.focusMode ?? "—",
                selected: controller.properties.focusMode,
                options: controller.focusModeOptions
            ) { controller.setFocusMode($0) }
            Spacer(minLength: DS.Space.space12)
            ViewThatFits(in: .horizontal) {
                AssistTags(tags: assistTags)
                AssistTags(tags: Array(assistTags.prefix(2)))
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .padding(.horizontal, DS.Space.space8)
        .frame(height: Theme.bottomStripHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.strip)
        .overlay(alignment: .top) { TallyRule() }
    }

    private var assistTags: [String] {
        let options = monitor.options
        var tags: [String] = []
        if !options.lut.isEmpty { tags.append("LUT " + monitor.lutName) }
        if options.peaking { tags.append("PEAK") }
        if options.zebra { tags.append("ZEBRA \(Int(options.zebraLevel))") }
        if options.falseColor { tags.append("FALSE COLOR") }
        if options.frameGuide != .off { tags.append(options.frameGuide.label) }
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
                Image(systemName: "chevron.down")
                    .font(DS.Typography.labelSm)
                    .foregroundStyle(hovering ? Theme.ink : Theme.inkSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, DS.Space.space8)
            .frame(height: DS.Space.space32)
            .background(
                DS.Radius.shape(DS.Radius.radiusControl).fill(hovering && !empty ? Theme.cellHover : .clear)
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

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: DS.Space.space16) {
                        header
                        RecordControl()
                    }
                    .inspectorSection()
                    Seam()
                    CameraSection().inspectorSection()
                    Seam()
                    PictureSection().inspectorSection()
                    Seam()
                    MonitoringSection().inspectorSection()
                    Seam()
                    ConnectionLog().inspectorSection()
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
                ReadoutRow(
                    title: "Battery",
                    value: controller.properties.batteryPercent.map {
                        "\($0)%" + (controller.properties.onExternalPower == true ? " · external power" : "")
                    })
                ReadoutRow(title: "Card", value: controller.storageLabel)
                ReadoutRow(title: "Format", value: controller.formatLabel.isEmpty ? nil : controller.formatLabel)
                ReadoutRow(title: "Lens", value: controller.properties.focalLength)
                if let mode = controller.properties.exposureMode {
                    ReadoutRow(title: "Exposure mode", value: mode)
                }
            }
            if controller.properties.warningStatus.isOverheating {
                Label("Camera temperature warning", systemImage: "thermometer.high")
                    .font(DS.Typography.bodyMd)
                    .foregroundStyle(Theme.warning)
            }
            Text("ISO, shutter, iris, white balance and focus are along the bottom of the picture.")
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
                    options: LiveViewStreamPreset.allCases.map { (value: $0, label: $0.rawValue) })
            }
            LabeledRow("Detail") {
                EdgeSegmented(
                    title: "Detail", selection: $controller.qualityBias,
                    options: LiveViewQualityBias.allCases.map { (value: $0, label: $0.settingsLabel) })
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
                        ForEach(MonitorPeakingColor.allCases) { color in
                            Text(color.rawValue).tag(color)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    EdgeSegmented(
                        title: "Sensitivity", selection: $monitor.options.peakingSensitivity,
                        options: MonitorPeakingSense.allCases.map { (value: $0, label: $0.rawValue) })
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
                    ForEach(MonitorFalseColorSelection.allCases, id: \.self) { scale in
                        Text(scale.menuLabel).tag(scale)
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
            LabeledRow("Frame") {
                Picker("Frame guide", selection: $monitor.options.frameGuide) {
                    ForEach(FrameGuide.allCases) { guide in
                        Text(guide.label).tag(guide)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text("Drawn on this Mac only. Nothing reaches the camera or the recording. ⌥⌘1 to ⌥⌘7 switch the assists and scopes.")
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

private struct SubHeading: View {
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
private struct LabeledRow<Control: View>: View {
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

private struct ReadoutRow: View {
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
            ForEach(BuiltInLook.allCases) { look in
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
