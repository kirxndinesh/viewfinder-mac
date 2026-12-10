import SwiftUI
import ViewfinderNikon

// Inspector sections for the camera settings beyond the exposure strip, and the camera's own
// horizon and audio meters drawn over the picture. Values are always the camera's reported ones;
// a control the camera hasn't reported stays disabled rather than guessing.

// MARK: - Building blocks

/// An inspector section whose contents fold away under its heading. Each remembers its state.
struct CollapsibleSection<Content: View>: View {
    let title: String
    @AppStorage private var expanded: Bool
    @ViewBuilder var content: Content

    init(_ title: String, key: String, @ViewBuilder content: () -> Content) {
        self.title = title
        _expanded = AppStorage(wrappedValue: true, "inspector.\(key).expanded")
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space12) {
            Button {
                expanded.toggle()
            } label: {
                HStack {
                    SectionHeading(title)
                    Spacer()
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(DS.Typography.labelSm)
                        .foregroundStyle(Theme.inkSecondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityAddTraits(.isHeader)
            .help(expanded ? "Hide \(title.lowercased())" : "Show \(title.lowercased())")
            if expanded {
                content
            }
        }
    }
}

/// A labelled menu of the camera's choices, with the current one checked.
struct InspectorMenu: View {
    let title: String
    /// Written out for VoiceOver and the tooltip, when the row's label is abbreviated.
    var spoken: String? = nil
    let value: String?
    let options: [String]
    let onSelect: (String) -> Void

    var body: some View {
        LabeledRow(title) {
            Menu {
                ForEach(options, id: \.self) { option in
                    Button {
                        onSelect(option)
                    } label: {
                        if option == value {
                            Label(option, systemImage: "checkmark")
                        } else {
                            Text(option)
                        }
                    }
                }
            } label: {
                Text(value ?? "—")
            }
            .menuStyle(.button)
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(options.isEmpty || value == nil)
            .accessibilityLabel("\(spoken ?? title), \(value ?? "not reported")")
            .help(value == nil ? "The camera hasn't reported this yet." : "Change \((spoken ?? title).lowercased())")
        }
    }
}

/// A short explanatory line under a control.
struct InspectorNote: View {
    let text: String
    var tone: Color = Theme.inkSecondary

    init(_ text: String, tone: Color = Theme.inkSecondary) {
        self.text = text
        self.tone = tone
    }

    var body: some View {
        Text(text)
            .font(DS.Typography.labelSm)
            .foregroundStyle(tone)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Binds a camera on/off label ("ON"/"OFF") to a toggle that sends the change.
private func onOff(_ value: Bool?, set: @escaping (Bool) -> Void) -> Binding<Bool> {
    Binding(get: { value == true }, set: set)
}

// MARK: - Recording

struct RecordingSection: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        CollapsibleSection("Recording", key: "recording") {
            let recording = controller.isRecording == true
            let size = controller.readings.screenSize
            let noFormats = controller.recordingFormats.listed.isEmpty
            formatRow("Frame size", value: size?.resolutionLabel, help: "Change the frame size. The rate stays where the new size offers it.") {
                FrameSizeMenuItems()
            }
            .disabled(recording || noFormats || size == nil)
            formatRow("Frame rate", value: controller.frameRateLabel, help: "Change the frame rate. Every rate the camera lists for its codec, by frame size.") {
                FrameRateMenuItems()
            }
            .disabled(recording || noFormats || size == nil)

            LabeledRow("Codec") {
                Menu {
                    ForEach(controller.codecFamilies, id: \.label) { family in
                        if family.depths.count > 1 {
                            Menu(family.label) {
                                ForEach(family.depths, id: \.raw) { mode in
                                    codecButton(mode, title: mode.bitDepthLabel)
                                }
                            }
                        } else if let mode = family.depths.first {
                            codecButton(mode, title: family.label)
                        }
                    }
                } label: {
                    Text(controller.readings.fileType?.label ?? "—")
                }
                .menuStyle(.button)
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(!controller.hasCodecChoices || recording)
                .accessibilityLabel("Codec, \(controller.readings.fileType?.label ?? "not reported")")
                .help("Change the recording codec and bit depth")
            }

            if let fixed = controller.fixedTone {
                ReadoutRow(title: "Tone", value: "\(fixed.label), set by the codec")
            } else if !controller.toneChoices.isEmpty {
                LabeledRow("Tone") {
                    EdgeSegmented(
                        title: "Tone",
                        selection: Binding(
                            get: { controller.currentTone },
                            set: { if let tone = $0 { controller.setTone(tone) } }),
                        options: controller.toneChoices.map { (value: Optional($0), label: $0.label) })
                }
                .disabled(recording)
            }

            if recording {
                InspectorNote("Format, codec and tone can't change while the camera records.")
            } else {
                InspectorNote("Only the combinations the camera lists are offered.")
            }
        }
    }

    private func formatRow<Items: View>(
        _ title: String, value: String?, help: String, @ViewBuilder items: () -> Items
    ) -> some View {
        LabeledRow(title) {
            Menu(content: items) {
                Text(value ?? "—")
            }
            .menuStyle(.button)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("\(title), \(value ?? "not reported")")
            .help(value == nil ? "The camera hasn't reported this yet." : help)
        }
    }

    private func codecButton(_ mode: CodecChoice, title: String) -> some View {
        Button {
            controller.setCodec(raw: mode.raw)
        } label: {
            if mode.raw == controller.rawFileType {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

// MARK: - Exposure

struct ExposureSettingsSection: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        CollapsibleSection("Exposure", key: "exposure") {
            let properties = controller.readings
            LabeledRow("Shutter") {
                EdgeSegmented(
                    title: "Shutter in",
                    selection: Binding(
                        get: { properties.shutterMode },
                        set: { if let mode = $0 { controller.setShutterMode(mode) } }),
                    options: [
                        (value: Optional(NikonShutterMode.angle), label: "Angle"),
                        (value: Optional(NikonShutterMode.speed), label: "Speed"),
                    ])
            }
            .disabled(properties.shutterMode == nil)
            .help("Shows and sets the shutter as an angle or as a speed")

            Toggle(
                "Lock shutter",
                isOn: Binding(get: { properties.shutterLocked == true }, set: controller.setShutterLocked)
            )
            .disabled(properties.shutterLocked == nil)
            .help("Locks the shutter on the camera so its dials can't change it")

            Toggle(
                "Auto ISO",
                isOn: Binding(get: { properties.isoAuto == true }, set: controller.setAutoISO)
            )
            .disabled(properties.isoAuto == nil)
            .help("The camera's movie Auto ISO. Choosing an ISO in the strip turns it off.")

            if let meter = controller.exposureMeterStops {
                ReadoutRow(title: "Meter", value: Self.meterLabel(meter))
            }

            WhiteBalanceTuneControl()
        }
    }

    static func meterLabel(_ stops: Double) -> String {
        if abs(stops) < 0.05 { return "0.0 EV" }
        return String(format: "%+.1f EV", stops)
    }
}

/// The white-balance fine-tune for the mode the camera is in, one cell at a time on each axis.
private struct WhiteBalanceTuneControl: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        let tune = controller.whiteBalanceTune
        let enabled = controller.whiteBalanceTunable && tune != nil
        VStack(alignment: .leading, spacing: DS.Space.space8) {
            SubHeading("White balance fine-tune")
            axisRow(
                "A–B", spoken: "Amber–blue", lower: "B", upper: "A",
                unit: TuneGrid.amberBlueStep, value: tune?.amberBlue, enabled: enabled
            ) { step in
                guard let tune else { return }
                controller.setWhiteBalanceTune(
                    amberBlue: tune.amberBlue + step, greenMagenta: tune.greenMagenta)
            }
            axisRow(
                "G–M", spoken: "Green–magenta", lower: "G", upper: "M",
                unit: TuneGrid.greenMagentaStep, value: tune?.greenMagenta,
                enabled: enabled
            ) { step in
                guard let tune else { return }
                controller.setWhiteBalanceTune(
                    amberBlue: tune.amberBlue, greenMagenta: tune.greenMagenta + step)
            }
            HStack {
                Text(
                    tune.map {
                        NikonWhiteBalance.tuneLabel(amberBlue: $0.amberBlue, greenMagenta: $0.greenMagenta)
                    } ?? "—"
                )
                .font(DS.Typography.bodySm.monospacedDigit())
                .foregroundStyle(Theme.ink)
                Spacer()
                Button("Reset") { controller.setWhiteBalanceTune(amberBlue: 0, greenMagenta: 0) }
                    .disabled(!enabled || (tune?.amberBlue == 0 && tune?.greenMagenta == 0))
            }
            if !controller.whiteBalanceTunable, let mode = controller.readings.whiteBalance {
                InspectorNote("\(mode) white balance has no fine-tune on the camera.")
            }
        }
    }

    private func axisRow(
        _ title: String, spoken: String, lower: String, upper: String, unit: Double, value: Int?,
        enabled: Bool, step: @escaping (Int) -> Void
    ) -> some View {
        let range = TuneGrid.cells
        // In the camera's own units, as its menu and the readout below show them: "B0.5", "G0.25".
        let shown = value.map { cells -> String in
            guard cells != 0 else { return "0" }
            let amount = (Double(abs(cells)) * unit).formatted(.number.precision(.fractionLength(0...2)))
            return (cells < 0 ? lower : upper) + amount
        }
        return LabeledRow(title) {
            HStack(spacing: DS.Space.space4) {
                Button(lower) { step(-1) }
                    .disabled(!enabled || (value ?? 0) <= range.lowerBound)
                    .accessibilityLabel("Toward \(lower == "B" ? "blue" : "green")")
                Text(shown ?? "—")
                    .font(DS.Typography.bodySm.monospacedDigit())
                    .foregroundStyle(Theme.ink)
                    .frame(minWidth: DS.Space.space40)
                    .accessibilityLabel("\(spoken) \(shown ?? "not reported")")
                Button(upper) { step(1) }
                    .disabled(!enabled || (value ?? 0) >= range.upperBound)
                    .accessibilityLabel("Toward \(upper == "A" ? "amber" : "magenta")")
                Spacer()
            }
        }
    }
}

// MARK: - Focus

struct FocusSection: View {
    @EnvironmentObject private var controller: CameraController
    @AppStorage("focusStep") private var step: FocusStep = .medium

    var body: some View {
        CollapsibleSection("Focus", key: "focus") {
            let properties = controller.readings
            InspectorMenu(
                title: "Area", spoken: "AF area", value: properties.afArea,
                options: controller.focusAreaOptions, onSelect: controller.setFocusArea)
            InspectorMenu(
                title: "Subject", spoken: "Subject detection", value: properties.subjectDetection,
                options: controller.focusSubjectOptions, onSelect: controller.setFocusSubject)

            SubHeading("Drive focus")
            let drivable = controller.manualFocusEligibility == .drivable
            HStack(spacing: DS.Space.space4) {
                driveButton("arrow.left.to.line", "Focus to closest", near: true, pulses: FocusStep.toEnd)
                driveButton("arrow.left", "Focus nearer", near: true, pulses: step.pulses)
                driveButton("arrow.right", "Focus farther", near: false, pulses: step.pulses)
                driveButton("arrow.right.to.line", "Focus to infinity", near: false, pulses: FocusStep.toEnd)
            }
            .disabled(!drivable)
            LabeledRow("Step") {
                EdgeSegmented(
                    title: "Focus step", selection: $step,
                    options: FocusStep.allCases.map { (value: $0, label: $0.rawValue) })
            }
            .disabled(!drivable)
            switch controller.manualFocusEligibility {
            case .unavailable:
                InspectorNote(
                    properties.focusMode == nil
                        ? "Waiting for the camera's focus mode." : "In MF the lens's focus ring owns focus.")
            case .blockedByContinuousAF:
                InspectorNote("In AF-F the camera keeps refocusing. Switch to AF-S or AF-C to drive focus from here.")
            case .drivable:
                InspectorNote("How far a step moves depends on the lens.")
            }

            VStack(alignment: .leading, spacing: DS.Space.space6) {
                HStack(spacing: DS.Space.space6) {
                    Button("Autofocus") { controller.send(.autofocus) }
                        .help("Focuses once at the current AF point")
                    Button("Cancel AF") { controller.send(.cancelAutofocus) }
                        .help("Stops an autofocus the camera is running")
                }
                HStack(spacing: DS.Space.space6) {
                    if controller.offers(.startTracking) {
                        Button("Start tracking") { controller.run(tool: .startTracking) }
                            .help("Starts subject tracking at the AF point. Parameters unverified")
                    }
                    Button("End tracking") { controller.send(.endTracking) }
                        .disabled(!controller.isTrackingSubject)
                        .help("Releases the subject the camera is tracking")
                }
            }
            .controlSize(.small)
            .disabled(properties.focusMode == nil)
        }
    }

    private func driveButton(_ symbol: String, _ label: String, near: Bool, pulses: UInt32) -> some View {
        Button {
            controller.send(.drive(towardNear: near, pulses: pulses))
        } label: {
            Image(systemName: symbol)
                .frame(maxWidth: .infinity)
        }
        .accessibilityLabel(label)
        .help(label)
    }
}

// MARK: - Audio

struct AudioSection: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        CollapsibleSection("Audio", key: "audio") {
            let properties = controller.readings
            CameraAudioMeters()
            LabeledRow("Input") {
                EdgeSegmented(
                    title: "Audio input",
                    selection: Binding(
                        get: { properties.audioInput },
                        set: { if let label = $0 { controller.setAudioInput(label) } }),
                    options: [
                        (value: Optional("Microphone"), label: "Mic"),
                        (value: Optional("Line"), label: "Line"),
                    ])
            }
            .disabled(properties.audioInput == nil)
            InspectorMenu(
                title: "Level", spoken: "Microphone sensitivity", value: properties.audioSensitivity,
                options: controller.audioSensitivityOptions, onSelect: controller.setAudioSensitivity)
            Toggle("Wind filter", isOn: onOff(properties.windFilter, set: controller.setWindFilter))
                .disabled(properties.windFilter == nil)
            Toggle("Attenuator", isOn: onOff(properties.attenuator, set: controller.setAttenuator))
                .disabled(properties.attenuator == nil)
            Toggle("32-bit float", isOn: onOff(properties.float32Audio, set: controller.setAudio32BitFloat))
                .disabled(properties.float32Audio == nil)
                .help("Records audio as 32-bit float, so loud sound doesn't clip")
        }
    }
}

