import AppKit
import SwiftUI

@main
struct ZRRemoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var controller = CameraController.shared
    @ObservedObject private var monitor = CameraController.shared.monitor

    var body: some Scene {
        WindowGroup(AppInfo.name, id: MainWindowGuard.id) {
            ContentView()
                .environmentObject(controller)
                .environmentObject(controller.feed)
                .environmentObject(controller.monitor)
                .environmentObject(controller.pictures.scopes)
                .environmentObject(controller.photo)
                .environmentObject(controller.layout)
                .frame(minWidth: 980, minHeight: 620)
        }
        // The picture runs edge to edge; the top edge strip takes the title bar's place.
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .sidebar) {
                Button(controller.sidebarVisible ? "Hide Inspector" : "Show Inspector") {
                    controller.toggleSidebar()
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                TilePagesToggle(layout: controller.layout)
                Divider()
                OpenLayoutButton()
                LayoutsMenu(layout: controller.layout, controller: controller)
            }
            CommandMenu("Monitoring") {
                Menu("LUT") { LUTMenuItems(monitor: monitor) }
                Button(monitor.options.lut.isEmpty ? "Turn LUT On" : "Turn LUT Off") { monitor.toggleLUT() }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                Divider()
                Toggle("Focus Peaking", isOn: $monitor.options.peaking)
                    .keyboardShortcut("1", modifiers: [.command, .option])
                Toggle("Zebras", isOn: $monitor.options.zebra)
                    .keyboardShortcut("2", modifiers: [.command, .option])
                Toggle("False Color", isOn: $monitor.options.falseColor)
                    .keyboardShortcut("3", modifiers: [.command, .option])
                Divider()
                Toggle("Histogram", isOn: $monitor.options.histogram)
                    .keyboardShortcut("4", modifiers: [.command, .option])
                Toggle("Waveform", isOn: $monitor.options.waveform)
                    .keyboardShortcut("5", modifiers: [.command, .option])
                Toggle("RGB Parade", isOn: $monitor.options.parade)
                    .keyboardShortcut("6", modifiers: [.command, .option])
                Toggle("Vectorscope", isOn: $monitor.options.vectorscope)
                    .keyboardShortcut("7", modifiers: [.command, .option])
                Toggle("Broadcast Safe", isOn: $monitor.options.broadcastSafe)
                    .keyboardShortcut("8", modifiers: [.command, .option])
                Toggle("Virtual Horizon", isOn: $monitor.showHorizon)
                    .keyboardShortcut("0", modifiers: [.command, .option])
                Divider()
                Picker("Magnify", selection: Binding(
                    get: { monitor.magnify },
                    set: { monitor.setMagnify($0, centre: controller.feed.focusCentre) })
                ) {
                    Text("Off").tag(1.0)
                    ForEach(MonitorSettings.magnifyLevels, id: \.self) { level in
                        Text(MonitorSettings.magnifyLabel(level)).tag(level)
                    }
                }
                Button(monitor.magnify > 1 ? "Turn Magnify Off" : "Magnify Focus Point") {
                    monitor.toggleMagnify(centre: controller.feed.focusCentre)
                }
                .keyboardShortcut("9", modifiers: [.command, .option])
                Toggle("Flip Horizontal", isOn: $monitor.options.flipHorizontal)
                Toggle("Flip Vertical", isOn: $monitor.options.flipVertical)
                Picker("De-squeeze", selection: $monitor.options.desqueeze) {
                    ForEach(MonitorOptions.desqueezeFactors, id: \.self) { factor in
                        Text(factor <= 1 ? "Off" : MonitorSettings.factorLabel(factor)).tag(factor)
                    }
                }
                Divider()
                Toggle("Thirds Grid", isOn: $monitor.options.grid)
                Toggle("Center Mark", isOn: $monitor.options.centerMark)
                Picker("Frame Guide", selection: $monitor.options.frameGuide) {
                    ForEach(FrameGuide.allCases) { guide in
                        Text(guide.label).tag(guide)
                    }
                }
                Picker("Signal", selection: $monitor.options.signal) {
                    SignalPickerItems(monitor: monitor)
                }
                Divider()
                Button("Save Snapshot") { Snapshot.save(controller: controller) }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                    .disabled(!controller.isConnected)
            }
            CommandMenu("Camera") {
                OpenCameraMenuButton()
                OpenCardsButton()
                OpenCalculatorsButton()
                Divider()
                Button(controller.isRecording == true ? "Stop Recording" : "Start Recording") {
                    controller.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(!controller.isConnected || controller.recordPending)
                Toggle("Lock Settings", isOn: $controller.controlsLocked)
                    .keyboardShortcut("k", modifiers: [.command, .control])

                Button(controller.photo.running == .time ? "Close Shutter" : "Release Shutter") {
                    controller.photo.releaseOnce()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!controller.isConnected || controller.readings.isVideoMode != false)
                Button(controller.readings.isVideoMode == false ? "Switch to Video" : "Switch to Photo") {
                    controller.photo.setPhotoMode(controller.readings.isVideoMode != false)
                }
                .disabled(!controller.isConnected || controller.isRecording == true || controller.readings.isVideoMode == nil)

                Toggle("Hide Picture (keep control)", isOn: $controller.pictureHidden)
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                    .disabled(!controller.isConnected)

                Button("Rotate Picture Left") { controller.rotatePreview(clockwise: false) }
                    .keyboardShortcut("[", modifiers: [.command])
                Button("Rotate Picture Right") { controller.rotatePreview(clockwise: true) }
                    .keyboardShortcut("]", modifiers: [.command])

                Divider()
                Button("Disconnect") {
                    Task { await controller.disconnect() }
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!controller.hasSession)
            }
        }

        Window("Camera Menu", id: "camera-menu") {
            CameraMenuWindow()
                .modifier(EnsuresMainWindow())
                .environmentObject(controller)
                .environmentObject(controller.cameraMenu)
        }
        .defaultSize(width: 920, height: 640)

        Window("Cards", id: "cards") {
            CardBrowserWindow()
                .modifier(EnsuresMainWindow())
                .environmentObject(controller)
                .environmentObject(controller.cardBrowser)
        }
        .defaultSize(width: 1100, height: 720)

        Window("Layout", id: "layout") {
            LayoutWindow()
                .modifier(EnsuresMainWindow())
                .environmentObject(controller)
                .environmentObject(controller.layout)
        }
        .defaultSize(width: 560, height: 640)

        Window("Calculators", id: "calculators") {
            CalculatorsWindow()
                .modifier(EnsuresMainWindow())
                .environmentObject(controller)
        }
        .defaultSize(width: 720, height: 560)

        WindowGroup("Playback", id: "playback", for: URL.self) { $url in
            if let url {
                PlaybackWindow(url: url, monitor: controller.monitor)
                    .modifier(EnsuresMainWindow())
                    .frame(minWidth: 640, minHeight: 420)
            }
        }
        .defaultSize(width: 1100, height: 720)
        // Opened from the Cards window with a clip; an empty one from File > New has nothing to show.
        .commandsRemoved()
    }
}

