import AppKit
import SwiftUI

/// Before a camera is connected: a welcome window, laid out like a Mac app's launcher. The app and
/// the three ways in sit on the left. On the right is one list of every camera Viewfinder can
/// reach, grouped by how: on the cable, used before over Wi-Fi, and found on this network.
struct ConnectView: View {
    @EnvironmentObject private var controller: CameraController
    @State private var sheet: ConnectSheet?

    var body: some View {
        HStack(spacing: 0) {
            WelcomeSide(sheet: $sheet)
                .frame(width: Theme.welcomeWidth)
            Seam(axis: .vertical)
            CameraSide(sheet: $sheet)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { Theme.strip.dragsWindow() }
        }
        .background(Theme.panel)
        .sheet(item: $sheet) { sheet in
            Group {
                switch sheet {
                case .wifi: WiFiSheet()
                case .setup: SetupSheet()
                case .log: LogSheet()
                }
            }
            .environmentObject(controller)
        }
    }
}

private enum ConnectSheet: String, Identifiable {
    case wifi, setup, log
    var id: String { rawValue }
}

/// What a camera on the cable is doing, in words.
private func usbStatus(_ camera: USBCameraEntry) -> String {
    if (1...99).contains(camera.cardScanPercent) {
        return "macOS is reading the memory card, \(camera.cardScanPercent)%"
    }
    return camera.sessionReady ? "Ready" : "Plugged in"
}

// MARK: - Left: the app and the ways in

private struct WelcomeSide: View {
    @EnvironmentObject private var controller: CameraController
    @Binding var sheet: ConnectSheet?

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: Theme.topStripHeight + DS.Space.space24)

            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: DS.Space.space96 + DS.Space.space16, height: DS.Space.space96 + DS.Space.space16)
                .accessibilityHidden(true)
            Text(AppInfo.name)
                .font(.wordmark)
                .foregroundStyle(Theme.ink)
                .padding(.top, DS.Space.space16)
                .accessibilityAddTraits(.isHeader)
            Text("Version \(AppInfo.version)")
                .font(DS.Typography.bodySm)
                .foregroundStyle(Theme.inkSecondary)
                .padding(.top, DS.Space.space4)

            VStack(spacing: DS.Space.space4) {
                WelcomeAction(
                    symbol: "cable.connector", title: "Plug in over USB-C", detail: usbDetail,
                    live: controller.usbCameras.isEmpty ? .waiting : .ready, isCurrent: true
                ) { sheet = .setup }
                WelcomeAction(
                    symbol: "wifi", title: "Connect over Wi-Fi…",
                    detail: "By address, with a pairing code the first time"
                ) { sheet = .wifi }
                WelcomeAction(
                    symbol: "camera", title: "Set up the camera",
                    detail: "The camera's menus for USB-C and Wi-Fi, step by step"
                ) { sheet = .setup }
            }
            .padding(.top, DS.Space.space40)

            Spacer(minLength: DS.Space.space32)

            Text("Works with Nikon Z cameras over Wi-Fi or USB-C.")
                .font(DS.Typography.labelSm)
                .foregroundStyle(Theme.inkSecondary)
                .padding(.bottom, DS.Space.space24)
        }
        .padding(.horizontal, DS.Space.space32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Theme.panel.dragsWindow() }
    }

    private var usbDetail: String {
        guard let camera = controller.usbCameras.first else { return "Connects by itself when plugged in" }
        return "\(camera.name): \(usbStatus(camera))"
    }
}

/// A small light beside something that is happening now.
private enum LiveState {
    case waiting, ready

    var color: Color { self == .ready ? Theme.ready : Theme.filmBase }
}

private struct LiveDot: View {
    let state: LiveState

    var body: some View {
        Circle()
            .fill(state.color)
            .frame(width: DS.Space.space8, height: DS.Space.space8)
            .accessibilityHidden(true)
    }
}