/// The camera's own meters. A separate view so only it follows the live feed.
private struct CameraAudioMeters: View {
    @EnvironmentObject private var feed: LiveFeed

    var body: some View {
        if let sound = feed.sound {
            AudioMetersView(sound: sound)
        } else {
            InspectorNote("Audio levels appear with the live picture.")
        }
    }
}

/// Left and right levels as the camera's segmented meter shows them, with the peak held.
struct AudioMetersView: View {
    let sound: NikonAudioLevels

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space4) {
            row("L", current: sound.left, peak: sound.peakLeft)
            row("R", current: sound.right, peak: sound.peakRight)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Audio level")
        .accessibilityValue(
            "left \(sound.left), right \(sound.right) of \(NikonAudioLevels.fullScale)")
    }

    private func row(_ channel: String, current: Int, peak: Int) -> some View {
        let segments = NikonAudioLevels.fullScale
        return HStack(spacing: DS.Space.space6) {
            Text(channel)
                .font(.edgePrint)
                .foregroundStyle(Theme.inkSecondary)
            HStack(spacing: DS.Space.space2) {
                ForEach(1...segments, id: \.self) { index in
                    // The last two segments are the camera's near-clipping zone: drawn in warning.
                    let hot = index > segments - 2
                    let lit = index <= current
                    DS.Radius.shape(DS.Radius.radiusDetail)
                        .fill(lit ? (hot ? Theme.warning : Theme.ink) : Theme.edge)
                        .overlay(
                            DS.Radius.shape(DS.Radius.radiusDetail)
                                .strokeBorder(index == peak && !lit ? Theme.ink : .clear, lineWidth: Theme.hairline))
                        .frame(width: DS.Space.space8, height: DS.Space.space6)
                }
            }
        }
    }
}