/// Opens the card browser from the menu bar.
private struct OpenCardsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Cards…") { openWindow(id: "cards") }
            .keyboardShortcut("k", modifiers: [.command, .shift])
    }
}

/// The inspector as tile pages or as panels.
private struct TilePagesToggle: View {
    @ObservedObject var layout: LayoutStore

    var body: some View {
        Toggle("Tile Pages", isOn: $layout.current.tilePages)
            .keyboardShortcut("t", modifiers: [.command, .control])
    }
}

/// Opens the layout editor.
private struct OpenLayoutButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Customize Layout…") { openWindow(id: "layout") }
            .keyboardShortcut("l", modifiers: [.command, .control])
    }
}

/// Saved layouts, applied from the View menu.
private struct LayoutsMenu: View {
    @ObservedObject var layout: LayoutStore
    let controller: CameraController

    var body: some View {
        Menu("Layouts") {
            if layout.saved.isEmpty {
                Text("No saved layouts")
            }
            ForEach(layout.saved) { named in
                Button(named.name) { layout.apply(named, to: controller) }
            }
            Divider()
            Button("Standard Layout") {
                layout.reset()
                controller.sidebarVisible = true
            }
        }
    }
}

/// Opens the calculators.
private struct OpenCalculatorsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Calculators…") { openWindow(id: "calculators") }
            .keyboardShortcut("c", modifiers: [.command, .shift])
    }
}

/// Opens the Camera Menu window from the menu bar.
private struct OpenCameraMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Camera Menu…") { openWindow(id: "camera-menu") }
            .keyboardShortcut("m", modifiers: [.command, .shift])
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { _ = MainWindowGuard.launched }
        NSApp.setActivationPolicy(.regular)
        // A bare binary (swift run) needs a push to the front. The .app is activated by macOS
        // when opened normally, and stays put when opened in the background.
        if Bundle.main.bundleURL.pathExtension != "app" {
            NSApp.activate(ignoringOtherApps: true)
        }
        // Watch the USB ports once the first window is up. Only Nikon cameras are ever opened.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { CameraController.shared.startUSBWatch() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Releases the camera before quitting: CloseSession lets the body accept the next connection
    /// at once instead of holding a stale slot. Bounded so a dead link can't block quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let needsRelease = MainActor.assumeIsolated { CameraController.shared.hasSession }
        guard needsRelease else { return .terminateNow }
        let replied = ReplyOnce()
        Task { @MainActor in
            await CameraController.shared.disconnect()
            if replied.claim() { sender.reply(toApplicationShouldTerminate: true) }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if replied.claim() { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }
}

private final class ReplyOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// After a crash or forced quit, macOS can bring back the Cards, Camera Menu or Playback windows
/// without the main one, so the app would open with no picture. Any of those windows appearing
/// in the first seconds after launch checks, and opens the main window when it is missing.
@MainActor
enum MainWindowGuard {
    static let id = "main"
    static let launched = Date()

    static func check(_ openWindow: OpenWindowAction) {
        guard Date().timeIntervalSince(launched) < 5 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let hasMain = NSApp.windows.contains { window in
                window.isVisible && (window.identifier?.rawValue.hasPrefix(id) ?? false)
            }
            if !hasMain { openWindow(id: id) }
        }
    }
}

struct EnsuresMainWindow: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { MainWindowGuard.check(openWindow) }
    }
}