private struct WelcomeAction: View {
    let symbol: String
    let title: String
    let detail: String
    var live: LiveState?
    /// The way in that is already working (USB-C listens all the time), drawn as a raised row.
    var isCurrent = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.space12) {
                Image(systemName: symbol)
                    .font(DS.Typography.titleMd)
                    .foregroundStyle(Theme.edgeInk)
                    .frame(width: DS.Space.space32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DS.Space.space2) {
                    Text(title)
                        .font(DS.Typography.labelLg.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                    HStack(spacing: DS.Space.space6) {
                        if let live { LiveDot(state: live) }
                        Text(detail)
                            .font(DS.Typography.bodySm)
                            .foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(DS.Space.space12)
            .background(background, in: DS.Radius.shape(DS.Radius.radiusContainer))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }

    private var background: Color {
        if hovering { return Theme.cellHover }
        return isCurrent ? Theme.cell : .clear
    }
}

// MARK: - Right: the cameras

private enum CameraChoice: Hashable {
    case usb(String)
    case recent(String)
    case found(String)
}

private struct CameraSide: View {
    @EnvironmentObject private var controller: CameraController
    @Binding var sheet: ConnectSheet?
    @State private var selection: CameraChoice?

    var body: some View {
        switch controller.phase {
        case .connecting(let message), .reconnecting(let message):
            progress { WorkingStep(message: message) }
        case .pairing(let pin):
            progress {
                PairingStep(pin: pin, message: "Check that the camera shows the same code, then confirm on the camera.")
            }
        case .awaitingCameraConfirm(let pin):
            progress {
                PairingStep(
                    pin: pin,
                    message:
                        "Pairing accepted. Finish on the camera (OK). \(AppInfo.name) reconnects by itself when the camera is ready."
                )
            }
        case .idle, .connected, .failed:
            VStack(spacing: 0) {
                if case .failed(let message) = controller.phase {
                    FailureBanner(message: message)
                        .padding(.horizontal, DS.Space.space16)
                        .padding(.top, Theme.topStripHeight + DS.Space.space16)
                }
                cameraList
                Seam()
                bottomBar
            }
            .onAppear { keepSelectionValid() }
            .onChange(of: choices) { keepSelectionValid() }
        }
    }

    private func progress<Step: View>(@ViewBuilder _ step: () -> Step) -> some View {
        ScrollView {
            step()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DS.Space.space48)
                .padding(.top, Theme.topStripHeight + DS.Space.space64)
        }
        .scrollContentBackground(.hidden)
    }

    private var cameraList: some View {
        List(selection: $selection) {
            Section {
                if controller.usbCameras.isEmpty {
                    EmptyRow(text: "None yet. Plug a camera in and it connects by itself.", live: .waiting)
                } else {
                    ForEach(controller.usbCameras) { camera in
                        CameraRow(symbol: "cable.connector", name: camera.name, detail: Text(usbStatus(camera)))
                            .tag(CameraChoice.usb(camera.id))
                    }
                }
            } header: {
                SectionLabel(text: "On the cable")
            }

            Section {
                if controller.recentCameras.isEmpty {
                    EmptyRow(text: "Cameras you connect to over Wi-Fi appear here.")
                } else {
                    ForEach(controller.recentCameras) { camera in
                        CameraRow(
                            symbol: "wifi", name: camera.name, detail: wifiDetail(camera.host),
                            trailing: RecentCameras.whenUsed(camera.lastUsed)
                        )
                        .tag(CameraChoice.recent(camera.host))
                    }
                }
            } header: {
                SectionLabel(text: "Recent")
            }

            Section {
                if controller.discovered.isEmpty {
                    EmptyRow(
                        text: controller.isSearching
                            ? "Listening for cameras…"
                            : "Search listens for cameras that joined this network. It never connects or sends anything.")
                } else {
                    ForEach(controller.discovered) { camera in
                        CameraRow(
                            symbol: "camera", name: camera.name ?? RecentCameras.unnamed,
                            detail: Text(camera.ip).font(DS.Typography.codeSm)
                        )
                        .tag(CameraChoice.found(camera.ip))
                    }
                }
            } header: {
                HStack(spacing: DS.Space.space8) {
                    SectionLabel(text: "On this network")
                    Spacer()
                    if controller.isSearching { ProgressView().controlSize(.small) }
                    Button("Search") { controller.searchNetwork() }
                        .controlSize(.small)
                        .disabled(controller.isSearching)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .padding(.top, controller.phase == .idle ? Theme.topStripHeight + DS.Space.space16 : DS.Space.space8)
        .contextMenu(forSelectionType: CameraChoice.self) { items in
            if let choice = items.first {
                Button("Connect") { connect(choice) }
                    .disabled(controller.isWorking)
                if case .recent(let host) = choice {
                    Divider()
                    if controller.isPaired(host: host) {
                        Button("Forget Pairing") { controller.forgetPairing(host: host) }
                    }
                    Button("Remove from Recent") { controller.removeRecent(host: host) }
                }
            }
        } primaryAction: { items in
            if let choice = items.first { connect(choice) }
        }
        .accessibilityLabel("Cameras")
    }

    private func wifiDetail(_ host: String) -> Text {
        let paired = controller.isPaired(host: host) ? " · paired" : ""
        return Text("Wi-Fi · \(Text(host).font(DS.Typography.codeSm))\(paired)")
    }

    private var bottomBar: some View {
        HStack(spacing: DS.Space.space12) {
            Button("Connection Log") { sheet = .log }
                .buttonStyle(.plain)
                .font(DS.Typography.bodySm)
                .foregroundStyle(Theme.edgeInk)
            Spacer()
            Text("Double-click a camera, or")
                .font(DS.Typography.bodySm)
                .foregroundStyle(Theme.inkSecondary)
            Button("Connect") {
                if let selection { connect(selection) }
            }
                .buttonStyle(FilmButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil || controller.isWorking)
        }
        .padding(.horizontal, DS.Space.space16)
        .padding(.vertical, DS.Space.space12)
    }

    /// Every camera that can be chosen, in list order.
    private var choices: [CameraChoice] {
        controller.usbCameras.map { .usb($0.id) }
            + controller.recentCameras.map { .recent($0.host) }
            + controller.discovered.map { .found($0.ip) }
    }

    /// A camera stays chosen while it is listed; otherwise the first one is (the cable first).
    private func keepSelectionValid() {
        if let selection, choices.contains(selection) { return }
        selection = choices.first
    }

    private func connect(_ choice: CameraChoice) {
        switch choice {
        case .usb(let id):
            if let camera = controller.usbCameras.first(where: { $0.id == id }) { controller.connectUSB(camera) }
        case .recent(let host), .found(let host):
            controller.connect(to: host)
        }
    }
}

private struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(DS.Typography.labelMd)
            .foregroundStyle(Theme.inkSecondary)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct EmptyRow: View {
    let text: String
    var live: LiveState?

    var body: some View {
        HStack(spacing: DS.Space.space8) {
            if let live { LiveDot(state: live) }
            Text(text)
                .font(DS.Typography.bodySm)
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, DS.Space.space6)
        .selectionDisabled()
    }
}

private struct CameraRow: View {
    let symbol: String
    let name: String
    let detail: Text
    var trailing: String?

    var body: some View {
        HStack(spacing: DS.Space.space12) {
            Image(systemName: symbol)
                .foregroundStyle(Theme.inkSecondary)
                .frame(width: DS.Space.space32, height: DS.Space.space32)
                .background(Theme.cell, in: DS.Radius.shape(DS.Radius.radiusControl))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.space2) {
                Text(name)
                    .font(DS.Typography.labelLg.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                detail
                    .font(DS.Typography.bodySm)
                    .foregroundStyle(Theme.inkSecondary)
            }
            Spacer(minLength: DS.Space.space8)
            if let trailing {
                Text(trailing)
                    .font(DS.Typography.bodySm)
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
        .padding(.vertical, DS.Space.space4)
        .accessibilityElement(children: .combine)
    }
}

private struct FailureBanner: View {
    @EnvironmentObject private var controller: CameraController
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.space12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.space8) {
                Text(message)
                    .font(DS.Typography.bodyMd)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { controller.retryConnection() }
                    .controlSize(.regular)
            }
            Spacer(minLength: 0)
        }
        .padding(DS.Space.space16)
        .background(Theme.cell, in: DS.Radius.shape(DS.Radius.radiusContainer))
        .overlay(DS.Radius.shape(DS.Radius.radiusContainer).strokeBorder(Theme.edge))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Connection failed")
    }
}

// MARK: - Sheets

private enum CameraSetup {
    static let usbSteps = [
        "On the camera, set Network menu → USB to MTP/PTP.",
        "Set Setup menu → USB connection priority to Shooting, so the camera's own screen stays on.",
        "Plug it into this Mac with a USB-C data cable. \(AppInfo.name) connects as soon as it's plugged in.",
    ]
    static let usbNote =
        "Over the cable the picture arrives sooner and steadier than on Wi-Fi, and recording still works. If Photos or Image Capture opens when you plug in, quit it."
    static let wifiSteps = [
        "On the camera, open the Network menu and choose Connect to computer.",
        "Join the camera's own Wi-Fi from this Mac's Wi-Fi menu, or put both on the same network or phone hotspot.",
        "The first time, confirm the pairing code on the camera when it matches the one \(AppInfo.name) shows.",
    ]
    static let addressNote =
        "On the camera's own Wi-Fi this is usually 192.168.1.1. On a shared network, the camera shows its address in its Network menu."
}

private struct SetupStep: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.space12) {
            Text("\(number)")
                .font(DS.Typography.labelMd.monospacedDigit())
                .foregroundStyle(Theme.ink)
                .frame(width: DS.Space.space20, height: DS.Space.space20)
                .overlay(Circle().strokeBorder(Theme.strongEdge, lineWidth: DS.Radius.borderWidth1))
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - DS.Space.space6 }
            Text(text)
                .font(DS.Typography.bodyMd)
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SetupSteps: View {
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space12) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                SetupStep(number: index + 1, text: step)
            }
        }
    }
}

