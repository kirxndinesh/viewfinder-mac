import AppKit
import SwiftUI
import ViewfinderNikon
import ViewfinderPTP

/// Photo mode: the shutter, the photo settings strip and the review thumbnail.
///
/// The release and its layouts come from OpenCine's notes and are "parameters unverified" on a ZR.
/// The safety rules are the app's own: one press is one frame; a held continuous drive keeps
/// firing (at most 30 frames); Bulb stays open while the button is held; Time opens on one press
/// and closes on the next. Anything that might lose the button-up (the app or window losing
/// focus, a disconnect) ends the exposure, and an open shutter closes by itself after 10 minutes.
@MainActor
final class PhotoMode: ObservableObject {
    /// The settings in the photo strip, in order.
    static let stripCodes: [(code: PTPPropertyCode, label: String, spoken: String)] = [
        (PTPPropertyCode(0x500F), "ISO", "ISO"),
        (NikonCode.stillShutterSpeed, "SHUTTER", "Shutter speed"),
        (NikonCode.stillFNumber, "IRIS", "Aperture"),
        (NikonCode.stillCaptureMode, "DRIVE", "Release mode"),
        (PTPPropertyCode(0xD061), "FOCUS", "Focus mode"),
        (PTPPropertyCode(0x500B), "METER", "Metering"),
        (PTPPropertyCode(0x500C), "FLASH", "Flash mode"),
        (PTPPropertyCode(0x5004), "QUALITY", "Image quality"),
        (PTPPropertyCode(0x5003), "SIZE", "Image size"),
    ]
    static var codes: [PTPPropertyCode] { stripCodes.map(\.code) }
    static let imageSize = PTPPropertyCode(0x5003)

    @Published private(set) var running: NikonPressMode?
    @Published private(set) var openedAt: Date?
    @Published private(set) var frames = 0
    @Published private(set) var review: (name: String, image: NSImage)?
    @Published private(set) var switching = false

    weak var controller: CameraController?
    private var runner: NikonShutterRunner?
    private var reviewHandle: UInt32?
    private var reviewTask: Task<Void, Never>?
    private var watchingPhotoCodes = false
    private var observers: [NSObjectProtocol] = []