// MARK: - Stabilisation

struct StabilisationSection: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        CollapsibleSection("Stabilisation", key: "stabilisation") {
            let properties = controller.readings
            LabeledRow("VR") {
                EdgeSegmented(
                    title: "Vibration reduction",
                    selection: Binding(
                        get: { properties.vibrationReduction },
                        set: { if let label = $0 { controller.setVibrationReduction(label) } }),
                    options: controller.vibrationReductionOptions.map {
                        (value: Optional($0), label: $0.capitalized)
                    })
            }
            .disabled(properties.vibrationReduction == nil)
            Toggle("Electronic VR", isOn: onOff(properties.electronicVR, set: controller.setElectronicVR))
                .disabled(properties.electronicVR == nil)
                .help("Steadies the picture by cropping in slightly")
        }
    }
}

// MARK: - Over the picture

/// The camera's virtual horizon: a line that turns with the body's roll, between fixed level
/// marks. It lies on the marks, in focus green, when the camera is level.
struct HorizonOverlay: View {
    /// Roll in degrees, signed about level.
    let roll: Double
    let rect: CGRect

    var body: some View {
        let level = abs(roll) < 0.5
        let length = rect.width * 0.4
        let color = level ? Theme.focusFound : Theme.ink
        ZStack {
            HStack(spacing: length) {
                mark
                mark
            }
            // A dark underlay keeps the line readable over a bright picture.
            ZStack {
                Capsule()
                    .fill(Theme.scrim)
                    .frame(width: length + DS.Space.space2 * 2, height: Theme.tallyRule / 2 + DS.Space.space2 * 2)
                Capsule()
                    .fill(color)
                    .frame(width: length, height: Theme.tallyRule / 2)
            }
            .rotationEffect(.degrees(roll))
            Text(String(format: "%.1f°", roll))
                .font(.edgePrint.monospacedDigit())
                .foregroundStyle(color)
                .padding(.horizontal, DS.Space.space4)
                .background(Theme.scrim, in: DS.Radius.shape(DS.Radius.radiusDetail))
                .offset(y: DS.Space.space24)
        }
        .position(x: rect.midX, y: rect.midY)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(level ? "Camera level" : String(format: "Camera tilted %.1f degrees", roll))
    }

    private var mark: some View {
        Rectangle()
            .fill(Theme.inkSecondary)
            .frame(width: DS.Space.space16, height: Theme.hairline * 2)
    }
}

/// The camera's audio meters in a corner of the picture, while they're turned on.
struct AudioMetersOverlay: View {
    @EnvironmentObject private var feed: LiveFeed

    var body: some View {
        if let sound = feed.sound {
            AudioMetersView(sound: sound)
                .padding(DS.Space.space8)
                .background(Theme.scrim, in: DS.Radius.shape(DS.Radius.radiusControl))
                .padding(DS.Space.space12)
                .allowsHitTesting(false)
        }
    }
}

/// The fine-tune grid: 13 cells a side about the centre, 0.5 per cell on A–B and 0.25 on G–M
/// (docs/protocol-notes.md, fine-tune grid).
private enum TuneGrid {
    static let cells = -6...6
    static let amberBlueStep = 0.5
    static let greenMagentaStep = 0.25
}
