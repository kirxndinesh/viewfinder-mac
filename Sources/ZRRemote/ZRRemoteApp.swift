import AppKit
import SwiftUI

@main
struct ZRRemoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var controller = CameraController.shared
    @ObservedObject private var monitor = CameraController.shared.monitor

    var body: some Scene {
        WindowGroup(AppInfo.name) {
            ContentView()
                .environmentObject(controller)
                .environmentObject(controller.feed)
                .environmentObject(controller.monitor)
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
            }
            CommandMenu("Camera") {
                Button(controller.isRecording == true ? "Stop Recording" : "Start Recording") {
                    controller.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(!controller.isConnected || controller.recordPending)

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
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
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