    init() {
        // Losing focus can swallow the button-up: end any exposure rather than leave it open.
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.endExposure("the app went to the background") }
        })
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) {
            [weak self] note in
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow, window.isMainWindow || window == NSApp.mainWindow else { return }
                self?.endExposure("the window lost focus")
            }
        })
    }

    private var camera: NikonCamera? { controller?.camera }

    var isPhotoMode: Bool { controller?.readings.isVideoMode == false }

    // MARK: Photo or video

    /// Switches the camera's photo/video selector (0xD1A6; parameters unverified). Never while
    /// recording.
    func setPhotoMode(_ photo: Bool) {
        guard let controller, controller.camera != nil else { return }
        if controller.isRecording == true {
            controller.notice = "Stop recording before switching to photo mode."
            return
        }
        guard photo != isPhotoMode else { return }
        if !photo { endExposure("switching to video") }
        switching = true
        controller.enqueue(NikonCode.liveViewSelector, .unsigned(photo ? 0 : 1))
        controller.appendLog("photo/video selector set to \(photo ? "photo" : "video") (parameters unverified)")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.switching = false
        }
    }

    /// The camera reported a different selector position.
    func modeChanged(on camera: NikonCamera) {
        switching = false
        guard let controller else { return }
        if isPhotoMode {
            guard !watchingPhotoCodes else { return }
            watchingPhotoCodes = true
            Task {
                await controller.readPhotoSettings(Self.codes, on: camera)
                await camera.watch(CameraController.watchedCodes + Self.codes)
            }
        } else {
            endExposure("the camera left photo mode")
            guard watchingPhotoCodes else { return }
            watchingPhotoCodes = false
            Task { await camera.watch(CameraController.watchedCodes) }
        }
    }

    func reset() {
        endExposure("the link closed")
        runner = nil
        running = nil
        openedAt = nil
        review = nil
        reviewTask?.cancel()
        reviewTask = nil
        watchingPhotoCodes = false
        switching = false
    }

    // MARK: Strip values

    func value(_ code: PTPPropertyCode) -> String? {
        guard let controller, let data = controller.readings.raw[code] else { return nil }
        if code == Self.imageSize, case .string(let text)? = try? PTPValue.decode(data, as: .string) {
            return text.isEmpty ? nil : text
        }
        if let label = controller.currentLabel(code) { return label }
        let number = data.prefix(8).enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
        return NikonSettingCatalogue.label(.unsigned(number), for: code)
    }

    /// The value as the strip prints it, beside its own label ("400", not "ISO 400").
    func shown(_ code: PTPPropertyCode) -> String? {
        guard let value = value(code) else { return nil }
        if code == PTPPropertyCode(0x500F), value.hasPrefix("ISO ") { return String(value.dropFirst(4)) }
        return value
    }

    func options(_ code: PTPPropertyCode) -> [String] { controller?.labels(code) ?? [] }

    func choose(_ label: String, for code: PTPPropertyCode) {
        if running != nil {
            controller?.notice = "Wait for the exposure to finish before changing settings."
            return
        }
        controller?.choose(label, for: code)
    }

    var pressMode: NikonPressMode {
        let readings = controller?.readings
        return NikonPressMode(
            drive: readings?.integer(NikonCode.stillCaptureMode, 2).map { UInt16(truncatingIfNeeded: $0) },
            shutter: readings?.integer(NikonCode.stillShutterSpeed, 4).map { UInt32(truncatingIfNeeded: $0) })
    }

    // MARK: The shutter

    /// Mouse down on the shutter (or the menu command). Time mode: a second press closes it.
    func shutterDown() {
        guard let controller, let camera else { return }
        if let runner {
            if running == .time {
                Task { await runner.requestEnd() }
                controller.appendLog("Time exposure: closing on the second press")
            }
            return
        }
        guard isPhotoMode else {
            controller.notice = "Switch the camera to photo mode to take pictures."
            return
        }
        if controller.isRecording == true {
            controller.notice = "Not while the camera is recording."
            return
        }
        let mode = pressMode
        let runner = NikonShutterRunner(camera: camera, mode: mode, autofocus: true)
        self.runner = runner
        running = mode
        frames = 0
        openedAt = (mode == .bulb || mode == .time) ? Date() : nil
        let counter = FrameCounter(self)
        Task { [weak self] in
            do {
                let outcome = try await runner.run { count in await counter.taken(count) }
                guard let self else { return }
                var line = "shutter (\(mode.rawValue)): \(outcome.releases) frame\(outcome.releases == 1 ? "" : "s")"
                if outcome.terminated { line += ", ended by TerminateCapture" }
                if let failure = outcome.failure {
                    line += ", camera reported \(failure)"
                    self.controller?.notice = Self.describe(failure)
                }
                self.controller?.appendLog(line)
            } catch {
                self?.controller?.notice = Self.describe(error)
                self?.controller?.appendLog("shutter failed: \(error)")
            }
            guard let self, self.runner === runner else { return }
            self.runner = nil
            self.running = nil
            self.openedAt = nil
        }
    }

    func shutterUp() {
        guard let runner else { return }
        Task { await runner.buttonUp() }
    }

    /// One press and release, from the menu or a shortcut.
    func releaseOnce() {
        shutterDown()
        shutterUp()
    }

    /// Ends whatever is in progress. Bulb and Time close; a burst stops after the frame in flight.
    func endExposure(_ reason: String) {
        guard let runner else { return }
        Task { await runner.requestEnd() }
        controller?.appendLog("exposure ended: \(reason)")
    }

    /// Before a disconnect: ask any exposure to end and give it two seconds to close.
    func finishBeforeClosing() async {
        guard runner != nil else { return }
        endExposure("disconnecting")
        let deadline = Date().addingTimeInterval(2)
        while runner != nil, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    fileprivate func frameTaken(_ count: Int) { frames = count }

    // MARK: Review

    /// A file landed on the card. While shooting, the newest still is shown; during a burst
    /// only the last one is fetched.
    func objectAdded(_ handle: UInt32) {
        guard isPhotoMode, let camera else { return }
        reviewHandle = handle
        guard reviewTask == nil else { return }
        reviewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            while let self, let handle = self.reviewHandle {
                self.reviewHandle = nil
                if let item = try? await camera.cardItem(handle), item.kind.isStill,
                    let data = try? await camera.thumbnail(handle), let image = NSImage(data: data),
                    self.camera === camera
                {
                    self.review = (item.name, image)
                }
            }
            self?.reviewTask = nil
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case NikonStillError.notInPhotoMode: "The camera refused: it isn't in photo mode."
        case NikonStillError.whileRecording: "Not while the camera is recording."
        case NikonStillError.notOffered: "This camera doesn't offer remote release."
        case NikonStillError.refused(_, let response): "The camera refused the release (\(response))."
        default: "The shutter didn't fire: \(error)"
        }
    }

    static func describe(_ state: NikonReleaseState) -> String {
        switch state {
        case .failed(.outOfFocus): "The camera couldn't focus, so it didn't take the picture."
        case .failed(let response): "The camera stopped the release (\(response))."
        default: "The camera reported \(state)."
        }
    }
}

private final class FrameCounter: @unchecked Sendable {
    weak var mode: PhotoMode?
    init(_ mode: PhotoMode) { self.mode = mode }
    func taken(_ count: Int) async { await MainActor.run { mode?.frameTaken(count) } }
}
