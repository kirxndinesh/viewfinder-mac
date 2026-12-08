import AppKit
import SwiftUI

/// Before a camera is connected. There is no picture yet, so this is where the film itself shows:
/// a strip of developed negative, orange base and sprocket holes, carrying the name and the steps
/// on the camera. Beside it, one panel shows only the next decision for the connection's phase.
struct ConnectView: View {
    var body: some View {
        HStack(spacing: 0) {
            FilmLeader()
                .frame(width: Theme.inspectorWidth)
            ConnectPanel()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.panel)
        }
        .background(Theme.panel)
    }
}

// MARK: - Film leader

private struct FilmLeader: View {
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: DS.Space.space8) {
                    Text(AppInfo.name)
                        .font(.wordmark)
                        .accessibilityAddTraits(.isHeader)
                    Text(AppInfo.tagline)
                        .font(DS.Typography.labelLg)
                }
                .padding(.top, Theme.topStripHeight + DS.Space.space40)

                Spacer(minLength: DS.Space.space32)

                VStack(alignment: .leading, spacing: DS.Space.space16) {
                    Text("For Wi-Fi, on the camera")
                        .font(DS.Typography.titleSm)
                        .accessibilityAddTraits(.isHeader)
                    CameraStep(
                        number: 1,
                        text: "Open the Network menu and choose Connect to computer.")
                    CameraStep(
                        number: 2,
                        text:
                            "Join the camera's own Wi-Fi from this Mac's Wi-Fi menu, or put both on the same network or phone hotspot."
                    )
                    CameraStep(
                        number: 3,
                        text: "The first time, confirm the pairing code on the camera when it matches the one here.")
                }

                Spacer(minLength: DS.Space.space32)

                Text("Built on OpenCine. Works with Nikon Z cameras over Wi-Fi or USB-C.")
                    .font(DS.Typography.labelSm)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, DS.Space.space24)
            }
            .foregroundStyle(Theme.onFilmBase)
            .padding(.leading, DS.Space.space32)
            .padding(.trailing, DS.Space.space24)
            .frame(maxWidth: .infinity, alignment: .leading)

            SprocketEdge()
        }
        .background(Theme.filmBase)
        .contentShape(Rectangle())
        .dragsWindow()
    }
}

private struct CameraStep: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.space12) {
            Text("\(number)")
                .font(DS.Typography.labelMd.monospacedDigit())
                .frame(width: DS.Space.space20, height: DS.Space.space20)
                .overlay(Circle().strokeBorder(Theme.onFilmBase, lineWidth: DS.Radius.borderWidth1))
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - DS.Space.space6 }
            Text(text)
                .font(DS.Typography.bodySm)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The negative's margin: a column of sprocket holes, punched through to the panel behind.
