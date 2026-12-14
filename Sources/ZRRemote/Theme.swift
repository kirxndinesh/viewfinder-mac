import SwiftUI

/// The product's name in one place. The bundle keeps `local.zrremote.mac`, so pairing and saved
/// settings survive the rename; Info.plist and build-app.sh carry the same name.
enum AppInfo {
    static let name = "Viewfinder"
    static let tagline = "Live view and remote for the Nikon ZR"
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
}

/// The app's roles, mapped onto the OpenDesigner tokens in DesignTokens.swift (generated from
/// opendesigner/tokens; change a value there with `engine.py set`, never here).
///
/// The world is 35 mm film edge print. On the monitor the film is a print: the edges are black and
/// the edge print reads light, so no hue sits beside the picture. Hue is kept for the picture,
/// for state (tally red, focus green, warning yellow) and for the edge print itself.
enum Theme {
    // Grounds
    static let picture = DS.Colors.surfacePicture
    static let strip = DS.Colors.surfaceSunken
    static let panel = DS.Colors.surfaceBase
    static let cell = DS.Colors.surfaceRaised
    static let cellHover = DS.Colors.bgNeutralSubtle
    static let cellPressed = DS.Colors.bgNeutralSubtlePressed
    static let overlay = DS.Colors.surfaceOverlay
    static let scrim = DS.Colors.overlayScrim

    // Lines
    static let seam = DS.Colors.borderSeparator
    static let edge = DS.Colors.borderSubtle
    static let strongEdge = DS.Colors.borderStrong

    // Ink
    static let ink = DS.Colors.textPrimary
    static let inkSecondary = DS.Colors.textSecondary
    static let inkDisabled = DS.Colors.textDisabled
    /// Edge print: the small light numerals along a film's margin.
    static let edgeInk = DS.Colors.textAccent

    // The film itself (connect screen and icon only, never beside the picture)
    static let filmBase = DS.Colors.bgBrand
    static let onFilmBase = DS.Colors.textOnBrand

    // State
    static let recording = DS.Colors.bgRecording
    static let onRecording = DS.Colors.textOnDanger
    static let focusFound = DS.Colors.borderFocusConfirmed
    static let warning = DS.Colors.textWarning
    /// A camera that is ready: on the cable with its session open.
    static let ready = DS.Colors.textSuccess
    static let danger = DS.Colors.textDanger
    static let accent = DS.Colors.bgAccentBold

    // Metrics
    /// The top edge strip matches the title bar, so the window's buttons sit centred in it.
    static let topStripHeight: CGFloat = DS.Space.space24 + DS.Space.space4
    static let bottomStripHeight: CGFloat = DS.Space.space40
    /// Room for the close, minimise and zoom buttons at the top left of a window with no title bar.
    static let windowButtonsInset: CGFloat = DS.Space.space80
    static let inspectorWidth: CGFloat = DS.Space.space96 * 3 + DS.Space.space32
    /// The welcome window's left side: the app, and the three ways in.
    static let welcomeWidth: CGFloat = DS.Space.space96 * 4 + DS.Space.space32
    static let hairline: CGFloat = DS.Radius.borderWidth1
    /// The red rule along the strips' picture edges while the camera records.
    static let tallyRule: CGFloat = DS.Radius.borderWidth4
}

extension Font {
    /// Edge print: small, condensed, figures in fixed cells so values change without moving.
    static let edgePrint = DS.Typography.labelMd.width(.condensed)
    /// A value read across the room: timecode, exposure.
    static let edgeValue = DS.Typography.headlineSm.width(.condensed)
    static let timecode = Font.system(.title3, design: .monospaced, weight: .medium)
    static let pairingCode = Font.system(.largeTitle, design: .monospaced, weight: .semibold)
    static let wordmark = Font.system(.largeTitle, design: .default, weight: .bold)
}

/// A one-point seam between panels: the system's divider, drawn in the token colour. With Increase
/// Contrast on it takes the strong edge, so the panels stay apart.
struct Seam: View {
    var axis: Axis = .horizontal
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle()
            .fill(contrast == .increased ? Theme.strongEdge : Theme.seam)
            .frame(
                width: axis == .vertical ? Theme.hairline : nil,
                height: axis == .horizontal ? Theme.hairline : nil)
    }
}