private struct SheetTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(DS.Typography.headlineMd)
            .foregroundStyle(Theme.ink)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct WiFiSheet: View {
    @EnvironmentObject private var controller: CameraController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space24) {
            SheetTitle(text: "Connect over Wi-Fi")
            SetupSteps(steps: CameraSetup.wifiSteps)

            VStack(alignment: .leading, spacing: DS.Space.space8) {
                Text("Camera address")
                    .font(DS.Typography.labelMd)
                    .foregroundStyle(Theme.inkSecondary)
                TextField("192.168.1.1", text: $controller.manualHost)
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Typography.codeMd)
                    .controlSize(.large)
                    .onSubmit(connect)
                    .accessibilityLabel("Camera address")
                Text(CameraSetup.addressNote)
                    .font(DS.Typography.bodySm)
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if controller.isPaired {
                    Button {
                        controller.forgetPairing(host: controller.manualHost)
                    } label: {
                        Text("Forget pairing for this address").underline()
                    }
                    .buttonStyle(.plain)
                    .font(DS.Typography.bodySm)
                    .foregroundStyle(Theme.edgeInk)
                }
            }

            HStack(spacing: DS.Space.space8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Connect", action: connect)
                    .buttonStyle(FilmButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(controller.isWorking || controller.manualHost.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(DS.Space.space32)
        .frame(width: DS.Space.space96 * 5)
        .background(Theme.panel)
    }

    private func connect() {
        controller.connect(to: controller.manualHost)
        dismiss()
    }
}

private struct SetupSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space24) {
            SheetTitle(text: "Set up the camera")