private struct SprocketEdge: View {
    var body: some View {
        GeometryReader { geometry in
            let pitch = DS.Space.space24
            let count = Int(geometry.size.height / pitch)
            VStack(spacing: 0) {
                ForEach(0..<max(count, 0), id: \.self) { _ in
                    DS.Radius.shape(DS.Radius.radiusControlSm)
                        .fill(Theme.panel)
                        .frame(width: DS.Space.space12, height: DS.Space.space16)
                        .frame(height: pitch)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(width: DS.Space.space32)
        .accessibilityHidden(true)
    }
}

// MARK: - Connect panel

private struct ConnectPanel: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.space32) {
                switch controller.phase {
                case .connecting(let message), .reconnecting(let message):
                    WorkingStep(message: message)
                case .pairing(let pin):
                    PairingStep(
                        pin: pin,
                        message: "Check that the camera shows the same code, then confirm on the camera.")
                case .awaitingCameraConfirm(let pin):
                    PairingStep(
                        pin: pin,
                        message:
                            "Pairing accepted. Finish on the camera (OK). \(AppInfo.name) reconnects by itself when the camera is ready."
                    )
                case .idle, .connected, .failed:
                    ChooseCameraStep()
                }
                ConnectionLog()
            }
            .padding(.horizontal, DS.Space.space48)
            .padding(.top, Theme.topStripHeight + DS.Space.space40)
            .padding(.bottom, DS.Space.space32)
            .frame(maxWidth: DS.Space.space96 * 6, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
    }
}

/// The decision: which camera. A camera on the cable first (nothing to type), then the address
/// (most returning Wi-Fi connections are one press of Return), then cameras that advertise
/// themselves on this network.
private struct ChooseCameraStep: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space32) {
            Text("Connect to a camera")
                .font(DS.Typography.headlineLg)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)

            if case .failed(let message) = controller.phase {
                HStack(alignment: .top, spacing: DS.Space.space12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: DS.Space.space8) {
                        Text(message)
                            .font(DS.Typography.bodyMd)
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Try again") { controller.retryConnection() }
                            .controlSize(.regular)
                    }
                }
                .padding(DS.Space.space16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.cell, in: DS.Radius.shape(DS.Radius.radiusContainer))
                .overlay(DS.Radius.shape(DS.Radius.radiusContainer).strokeBorder(Theme.edge))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Connection failed")
            }

            USBCameraSection()

            VStack(alignment: .leading, spacing: DS.Space.space8) {
                Text("Camera address")
                    .font(DS.Typography.labelMd)
                    .foregroundStyle(Theme.inkSecondary)
                HStack(spacing: DS.Space.space8) {
                    TextField("192.168.1.1", text: $controller.manualHost)
                        .textFieldStyle(.roundedBorder)
                        .font(DS.Typography.codeMd)
                        .controlSize(.large)
                        .onSubmit { controller.connect(to: controller.manualHost) }
                        .accessibilityLabel("Camera address")
                    Button("Connect") { controller.connect(to: controller.manualHost) }
                        .buttonStyle(FilmButtonStyle())
                        .keyboardShortcut(.defaultAction)
                        .disabled(controller.isWorking)
                }
                Text("On the camera's own Wi-Fi this is usually 192.168.1.1. On a shared network, the camera shows its address in its Network menu.")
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

            VStack(alignment: .leading, spacing: DS.Space.space12) {
                HStack(spacing: DS.Space.space8) {
                    Text("Cameras on this network")
                        .font(DS.Typography.labelMd)
                        .foregroundStyle(Theme.inkSecondary)
                    Spacer()
                    if controller.isSearching {
                        ProgressView().controlSize(.small)
                    }
                    Button("Search") { controller.searchNetwork() }
                        .disabled(controller.isSearching)
                }
                VStack(spacing: 0) {
                    if controller.discovered.isEmpty {
                        Text(
                            controller.isSearching
                                ? "Listening for cameras…"
                                : "None found yet. Search only listens: it never connects or sends anything."
                        )
                        .font(DS.Typography.bodySm)
                        .foregroundStyle(Theme.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DS.Space.space16)
                    } else {
                        ForEach(Array(controller.discovered.enumerated()), id: \.element.id) { index, camera in
                            if index > 0 { Seam() }
                            HStack(spacing: DS.Space.space12) {
                                Image(systemName: "camera.fill")
                                    .foregroundStyle(Theme.inkSecondary)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: DS.Space.space2) {
                                    Text(camera.name ?? "Nikon camera")
                                        .font(DS.Typography.labelLg)
                                        .foregroundStyle(Theme.ink)
                                    Text(camera.ip)
                                        .font(DS.Typography.codeSm)
                                        .foregroundStyle(Theme.inkSecondary)
                                }
                                Spacer()
                                if let holder = camera.heldByLabel {
                                    Label(holder, systemImage: "exclamationmark.triangle.fill")
                                        .font(DS.Typography.bodySm)
                                        .foregroundStyle(Theme.warning)
                                }
                                Button("Connect") { controller.connect(to: camera.ip) }
                                    .disabled(controller.isWorking)
                            }
                            .padding(.horizontal, DS.Space.space16)
                            .padding(.vertical, DS.Space.space12)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .background(Theme.cell, in: DS.Radius.shape(DS.Radius.radiusContainer))
                .overlay(DS.Radius.shape(DS.Radius.radiusContainer).strokeBorder(Theme.edge))
            }
        }
    }
}

/// Nikon cameras on this Mac's USB ports, and what the camera needs to show up here.
private struct USBCameraSection: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space12) {
            Text("USB-C")
                .font(DS.Typography.labelMd)
                .foregroundStyle(Theme.inkSecondary)
            VStack(spacing: 0) {
                if controller.usbCameras.isEmpty {
                    Text(
                        "No camera plugged in. On the camera, set Network menu → USB to MTP/PTP, then connect it to this Mac with a USB-C data cable."
                    )
                    .font(DS.Typography.bodySm)
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DS.Space.space16)
                } else {
                    ForEach(Array(controller.usbCameras.enumerated()), id: \.element.id) { index, camera in
                        if index > 0 { Seam() }
                        HStack(spacing: DS.Space.space12) {
                            Image(systemName: "cable.connector")
                                .foregroundStyle(Theme.inkSecondary)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: DS.Space.space2) {
                                Text(camera.name)
                                    .font(DS.Typography.labelLg)
                                    .foregroundStyle(Theme.ink)
                                Text(Self.status(camera))
                                    .font(DS.Typography.bodySm)
                                    .foregroundStyle(Theme.inkSecondary)
                            }
                            Spacer()
                            Button("Connect") { controller.connectUSB(camera) }
                                .disabled(controller.isWorking)
                        }
                        .padding(.horizontal, DS.Space.space16)
                        .padding(.vertical, DS.Space.space12)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .background(Theme.cell, in: DS.Radius.shape(DS.Radius.radiusContainer))
            .overlay(DS.Radius.shape(DS.Radius.radiusContainer).strokeBorder(Theme.edge))
            Text(
                "Over the cable the picture arrives sooner and steadier than on Wi-Fi, and recording still works. Set the camera's Setup menu → USB connection priority to Shooting so its own screen stays on. If Photos or Image Capture opens when you plug in, quit it."
            )
            .font(DS.Typography.bodySm)
            .foregroundStyle(Theme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func status(_ camera: USBCameraEntry) -> String {
        if (1...99).contains(camera.cardScanPercent) {
            return "macOS is reading the memory card, \(camera.cardScanPercent)%"
        }
        return camera.sessionReady ? "Ready" : "Plugged in"
    }
}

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