/// A sprocket hole: the separator between groups in an edge strip.
struct Perforation: View {
    var color: Color = Theme.edge
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        DS.Radius.shape(DS.Radius.radiusDetail)
            .fill(contrast == .increased ? Theme.strongEdge : color)
            .frame(width: DS.Space.space8, height: DS.Space.space6)
            .accessibilityHidden(true)
    }
}

/// Section heading in the inspector: sentence case, as macOS inspectors set them.
struct SectionHeading: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(DS.Typography.titleSm)
            .foregroundStyle(Theme.ink)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Controls in the edge-print voice
//
// The system's controls take the Mac's accent colour (blue by default), which is neither the
// film nor a state, and sits right beside the picture. These keep the native behaviour (buttons,
// keyboard focus, VoiceOver roles) and draw selection as a raised cell lettered in edge ink.

/// A pressable cell: raised and lettered in edge ink when selected, neutral otherwise.
struct EdgeCellStyle: ButtonStyle {
    var selected: Bool
    var bordered = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = DS.Radius.shape(DS.Radius.radiusDetail)
        configuration.label
            .foregroundStyle(selected ? Theme.edgeInk : Theme.inkSecondary)
            .background(
                shape.fill(
                    selected
                        ? Theme.cell
                        : (configuration.isPressed ? Theme.cellPressed : (hovering ? Theme.cellHover : .clear)))
            )
            .overlay {
                if bordered {
                    shape.strokeBorder(selected ? Theme.strongEdge : Theme.edge, lineWidth: Theme.hairline)
                }
            }
            .onHover { hovering = $0 }
    }
}

/// One choice out of a few, in place of a segmented control.
struct EdgeSegmented<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]

    var body: some View {
        HStack(spacing: DS.Space.space2) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let selected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.label)
                        .font(DS.Typography.labelMd.weight(selected ? .semibold : .regular))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: DS.Space.space20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(EdgeCellStyle(selected: selected))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(DS.Space.space2)
        .background(Theme.strip, in: DS.Radius.shape(DS.Radius.radiusControlSm))
        .overlay(DS.Radius.shape(DS.Radius.radiusControlSm).strokeBorder(Theme.edge, lineWidth: Theme.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// A checkbox: an edge-ink box with a dark tick when on.
struct EdgeCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: DS.Space.space8) {
                let box = DS.Radius.shape(DS.Radius.radiusDetail)
                ZStack {
                    box.fill(configuration.isOn ? Theme.edgeInk : Theme.strip)
                    box.strokeBorder(configuration.isOn ? Theme.edgeInk : Theme.strongEdge, lineWidth: Theme.hairline)
                    if configuration.isOn {
                        Image(systemName: "checkmark")
                            .font(DS.Typography.labelSm.weight(.heavy))
                            .foregroundStyle(Theme.strip)
                    }
                }
                .frame(width: DS.Space.space16, height: DS.Space.space16)
                configuration.label
                    .foregroundStyle(Theme.ink)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// An on/off chip, for a row of tools that each switch on and off (scopes, guides).
struct EdgeChipToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
                .font(DS.Typography.labelMd.weight(configuration.isOn ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .frame(height: DS.Space.space24)
                .contentShape(Rectangle())
        }
        .buttonStyle(EdgeCellStyle(selected: configuration.isOn, bordered: true))
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// The connect screen's primary action, in the film base. Only the connect screen uses it.
struct FilmButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.Typography.labelLg.weight(.semibold))
            .foregroundStyle(Theme.onFilmBase)
            .padding(.horizontal, DS.Space.space16)
            .frame(minHeight: Theme.topStripHeight)
            .background(
                DS.Radius.shape(DS.Radius.radiusControlSm)
                    .fill(Theme.filmBase)
                    .opacity(configuration.isPressed ? 0.85 : 1)
            )
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(Rectangle())
    }
}

/// Motion that steps aside when Reduce Motion is on.
struct MotionPreference {
    let reduce: Bool

    var spatial: Animation? { reduce ? nil : DS.Motion.springSpatialDefault }
    var fade: Animation? { reduce ? nil : .easeOut(duration: DS.Motion.durationShort) }
}

extension View {
    /// Lets the window be dragged by this view where macOS supports it (the window has no title bar).
    @ViewBuilder
    func dragsWindow() -> some View {
        if #available(macOS 15.0, *) {
            self.gesture(WindowDragGesture())
        } else {
            self
        }
    }
}