            // Side by side, so the sheet fits the smallest window.
            HStack(alignment: .top, spacing: DS.Space.space24) {
                VStack(alignment: .leading, spacing: DS.Space.space12) {
                    SectionLabel(text: "USB-C")
                    SetupSteps(steps: CameraSetup.usbSteps)
                    Text(CameraSetup.usbNote)
                        .font(DS.Typography.bodySm)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Seam(axis: .vertical)

                VStack(alignment: .leading, spacing: DS.Space.space12) {
                    SectionLabel(text: "Wi-Fi")
                    SetupSteps(steps: CameraSetup.wifiSteps)
                    Text(CameraSetup.addressNote)
                        .font(DS.Typography.bodySm)
                        .foregroundStyle(Theme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Space.space32)
        .frame(width: DS.Space.space96 * 8)
        .background(Theme.panel)
    }
}

private struct LogSheet: View {
    @EnvironmentObject private var controller: CameraController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space16) {
            SheetTitle(text: "Connection log")
            ScrollView {
                Text(controller.log.suffix(200).joined(separator: "\n"))
                    .font(DS.Typography.codeSm)
                    .foregroundStyle(Theme.inkSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DS.Space.space8)
            }
            .frame(height: DS.Space.space96 * 4)
            .background(Theme.strip, in: DS.Radius.shape(DS.Radius.radiusControl))
            HStack(spacing: DS.Space.space8) {
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(controller.log.joined(separator: "\n"), forType: .string)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Space.space32)
        .frame(width: DS.Space.space96 * 7)
        .background(Theme.panel)
    }
}

// MARK: - Connecting and pairing

private struct WorkingStep: View {
    @EnvironmentObject private var controller: CameraController
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space24) {
            Text(controller.connectingTitle)
                .font(DS.Typography.headlineLg)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.space12) {
                ProgressView().controlSize(.small)
                Text(message)
                    .font(DS.Typography.bodyLg)
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Cancel") { controller.cancelConnect() }
                .keyboardShortcut(.cancelAction)
        }
    }
}

private struct PairingStep: View {
    @EnvironmentObject private var controller: CameraController
    let pin: String?
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space24) {
            Text("Pair with the camera")
                .font(DS.Typography.headlineLg)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            if let pin {
                Text(pin)
                    .font(.pairingCode)
                    .tracking(DS.Space.space8)
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, DS.Space.space24)
                    .padding(.vertical, DS.Space.space16)
                    .background(Theme.strip, in: DS.Radius.shape(DS.Radius.radiusContainer))
                    .overlay(DS.Radius.shape(DS.Radius.radiusContainer).strokeBorder(Theme.edge))
                    .accessibilityLabel("Pairing code \(pin.map(String.init).joined(separator: " "))")
            }
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.space12) {
                ProgressView().controlSize(.small)
                Text(message)
                    .font(DS.Typography.bodyLg)
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Cancel") { controller.cancelConnect() }
                .keyboardShortcut(.cancelAction)
        }
    }
}

// MARK: - Log (shared with the inspector)

struct ConnectionLog: View {
    @EnvironmentObject private var controller: CameraController
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .trailing, spacing: DS.Space.space8) {
                ScrollView {
                    Text(controller.log.suffix(200).joined(separator: "\n"))
                        .font(DS.Typography.codeSm)
                        .foregroundStyle(Theme.inkSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: DS.Space.space96 * 2)
                .padding(DS.Space.space8)
                .background(Theme.strip, in: DS.Radius.shape(DS.Radius.radiusControl))
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(controller.log.joined(separator: "\n"), forType: .string)
                }
                .controlSize(.small)
            }
            .padding(.top, DS.Space.space8)
        } label: {
            Text("Connection log")
                .font(DS.Typography.labelMd)
                .foregroundStyle(Theme.inkSecondary)
        }
    }
}
