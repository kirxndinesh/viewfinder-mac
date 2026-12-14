import AppKit
import Foundation
import ImageIO
import ViewfinderNikon
import ViewfinderPTP

// The Mac shell around Viewfinder's own camera layer.
//
// `NikonCamera` (ViewfinderNikon) runs the link: the session, pairing, the live-view loop, the
// camera's events, property refresh and keep-alive. This file decides when to connect, what to
// show, and which commands the operator queued. Every rule the earlier OpenCine-based controller
// followed, and where it lives now, is listed in docs/controller-parity.md.

/// Connection progress shown on the connect screen.
enum ConnectionPhase: Equatable {
    case idle
    case connecting(String)
    /// The camera answered with a pairing code; it is waiting for confirmation on the body.
    case pairing(pin: String?)
    /// Pairing was accepted; reconnecting with the new profile once the camera confirms.
    case awaitingCameraConfirm(pin: String?)
    case connected
    case reconnecting(String)
    case failed(String)

    /// Nothing is connected or under way, so a camera plugged in can connect by itself.
    var allowsConnectOnPlugIn: Bool {
        switch self {
        case .idle, .failed: true
        default: false
        }
    }
}

/// A camera found on the network by the Bonjour search.
struct FoundCamera: Identifiable, Equatable, Sendable {
    let ip: String
    let name: String?
    var id: String { ip }
}

/// The live-view frame size the camera is asked for (property 0xD1AC). The raw values are the
/// ones saved in UserDefaults since the first release; keep them.
enum StreamSize: String, CaseIterable, Identifiable {
    case fast = "Fast"
    case balanced = "Balanced"
    case quality = "Quality"

    var id: Self { self }
    var label: String { rawValue }
    /// 1 ≈ QVGA, 2 ≈ VGA, 3 ≈ XGA: the box the frame fits in.
    var imageSize: UInt8 {
        switch self {
        case .fast: 1
        case .balanced: 2
        case .quality: 3
        }
    }
}

/// The live-view compression grade (property 0xD1BC). Raw values as saved since the first release.
enum StreamDetail: String, CaseIterable, Identifiable {
    case latency = "Latency"
    case balanced = "Balanced"
    case detail = "Detail"

    var id: Self { self }
    var label: String {
        switch self {
        case .latency: "Fast"
        case .balanced: "Balanced"
        case .detail: "Quality"
        }
    }
    /// The property is six grades (Basic, Normal, Fine, each size- or quality-first); the three
    /// steps take Basic size-first, Normal quality-first and Fine quality-first.
    var compression: UInt8 {
        switch self {
        case .latency: 0
        case .balanced: 3
        case .detail: 5
        }
    }
}

/// The camera's AF boxes from one live-view header, in the header's whole-image coordinates.
struct AFOverlay: Equatable {
    let width: Int
    let height: Int
    let boxes: [NikonAFBox]
    let selected: Int
    let inFocus: Bool
    let tracking: Bool
}

/// The camera's virtual horizon.
struct LevelReading: Equatable {
    /// Degrees about level, −180…180, positive counter-clockwise.
    let signedRoll: Double
}

/// Per-frame values, kept apart from the controls so the sidebar does not redraw at frame rate.
@MainActor
final class LiveFeed: ObservableObject {
    @Published var image: CGImage?
    @Published var focus: AFOverlay?
    @Published var timecode: String?
    @Published var framesPerSecond: Double = 0
    @Published var status: String?
    /// How the camera says it is held (live-view header byte 839). Drives the Auto rotation.
    @Published var cameraRotation: NikonBodyRotation = .landscape
    /// The camera's virtual horizon and audio meters, from the live-view header.
    @Published var level: LevelReading?
    @Published var sound: NikonAudioLevels?

    func reset() {
        level = nil
        sound = nil
        image = nil
        focus = nil
        timecode = nil
        framesPerSecond = 0
        status = nil
        cameraRotation = .landscape
    }
}

/// How the live picture is turned on screen. The picture, its AF boxes and click-to-focus all
/// follow it. Auto uses the orientation the camera reports for each frame.
enum PreviewRotation: String, CaseIterable, Identifiable {
    case auto
    case none
    case right
    case upsideDown
    case left

    var id: Self { self }

    var label: String {
        switch self {
        case .auto: "Auto"
        case .none: "0°"
        case .right: "90°"
        case .upsideDown: "180°"
        case .left: "270°"
        }
    }

    /// Clockwise quarter turns to apply, 0...3.
    func quarterTurns(camera: NikonBodyRotation) -> Int {
        switch self {
        case .auto: camera.quarterTurnsClockwise
        case .none: 0
        case .right: 1
        case .upsideDown: 2
        case .left: 3
        }
    }

    static func manual(quarterTurns: Int) -> PreviewRotation {
        [.none, .right, .upsideDown, .left][((quarterTurns % 4) + 4) % 4]
    }
}

extension NikonBodyRotation {
    var label: String {
        switch self {
        case .landscape: "landscape"
        case .gripUp: "vertical, grip up"
        case .gripDown: "vertical, grip down"
        case .upsideDown: "upside down"
        }
    }

    /// The turn that makes the picture upright: grip up is turned back a quarter, grip down on.
    var quarterTurnsClockwise: Int {
        switch self {
        case .landscape: 0
        case .gripDown: 1
        case .upsideDown: 2
        case .gripUp: 3
        }
    }
}

/// Whether the lens can be driven from here in the camera's focus mode.
enum FocusDriveEligibility: Equatable {
    case drivable
    /// AF-F refocuses on its own, so a drive would not stick.
    case blockedByContinuousAF
    /// MF, or no focus mode reported yet.
    case unavailable
}

/// One card slot with a card in it.
struct CardSlot: Equatable {
    let storageID: UInt32
    let info: PTPStorageInfo
    /// 1 or 2: the slot number is the high 16 bits of the storage ID.
    var slot: Int { Int(storageID >> 16) }
}

/// Answers the camera's pairing request: shows the code and says yes. The operator confirms on
/// the body itself.
private final class PairingPrompt: NikonPairingDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var shownCode: String?

    var code: String? { lock.withLock { shownCode } }
    var wasShown: Bool { code != nil }

    func confirmPairing(code: String) async -> Bool {
        lock.withLock { shownCode = code }
        await MainActor.run {
            let controller = CameraController.shared
            controller.showPairing(code: code)
        }
        return true
    }
}

/// No camera answered while the app kept dialling.
struct CameraDidNotAnswer: Error, LocalizedError {
    let host: String
    var errorDescription: String? { "No camera answered at \(host)." }
}

/// A USB connect that can't start.
enum USBLinkError: LocalizedError {
    case unplugged

    var errorDescription: String? {
        switch self {
        case .unplugged: "The camera isn't plugged in."
        }
    }
}

@MainActor
final class CameraController: ObservableObject {
    static let shared = CameraController()

    // MARK: Published state

    @Published private(set) var phase: ConnectionPhase = .idle
    @Published private(set) var isConnected = false
    @Published private(set) var discovered: [FoundCamera] = []
    @Published private(set) var isSearching = false
    @Published var manualHost: String =
        UserDefaults.standard.string(forKey: "lastHost") ?? "192.168.1.1"
    /// Every value the camera has reported, decoded on demand.
    @Published private(set) var readings = NikonReadings()
    @Published private(set) var isRecording: Bool?
    @Published private(set) var recordPending = false
    @Published private(set) var cards: [CardSlot] = []
    /// Storage has been read since connecting, so an empty `cards` means no card.
    @Published private(set) var cardsRead = false
    /// Cards the camera reported full (StoreFull) that no later reading showed room on.
    @Published private(set) var fullStorageIDs: Set<UInt32> = []
    /// The last Record was refused, and nothing has rolled since.
    @Published private(set) var recordRefused = false
    @Published private(set) var identity: NikonCameraInfo?
    /// The values the camera offers for each setting, from its own descriptors.
    @Published private(set) var choices: [PTPPropertyCode: [NikonChoice]] = [:]
    /// Ranges too long to list (such as the white-balance kelvin) as (low, high, step).
    @Published private(set) var ranges: [PTPPropertyCode: (low: Int64, high: Int64, step: Int64)] = [:]
    @Published var notice: String?
    @Published private(set) var log: [String] = []
    /// Nikon cameras plugged into this Mac's USB ports.
    @Published private(set) var usbCameras: [USBCameraEntry] = []
    /// Wi-Fi cameras connected to before, newest first (the welcome window's Recent list).
    @Published private(set) var recentCameras: [RecentCamera] =
        RecentCameras.load()
        ?? RecentCameras.seed(
            lastHost: UserDefaults.standard.string(forKey: "lastHost"),
            pairedHosts: UserDefaults.standard.stringArray(forKey: "pairedHosts") ?? [])
    /// How the current (or last attempted) connection reaches the camera.
    @Published private(set) var linkKind: NikonLinkKind = .wifi
    @Published var streamPreset: StreamSize =
        StreamSize(rawValue: UserDefaults.standard.string(forKey: "streamPreset") ?? "") ?? .balanced
    {
        didSet {
            UserDefaults.standard.set(streamPreset.rawValue, forKey: streamKey("streamPreset"))
            reconcileStreamSettings()
        }
    }
    @Published var qualityBias: StreamDetail =
        StreamDetail(rawValue: UserDefaults.standard.string(forKey: "qualityBias") ?? "") ?? .balanced
    {
        didSet {
            UserDefaults.standard.set(qualityBias.rawValue, forKey: streamKey("qualityBias"))
            reconcileStreamSettings()
        }
    }
    /// On-screen rotation of the live picture. Display only: nothing is sent to the camera.
    @Published var previewRotation: PreviewRotation =
        PreviewRotation(rawValue: UserDefaults.standard.string(forKey: "previewRotation") ?? "") ?? .auto
    {
        didSet { UserDefaults.standard.set(previewRotation.rawValue, forKey: "previewRotation") }
    }
    /// Whether the controls sidebar is showing. Hidden, the picture gets the whole window.
    @Published var sidebarVisible = UserDefaults.standard.object(forKey: "sidebarVisible") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sidebarVisible, forKey: "sidebarVisible") }
    }
    /// Stops drawing the picture but keeps the control link. Live view keeps running slowly, so
    /// the record state, timecode, meters and AF boxes stay current.
    @Published var pictureHidden = false {
        didSet {
            guard pictureHidden != oldValue else { return }
            applyFramePace()
            if pictureHidden {
                feed.image = nil
            } else {
                reconcileStreamSettings()
            }
        }
    }
    /// A focus drive or AF command is on its way to the camera.
    @Published var focusCommandPending = false
    /// Settings locked against stray clicks: the tiles, panels and exposure strip ignore them.
    /// Record, the menus' own commands and the keyboard still work. Not saved: a relaunch opens
    /// unlocked.
    @Published var controlsLocked = false
    /// A camera tool command is on its way to the camera.
    @Published var toolPending = false
    /// The link is the simulator (`Tools/fake_zr.py`), so tools with unsourced parameters may run.
    @Published var isSimulatorLink = false

    let feed = LiveFeed()
    /// LUT, peaking, zebras, false color, scopes and guides. Display only.
    let monitor = MonitorSettings()
    /// Runs the monitoring assists on each frame; publishes the scopes.
    lazy var pictures = PictureProcessor(monitor: monitor)
    /// Every setting the camera advertises, for the Camera Menu window.
    let cameraMenu = CameraMenuModel()
    /// The settings the tile pages show, read only for pages that have been on screen.
    let tileSettings = TileSettingsModel()
    let cardBrowser = CardBrowserModel()
    /// The order and visibility of strip menus and inspector panels, and saved layouts.
    let layout = LayoutStore()
    let photo = PhotoMode()

    // MARK: Private state

    private(set) var camera: NikonCamera?
    private var connectTask: Task<Void, Never>?
    private var frameTask: Task<Void, Never>?
    private var updateTask: Task<Void, Never>?
    private var storageTask: Task<Void, Never>?
    private var workTask: Task<Void, Never>?
    private var currentHost: String?
    /// The USB camera's own name, for labels (its host key is an opaque device ID).
    private var currentUSBName: String?
    private var userDisconnecting = false
    private var pairedHosts = Set(UserDefaults.standard.stringArray(forKey: "pairedHosts") ?? [])

    /// Writes waiting to go out, oldest first, one per property: a newer choice replaces it.
    private var pendingWrites: [(code: PTPPropertyCode, value: PTPValue)] = []
    /// Focus commands from the inspector, one at a time.
    private var pendingFocusCommands: [FocusCommand] = []
    private var pendingFocusPoint: (x: Int, y: Int)?
    /// Camera tools (zoom, monitor, format…), one at a time.
    var pendingToolCommands: [CameraToolCommand] = []
    private var frameTimes: [Date] = []
    private var lastFrameAt: Date?
    /// The size and compression the running stream was started with. Changing either restarts
    /// live view: the camera reads them only when live view starts.
    private var appliedStream: (size: UInt8, compression: UInt8)?
    private var restartingLiveView = false
    /// When the camera accepted remote control, for the log's "first picture" line.
    private var remoteControlAt: Date?
    private var frameSequence: UInt64 = 0
    /// The newest frame on screen, so a processed frame that finishes late never replaces it.
    private var shownSequence: UInt64 = 0
    private var lastOrientation: NikonBodyRotation?

    private init() {
        MacUSBCameraBrowser.shared.onLog = { line in
            Task { @MainActor in CameraController.shared.appendLog(line) }
        }
        MacUSBCameraBrowser.shared.onChange = {
            Task { @MainActor in CameraController.shared.refreshUSBCameras() }
        }
        cameraMenu.controller = self
        tileSettings.controller = self
        cardBrowser.controller = self
        photo.controller = self
        pictures.onImage = { [weak self] sequence, image in
            guard let self, self.isConnected, !self.pictureHidden, sequence > self.shownSequence else { return }
            self.feed.image = image
            self.shownSequence = sequence
        }
    }

    var hasSession: Bool { camera != nil || connectTask != nil }
    var isWorking: Bool { connectTask != nil }
    var currentHostLabel: String {
        if let currentHost, Self.isUSBHostKey(currentHost) { return "USB-C" }
        return currentHost ?? manualHost
    }

    /// The heading while a connection is being made.
    var connectingTitle: String {
        if let currentHost, Self.isUSBHostKey(currentHost) {
            return "Connecting to \(currentUSBName ?? "the camera") over USB-C"
        }
        return "Connecting to \(currentHostLabel)"
    }

    static func isUSBHostKey(_ host: String) -> Bool { host.hasPrefix(MacUSBCameraBrowser.hostKeyPrefix) }

    /// The defaults key for a stream setting. USB-C keeps its own pair, because a cable has room
    /// for a bigger, finer picture than Wi-Fi at the same delay.
    private func streamKey(_ base: String) -> String {
        linkKind == .usb ? base + ".usb" : base
    }

    /// Loads the stream size and detail saved for the link in use. Over USB-C they start at
    /// Quality, the largest picture the camera's live view offers.
    private func loadStreamSettings() {
        let defaults = UserDefaults.standard
        let usb = linkKind == .usb
        streamPreset =
            StreamSize(rawValue: defaults.string(forKey: streamKey("streamPreset")) ?? "") ?? (usb ? .quality : .balanced)
        qualityBias =
            StreamDetail(rawValue: defaults.string(forKey: streamKey("qualityBias")) ?? "") ?? (usb ? .detail : .balanced)
    }

    // MARK: Discovery

    /// One passive Bonjour browse for `_ptp._tcp`, which a Z body advertises when it has joined
    /// the same network as this Mac (router or hotspot). Sends nothing to any camera.
    func searchNetwork() {
        guard !isSearching else { return }
        isSearching = true
        Task { [weak self] in
            let found = await BonjourCameraSearch.run(timeout: .seconds(4)) { line in
                CameraController.shared.appendLog(line)
            }
            guard let self else { return }
            self.discovered = found
            self.isSearching = false
            self.appendLog("bonjour: \(found.count) camera(s) \(found.map(\.ip))")
        }
    }

    // MARK: Connect over Wi-Fi

    func connect(to rawHost: String) {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, connectTask == nil, camera == nil else { return }
        UserDefaults.standard.set(host, forKey: "lastHost")
        manualHost = host
        currentHost = host
        currentUSBName = nil
        linkKind = .wifi
        userDisconnecting = false
        notice = nil
        connectTask = Task { [weak self] in
            await self?.runConnect(host: host)
            self?.connectTask = nil
        }
    }

    func cancelConnect() {
        userDisconnecting = true
        connectTask?.cancel()
        connectTask = nil
        phase = .idle
    }

    /// Repeats the last connection the way it was made: over USB-C or to the same address.
    func retryConnection() {
        guard let currentHost, Self.isUSBHostKey(currentHost) else {
            connect(to: currentHost ?? manualHost)
            return
        }
        let cameras = MacUSBCameraBrowser.shared.attachedCameras()
        if let camera = cameras.first(where: { $0.id == currentHost }) ?? (cameras.count == 1 ? cameras.first : nil) {
            connectUSB(camera)
        } else {
            phase = .failed(Self.usbUnpluggedMessage)
        }
    }

    /// Forgets that this Mac was paired with `host`, so the next connect starts the camera's
    /// pairing step again.
    func forgetPairing(host: String) {
        pairedHosts.remove(host)
        savePairedHosts()
        appendLog("forgot pairing for \(host)")
    }

    var isPaired: Bool { isPaired(host: manualHost) }

    func isPaired(host: String) -> Bool { pairedHosts.contains(host.trimmingCharacters(in: .whitespaces)) }

    /// Takes an address off the Recent list. Its pairing stays until it is forgotten as well.
    func removeRecent(host: String) {
        recentCameras = RecentCameras.removing(host: host, from: recentCameras)
        RecentCameras.save(recentCameras)
    }

    private func rememberRecent(host: String, model: String?) {
        let camera = RecentCamera(host: host, name: RecentCameras.displayName(model: model ?? ""), lastUsed: Date())
        recentCameras = RecentCameras.recording(camera, in: recentCameras)
        RecentCameras.save(recentCameras)
    }

    private func runConnect(host: String) async {
        do {
            let camera = try await openWiFi(host: host)
            if Task.isCancelled || userDisconnecting {
                await camera.close()
                phase = .idle
                return
            }
            await attach(camera, host: host)
        } catch is CancellationError {
            phase = .idle
        } catch {
            guard !userDisconnecting else {
                phase = .idle
                return
            }
            appendLog("connect failed: \(describe(error))")
            phase = .failed(failureMessage(error, host: host))
        }
    }

    /// A camera that knows this Mac connects quietly on its saved profile; one that does not (or
    /// whose profile went stale) goes through the camera's pairing step.
    private func openWiFi(host: String) async throws -> NikonCamera {
        if pairedHosts.contains(host) {
            phase = .connecting("Connecting to \(host)…")
            do {
                return try await establishWiFi(host: host, pairing: nil)
            } catch {
                guard Self.isSavedProfileUnavailable(error) else { throw error }
                appendLog("saved profile unavailable (\(describe(error))); pairing again")
                phase = .connecting("The camera's saved profile for this Mac is out of date. Pairing again…")
            }
        }
        return try await pairAndReconnect(host: host)
    }

    /// Dials, opens the session and takes remote control. One quiet retry for a transient
    /// failure; never retried once a pairing code may be on the body.
    private func establishWiFi(host: String, pairing: (any NikonPairingDelegate)?) async throws -> NikonCamera {
        var attempt = 0
        while true {
            let camera = try await dial(host: host)
            do {
                try await camera.establish(pairing: pairing)
                return camera
            } catch {
                await camera.close()
                attempt += 1
                guard attempt < 2, pairing == nil, !Task.isCancelled, Self.isTransient(error) else { throw error }
                appendLog("establish retry after: \(describe(error))")
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Opens the PTP-IP link. A body that is asleep or off the network doesn't answer at once, so
    /// the dial repeats for about 20 seconds before saying no camera answered. Nothing reaches
    /// the camera until it accepts the connection.
    private func dial(host: String) async throws -> NikonCamera {
        let start = Date()
        var said = false
        while true {
            do {
                return try await NikonCamera.connectWiFi(
                    host: host, identity: NikonCamera.viewfinderIdentity, timeout: 6)
            } catch {
                try Task.checkCancellation()
                guard Self.isUnanswered(error) else { throw error }
                guard Date().timeIntervalSince(start) < 20 else { throw CameraDidNotAnswer(host: host) }
                if !said {
                    said = true
                    appendLog("no answer from \(host) yet (\(describe(error))); still trying")
                    if case .connecting = phase {
                        phase = .connecting("Waiting for the camera at \(host) to answer…")
                    }
                }
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Runs the camera's pairing step. The body shows a code, the operator presses OK on the
    /// camera, and the body may then drop this first link: that drop means paired, so the app
    /// reconnects quietly on the new profile for up to two minutes.
    private func pairAndReconnect(host: String) async throws -> NikonCamera {
        phase = .connecting("Contacting \(host) and starting pairing…")
        let prompt = PairingPrompt()
        do {
            let camera = try await establishWiFi(host: host, pairing: prompt)
            rememberPairing(host)
            return camera
        } catch {
            guard prompt.wasShown, !(error is CancellationError) else { throw error }
            if let cameraError = error as? NikonCameraError, cameraError == .pairingDeclined { throw error }
            appendLog("pairing link ended: \(describe(error))")
        }

        rememberPairing(host)
        phase = .awaitingCameraConfirm(pin: prompt.code)
        let deadline = Date().addingTimeInterval(120)
        var lastError: Error?
        try await Task.sleep(for: .seconds(2))
        while Date() < deadline {
            try Task.checkCancellation()
            do {
                return try await establishWiFi(host: host, pairing: nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                appendLog("waiting for the camera to confirm: \(describe(error))")
            }
            try await Task.sleep(for: .seconds(3))
        }
        throw lastError ?? NikonCameraError.pairingTimedOut
    }

    fileprivate func showPairing(code: String) {
        phase = .pairing(pin: code)
        appendLog("pairing: the camera shows code \(code)")
    }

    private func rememberPairing(_ host: String) {
        pairedHosts.insert(host)
        savePairedHosts()
    }

    private func savePairedHosts() {
        UserDefaults.standard.set(Array(pairedHosts).sorted(), forKey: "pairedHosts")
    }

    // MARK: USB-C

    /// The PTP remote-control session that otherwise runs over Wi-Fi, carried by ImageCaptureCore
    /// over the cable. The camera's USB must be set to MTP/PTP.
    static let usbUnpluggedMessage =
        "No camera on USB-C. Plug the camera into this Mac with a USB-C data cable, set the camera's Network menu → USB to MTP/PTP, then connect."

    /// Starts watching this Mac's USB ports for Nikon cameras. Call once the window is up.
    func startUSBWatch() {
        MacUSBCameraBrowser.shared.start()
        refreshUSBCameras()
    }

    func refreshUSBCameras() {
        let cameras = MacUSBCameraBrowser.shared.attachedCameras()
        usbCameras = cameras
        let idle = camera == nil && connectTask == nil && phase.allowsConnectOnPlugIn
        let arrival = Self.cameraToConnectOnPlugIn(seen: seenUSBCameraIDs, attached: cameras, idle: idle)
        // Forget unplugged cameras, so plugging one back in counts as a new arrival.
        seenUSBCameraIDs = Set(cameras.map(\.id))
        if let arrival {
            appendLog("usb: connecting to \(arrival.name) by itself")
            connectUSB(arrival)
        }
    }

    /// USB cameras already seen, so only a camera that newly appears connects by itself.
    private var seenUSBCameraIDs: Set<String> = []

    /// Plug and play: the camera that just appeared on USB-C, when exactly one did and nothing
    /// is connected or connecting. A camera found when the app starts counts as just plugged in.
    /// A camera left plugged in after Disconnect waits for Connect, and two at once wait for a
    /// choice.
    nonisolated static func cameraToConnectOnPlugIn(
        seen: Set<String>, attached: [USBCameraEntry], idle: Bool
    ) -> USBCameraEntry? {
        guard idle else { return nil }
        let arrived = attached.filter { !seen.contains($0.id) }
        return arrived.count == 1 ? arrived[0] : nil
    }

    func connectUSB(_ entry: USBCameraEntry) {
        guard connectTask == nil, camera == nil else { return }
        currentHost = entry.id
        currentUSBName = entry.name
        linkKind = .usb
        userDisconnecting = false
        notice = nil
        connectTask = Task { [weak self] in
            await self?.runUSBConnect(hostKey: entry.id)
            self?.connectTask = nil
        }
    }

    private func runUSBConnect(hostKey: String) async {
        phase = .connecting(usbProgressMessage(hostKey: hostKey))
        do {
            let camera = try await openUSBCamera(hostKey: hostKey)
            if Task.isCancelled || userDisconnecting {
                await camera.close()
                phase = .idle
                return
            }
            await attach(camera, host: hostKey)
        } catch is CancellationError {
            phase = .idle
        } catch {
            guard !userDisconnecting else {
                phase = .idle
                return
            }
            appendLog("usb connect failed: \(describe(error))")
            phase = .failed(usbFailureMessage(error))
        }
    }

    /// ImageCaptureCore's session first, then remote control on top of it, with no pairing (a
    /// cable needs none). A first attempt that fails on a session left over from an earlier
    /// connect is retried once on a fresh session.
    private func openUSBCamera(hostKey: String) async throws -> NikonCamera {
        let progress = Task { [weak self] in
            while !Task.isCancelled {
                if let self, case .connecting = self.phase {
                    self.phase = .connecting(self.usbProgressMessage(hostKey: hostKey))
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        defer { progress.cancel() }
        var attempt = 0
        while true {
            guard let device = MacUSBCameraBrowser.shared.device(forHostKey: hostKey) else {
                throw USBLinkError.unplugged
            }
            let transport = MacUSBCameraTransport(device: device)
            do {
                try await transport.open(recycleFirst: attempt > 0)
                let camera = NikonCamera(transport: transport, kind: .usb)
                do {
                    try await camera.establish(pairing: nil)
                } catch {
                    await camera.close()
                    throw error
                }
                return camera
            } catch {
                await transport.close()
                attempt += 1
                guard attempt < 2, !Task.isCancelled, !(error is CancellationError) else { throw error }
                appendLog("usb: trying again on a fresh session after: \(describe(error))")
            }
        }
    }

    private func usbProgressMessage(hostKey: String) -> String {
        guard let entry = MacUSBCameraBrowser.shared.attachedCameras().first(where: { $0.id == hostKey })
        else { return "Waiting for the camera…" }
        if (1...99).contains(entry.cardScanPercent) {
            return "macOS is reading the camera's memory card (\(entry.cardScanPercent)%). It does this once each time the cable goes in; a full card takes longest."
        }
        return entry.sessionReady ? "Starting remote control…" : "Opening the camera…"
    }

    private func usbFailureMessage(_ error: Error) -> String {
        if error is USBLinkError { return Self.usbUnpluggedMessage }
        if Self.isBusy(error) {
            return "The camera is connected to another device (a phone or another computer). Disconnect it there, then try again."
        }
        if case PTPTransportError.timedOut = error {
            return "The camera didn't answer over USB-C. Check that its Network menu → USB is set to MTP/PTP (not USB streaming or iPhone), quit Photos or Image Capture if either opened, then try again. (\(describe(error)))"
        }
        if case PTPTransportError.closed = error {
            return "The USB-C connection closed. Use a data cable (not a charge-only one), plug it in firmly, then try again."
        }
        return "Couldn't control the camera over USB-C: \(describe(error)). Check that the camera's Network menu → USB is set to MTP/PTP, then try again."
    }

    private func reconnectUSB(hostKey: String, reason: String) async {
        for attempt in 1...3 {
            guard !Task.isCancelled, !userDisconnecting else { return }
            phase = .reconnecting("Lost the camera on USB-C (\(reason)). Reconnecting, attempt \(attempt) of 3…")
            try? await Task.sleep(for: .seconds(Double(attempt) * 2))
            guard !Task.isCancelled, !userDisconnecting else { return }
            // A camera plugged back in can return under a new device ID; take it if it's the
            // only Nikon on the bus.
            let cameras = MacUSBCameraBrowser.shared.attachedCameras()
            guard
                let key = cameras.contains(where: { $0.id == hostKey })
                    ? hostKey : (cameras.count == 1 ? cameras.first?.id : nil)
            else {
                appendLog("usb reconnect \(attempt): no camera plugged in")
                continue
            }
            do {
                let camera = try await openUSBCamera(hostKey: key)
                guard !Task.isCancelled, !userDisconnecting else {
                    await camera.close()
                    return
                }
                currentHost = key
                resetCameraState()
                await attach(camera, host: key)
                return
            } catch {
                appendLog("usb reconnect \(attempt) failed: \(describe(error))")
            }
        }
        guard !userDisconnecting else { return }
        resetCameraState()
        phase = .failed("Lost the camera on USB-C (\(reason)) and couldn't reconnect. Check the cable, then connect again.")
    }

    // MARK: Session lifetime

    /// The properties re-read while the link runs, so the readouts follow changes made on the
    /// body. Events flag a property for an early re-read.
    static let watchedCodes: [PTPPropertyCode] = [
        NikonCode.battery, NikonCode.acPower, NikonCode.warningStatus, NikonCode.effectiveISO,
        NikonCode.movieISO, NikonCode.movieISOAuto, NikonCode.shutterMode, NikonCode.movieShutterSpeed,
        NikonCode.shutterAngle, NikonCode.shutterLock, NikonCode.movieFNumber, NikonCode.exposureProgramMode,
        NikonCode.exposureIndicator, NikonCode.exposureIndicatorLightup, NikonCode.movieWhiteBalance,
        NikonCode.movieWBKelvin, NikonCode.screenSize, NikonCode.fileType, NikonCode.movieFocusMode,
        NikonCode.afArea, NikonCode.subjectDetection, NikonCode.focalLength, NikonCode.audioInput,
        NikonCode.audioSensitivity, NikonCode.windFilter, NikonCode.attenuator, NikonCode.float32Audio,
        NikonCode.movieVR, NikonCode.electronicVR, NikonCode.liveViewSelector, NikonCode.liveViewZoom,
        NikonToolCode.monitorOff, NikonToolCode.powerZoomPosition, NikonToolCode.flickerReductionShutter,
    ] + NikonCode.tones

    /// Settings whose choices come from the camera's descriptor.
    static let describedCodes: [PTPPropertyCode] = [
        NikonCode.movieISO, NikonCode.movieShutterSpeed, NikonCode.shutterAngle, NikonCode.movieFNumber,
        NikonCode.movieWhiteBalance, NikonCode.movieWBKelvin, NikonCode.screenSize, NikonCode.fileType,
        NikonCode.movieFocusMode, NikonCode.afArea, NikonCode.subjectDetection, NikonCode.audioInput,
        NikonCode.audioSensitivity, NikonCode.movieVR, NikonCode.liveViewZoom,
    ] + NikonCode.tones

    private func attach(_ camera: NikonCamera, host: String) async {
        self.camera = camera
        let info = await camera.info
        identity = info
        linkKind = camera.kind
        isSimulatorLink = await camera.isSimulator()
        loadStreamSettings()
        if camera.kind == .wifi {
            rememberPairing(host)
            rememberRecent(host: host, model: info?.model)
        }
        if let info {
            appendLog(
                "connected over \(camera.kind == .usb ? "USB-C" : "Wi-Fi"): \(info.manufacturer) \(info.model) fw \(info.firmware)")
            logAdvertisedCapabilities(info)
        }
        isConnected = true
        phase = .connected
        remoteControlAt = Date()

        // Picture first: live view starts as soon as the camera accepts remote control, and the
        // settings are read while it runs (the loop gives them the slots between frames).
        // Listening starts before anything else, so nothing the camera says is missed.
        startUpdates(camera)
        startFrames(camera)
        await startLiveView(camera)
        guard self.camera === camera else { return }
        await bootstrap(camera)
        guard self.camera === camera else { return }
        await camera.watch(Self.watchedCodes + (photo.isPhotoMode ? PhotoMode.codes : []))
        startStorageRefresh(camera)
    }

    /// Reads every watched value and every setting's choices once, up front.
    private func bootstrap(_ camera: NikonCamera) async {
        let info = identity
        for code in Self.watchedCodes where info?.supports(code) ?? true {
            guard self.camera === camera else { return }
            if let data = try? await camera.session.rawValue(of: code) { apply(code, data) }
        }
        for code in Self.describedCodes where info?.supports(code) ?? true {
            guard self.camera === camera else { return }
            await describe(code, on: camera)
        }
        await readWhiteBalanceTune(on: camera)
        await refreshCards(on: camera)
    }

    /// Photo mode's settings: their choices and current values, read when the camera is in photo
    /// mode (not at every connect, to keep the bootstrap short).
    func readPhotoSettings(_ codes: [PTPPropertyCode], on camera: NikonCamera) async {
        for code in codes where identity?.supports(code) ?? true {
            guard self.camera === camera else { return }
            await describe(code, on: camera)
            if let data = try? await camera.session.rawValue(of: code), self.camera === camera { apply(code, data) }
        }
    }

    private func describe(_ code: PTPPropertyCode, on camera: NikonCamera) async {
        guard let descriptor = try? await camera.session.describe(code), self.camera === camera else { return }
        let listed = NikonSettingCatalogue.choices(descriptor)
        choices[code] = listed
        if listed.isEmpty, case .range(let minimum, let maximum, let step) = descriptor.form,
            let low = minimum.int64Value, let high = maximum.int64Value, let by = step.int64Value
        {
            ranges[code] = (low, high, by)
        }
    }

    private func startLiveView(_ camera: NikonCamera) async {
        guard self.camera === camera else { return }
        feed.status = "Opening live view…"
        let size = streamPreset.imageSize
        let compression = qualityBias.compression
        do {
            applyFramePace()
            try await camera.startLiveView(imageSize: size, compression: compression)
            appliedStream = (size, compression)
            appendLog("live view size \(size), compression \(compression)")
            reconcileStreamSettings()
        } catch {
            appendLog("live view didn't start: \(describe(error))")
            feed.status = "Live view didn't start. Reconnecting…"
            linkLost("live view didn't start")
        }
    }

    /// Restarts live view when the size or detail no longer matches the operator's choice.
    private func reconcileStreamSettings() {
        guard let camera, let applied = appliedStream, !restartingLiveView else { return }
        let size = streamPreset.imageSize
        let compression = qualityBias.compression
        guard applied.size != size || applied.compression != compression else { return }
        appendLog("restarting live view for size \(size), compression \(compression)")
        restartLiveView(camera)
    }

    private func restartLiveView(_ camera: NikonCamera) {
        guard !restartingLiveView else { return }
        restartingLiveView = true
        appliedStream = nil
        Task { [weak self] in
            await camera.stopLiveView()
            try? await Task.sleep(for: .milliseconds(300))
            await self?.startLiveView(camera)
            self?.restartingLiveView = false
        }
    }

    /// Full rate while the picture shows; four frames a second for the header while hidden.
    private func applyFramePace() {
        guard let camera else { return }
        let interval = pictureHidden ? 0.25 : 1.0 / 60
        Task { await camera.setMinimumFrameInterval(interval) }
    }

    private func startFrames(_ camera: NikonCamera) {
        frameTask?.cancel()
        frameTask = Task { [weak self] in
            for await frame in camera.frames {
                guard let self, self.camera === camera else { return }
                self.consume(frame)
            }
        }
    }

    private func startUpdates(_ camera: NikonCamera) {
        updateTask?.cancel()
        updateTask = Task { [weak self] in
            for await update in camera.updates {
                guard let self, self.camera === camera else { return }
                self.handle(update, from: camera)
            }
            // The stream ends when the link closes. Unless the operator disconnected, that is a
            // lost link.
            guard let self, self.camera === camera else { return }
            self.linkLost("the camera closed the connection")
        }
    }

    /// Card space every 10 s, at most one read at a time.
    private func startStorageRefresh(_ camera: NikonCamera) {
        storageTask?.cancel()
        storageTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self, self.camera === camera, !Task.isCancelled else { return }
                await self.refreshCards(on: camera)
            }
        }
    }

    func refreshCards(on camera: NikonCamera) async {
        guard let found = try? await camera.session.cards(), self.camera === camera else { return }
        let slots = found.map { CardSlot(storageID: $0.id, info: $0.info) }
        if slots != cards { cards = slots }
        if !cardsRead { cardsRead = true }
        let stillFull = fullStorageIDs.filter { id in
            slots.first { $0.storageID == id }.map { $0.info.freeSpaceInBytes < OnSetWarnings.fullBytes } ?? false
        }
        if stillFull != fullStorageIDs { fullStorageIDs = stillFull }
    }

    /// The operator's Disconnect. Ends live view and sends CloseSession so the camera frees its
    /// connection slot at once. It never stops a recording in progress.
    func disconnect() async {
        // An open shutter is closed before the link goes.
        await photo.finishBeforeClosing()
        userDisconnecting = true
        connectTask?.cancel()
        connectTask = nil
        isConnected = false
        let camera = self.camera
        retireTasks()
        self.camera = nil
        await camera?.close()
        resetCameraState()
        phase = .idle
    }

    private func retireTasks() {
        frameTask?.cancel()
        updateTask?.cancel()
        storageTask?.cancel()
        workTask?.cancel()
        frameTask = nil
        updateTask = nil
        storageTask = nil
        workTask = nil
    }

    /// The link died or wedged: release the camera, then reconnect on the saved profile. Never
    /// re-pairs and never sends a record command.
    private func linkLost(_ reason: String) {
        guard !userDisconnecting, let host = currentHost, let camera else { return }
        appendLog("link lost: \(reason)")
        retireTasks()
        self.camera = nil
        isConnected = false
        feed.status = "Reconnecting…"
        connectTask?.cancel()
        connectTask = Task { [weak self] in
            await camera.close()
            await self?.reconnect(host: host, reason: reason)
            self?.connectTask = nil
        }
    }

    private func reconnect(host: String, reason: String) async {
        if Self.isUSBHostKey(host) {
            await reconnectUSB(hostKey: host, reason: reason)
            return
        }
        for attempt in 1...3 {
            guard !Task.isCancelled, !userDisconnecting else { return }
            phase = .reconnecting("Lost the camera (\(reason)). Reconnecting, attempt \(attempt) of 3…")
            // Spacing covers the ZR's slot release after a close.
            try? await Task.sleep(for: .seconds(Double(attempt) * 2))
            guard !Task.isCancelled, !userDisconnecting else { return }
            do {
                let camera = try await establishWiFi(host: host, pairing: nil)
                guard !Task.isCancelled, !userDisconnecting else {
                    await camera.close()
                    return
                }
                resetCameraState()
                await attach(camera, host: host)
                return
            } catch {
                appendLog("reconnect \(attempt) failed: \(describe(error))")
                if Self.isBusy(error) {
                    resetCameraState()
                    phase = .failed(failureMessage(error, host: host))
                    return
                }
            }
        }
        guard !userDisconnecting else { return }
        resetCameraState()
        phase = .failed("Lost the camera (\(reason)) and couldn't reconnect. Check the Wi-Fi connection, then press Connect.")
    }

    private func resetCameraState() {
        isConnected = false
        readings = NikonReadings()
        isRecording = nil
        recordPending = false
        cards = []
        cardsRead = false
        fullStorageIDs = []
        recordRefused = false
        identity = nil
        choices = [:]
        ranges = [:]
        pendingWrites = []
        pendingFocusCommands = []
        pendingFocusPoint = nil
        focusCommandPending = false
        pendingToolCommands = []
        toolPending = false
        isSimulatorLink = false
        frameTimes = []
        lastFrameAt = nil
        appliedStream = nil
        restartingLiveView = false
        lastOrientation = nil
        monitor.setCameraTone(nil)
        pictures.reset()
        feed.reset()
        cameraMenu.reset()
        tileSettings.reset()
        cardBrowser.reset()
        photo.reset()
    }

    // MARK: From the camera

    private func consume(_ frame: NikonLiveViewFrame) {
        let now = Date()
        let header = frame.header
        if !pictureHidden {
            frameSequence &+= 1
            switch pictures.submit(jpeg: frame.jpeg, sequence: frameSequence) {
            case .shown(let image):
                feed.image = image
                shownSequence = frameSequence
            case .processing, .unreadable:
                break
            }
        }
        if lastFrameAt == nil {
            feed.status = nil
            if let since = remoteControlAt {
                appendLog(String(format: "first picture %.2f s after the camera accepted remote control", now.timeIntervalSince(since)))
                remoteControlAt = nil
            }
        }
        lastFrameAt = now
        frameTimes.append(now)
        frameTimes.removeAll { now.timeIntervalSince($0) > 2 }
        feed.framesPerSecond = Double(frameTimes.count) / 2

        if let rotation = header.rotation, rotation != lastOrientation {
            lastOrientation = rotation
            feed.cameraRotation = rotation
            appendLog("camera orientation: \(rotation.label) (header \(rotation.rawValue))")
        }
        let overlay = AFOverlay(
            width: header.wholeWidth, height: header.wholeHeight, boxes: header.boxes,
            selected: header.selectedBox, inFocus: header.inFocus, tracking: header.trackingActive)
        if overlay != feed.focus { feed.focus = overlay }
        let level = header.roll.map { LevelReading(signedRoll: $0 > 180 ? $0 - 360 : $0) }
        if level != feed.level { feed.level = level }
        if header.audio != feed.sound { feed.sound = header.audio }
        let timecode = header.timecode.map(\.description)
        if timecode != feed.timecode { feed.timecode = timecode }
        if let recording = header.isRecording { setRecording(recording) }
    }

    private func handle(_ update: NikonCameraUpdate, from camera: NikonCamera) {
        switch update {
        case .propertyChanged(let code, let data):
            apply(code, data)
        case .event(let event):
            handle(event, from: camera)
        case .liveViewStalled(let reason):
            appendLog("live view stalled: \(reason)")
            feed.status = "Live view stalled. Restarting…"
            restartLiveView(camera)
        case .liveViewResumed:
            if feed.status?.hasPrefix("Live view stalled") == true { feed.status = nil }
        case .linkLost(let reason):
            linkLost(reason)
        }
    }

    private func handle(_ event: PTPEvent, from camera: NikonCamera) {
        switch event.code {
        case .movieRecordStarted:
            setRecording(true)
            cardBrowser.recordingStarted()
        case .movieRecordComplete:
            setRecording(false)
        case .storeFull:
            if let id = event.parameters.first { fullStorageIDs.insert(id) }
            appendLog("the camera reported a full card")
        case .movieRecordInterrupted:
            setRecording(false)
            // Nikon doesn't publish what the codes mean, so the code is shown as the camera sent it.
            let code = event.parameters.first.map { String(format: "0x%X", $0) } ?? "none"
            notice = "The camera stopped recording on its own (code \(code)). Check its screen for the reason."
            appendLog("recording interrupted by the camera, code \(code)")
        default:
            cardBrowser.handle(event)
            if event.code == .objectAdded, let handle = event.parameters.first { photo.objectAdded(handle) }
        }
    }

    func apply(_ code: PTPPropertyCode, _ data: Data) {
        let before = readings
        readings.apply(code, data)
        guard let camera else { return }
        if tileSettings.tracks(code) { Task { await tileSettings.refresh(code, on: camera) } }
        if readings.whiteBalanceRaw != before.whiteBalanceRaw, before.whiteBalanceRaw != nil {
            Task { await readWhiteBalanceTune(on: camera) }
        }
        // A switch of shutter circuit, codec or format changes what the camera offers.
        if code == NikonCode.shutterMode, readings.shutterMode != before.shutterMode, before.shutterMode != nil {
            let other = readings.shutterMode == .speed ? NikonCode.movieShutterSpeed : NikonCode.shutterAngle
            Task { await describe(other, on: camera) }
        }
        if code == NikonCode.fileType, readings.fileType != before.fileType, before.fileType != nil {
            Task {
                await describe(NikonCode.screenSize, on: camera)
                if let tone = readings.fileType?.toneProperty { await describe(tone, on: camera) }
            }
        }
        // The shutter speeds a body offers depend on the frame rate.
        if code == NikonCode.screenSize, let rate = readings.screenSize?.framesPerSecond,
            let before = before.screenSize?.framesPerSecond, rate != before
        {
            let shutter = readings.shutterMode == .speed ? NikonCode.movieShutterSpeed : NikonCode.shutterAngle
            Task { await describe(shutter, on: camera) }
        }
        if code == NikonCode.fileType || NikonCode.tones.contains(code) {
            monitor.setCameraTone(readings.tone?.cameraTone)
        }
        if code == NikonCode.liveViewSelector, readings.isVideoMode != before.isVideoMode {
            photo.modeChanged(on: camera)
        }
    }

    private func readWhiteBalanceTune(on camera: NikonCamera) async {
        guard let mode = readings.whiteBalanceRaw, let code = NikonWhiteBalance.movieTuneProperty(forMode: mode),
            let data = try? await camera.session.rawValue(of: code), self.camera === camera
        else { return }
        readings.apply(code, data)
    }

    private func setRecording(_ recording: Bool) {
        guard isRecording != recording else { return }
        isRecording = recording
        if recording { recordRefused = false }
    }

    // MARK: Operator commands

    /// Explicit start or stop from the camera-reported state, never a blind toggle.
    func toggleRecording() {
        guard let camera, !recordPending else { return }
        let start = !(isRecording ?? false)
        recordPending = true
        Task { [weak self] in
            do {
                if start {
                    // The camera's own zoom goes back to the whole frame before it rolls.
                    await self?.restCameraZoom(on: camera)
                    try await camera.startRecording()
                } else {
                    try await camera.stopRecording()
                }
                guard let self, self.camera === camera else { return }
                // Bodies whose header carries no record flag: the camera's OK is the report.
                self.setRecording(start)
            } catch {
                if start { self?.recordRefused = true }
                self?.notice = start ? "The camera refused to start recording." : "The camera refused to stop recording."
                self?.appendLog("record \(start ? "start" : "stop") refused: \(self?.describe(error) ?? "")")
            }
            self?.recordPending = false
        }
    }

    /// Queues one property write, replacing an older write to the same property that hasn't gone
    /// out yet, so only the last choice is sent.
    func enqueue(_ code: PTPPropertyCode, _ value: PTPValue) {
        guard camera != nil else { return }
        pendingWrites.removeAll { $0.code == code }
        pendingWrites.append((code, value))
        runWork()
    }

    /// Queues writes that must reach the camera in this order, such as a non-CPU lens number and
    /// then the data stored under it. Unlike ``enqueue(_:_:)`` nothing already queued is replaced.
    func enqueueInOrder(_ writes: [(PTPPropertyCode, PTPValue)]) {
        guard camera != nil else { return }
        pendingWrites.append(contentsOf: writes.map { (code: $0.0, value: $0.1) })
        runWork()
    }

    /// After a preset: re-reads what the readouts and menus show, since many values moved at once.
    func rereadAfterPreset(_ camera: NikonCamera) async {
        guard self.camera === camera else { return }
        for code in Self.watchedCodes where identity?.supports(code) ?? true {
            if let data = try? await camera.session.rawValue(of: code), self.camera === camera { apply(code, data) }
        }
        for code in Self.describedCodes where identity?.supports(code) ?? true {
            await describe(code, on: camera)
        }
        await readWhiteBalanceTune(on: camera)
    }

    // MARK: Camera-side zoom

    /// The camera's own live-view zoom steps (0xD1BD), magnifying real sensor pixels. The first
    /// step the camera lists is taken as the whole frame. Parameters unverified on a real ZR.
    var cameraZoomChoices: [NikonChoice] { choices[NikonCode.liveViewZoom] ?? [] }

    var cameraZoom: PTPValue? {
        guard let data = readings.raw[NikonCode.liveViewZoom], !data.isEmpty else { return nil }
        return .unsigned(UInt64(data[data.startIndex]))
    }

    var isCameraZoomed: Bool {
        guard let rest = cameraZoomChoices.first?.value, let cameraZoom else { return false }
        return !cameraZoom.sameNumber(as: rest)
    }

    func setCameraZoom(_ value: PTPValue) {
        enqueue(NikonCode.liveViewZoom, value)
    }

    private func restCameraZoom(on camera: NikonCamera) async {
        guard let rest = cameraZoomChoices.first?.value,
            let current = try? await camera.session.value(of: NikonCode.liveViewZoom),
            !current.sameNumber(as: rest)
        else { return }
        do {
            try await camera.session.set(NikonCode.liveViewZoom, to: rest)
            if let data = try? await camera.session.rawValue(of: NikonCode.liveViewZoom) {
                apply(NikonCode.liveViewZoom, data)
            }
            appendLog("camera zoom set back to the whole frame before recording")
        } catch {
            appendLog("couldn't set the camera zoom back before recording: \(describe(error))")
        }
    }

    /// Queues the camera's own choice labelled `label` for `code`.
    func choose(_ label: String, for code: PTPPropertyCode) {
        guard let choice = choices[code]?.first(where: { $0.label == label }) else {
            notice = "\(label) isn't a value this camera offers."
            return
        }
        enqueue(code, choice.value)
    }

    /// Sends queued focus commands and writes, one at a time, on one task.
    func runWork() {
        guard workTask == nil, let camera else { return }
        workTask = Task { [weak self] in
            while let self, self.camera === camera, !Task.isCancelled {
                if let point = self.pendingFocusPoint {
                    self.pendingFocusPoint = nil
                    await self.moveFocus(to: point, on: camera)
                } else if !self.pendingFocusCommands.isEmpty {
                    let command = self.pendingFocusCommands.removeFirst()
                    await self.run(command, on: camera)
                    self.focusCommandPending = !self.pendingFocusCommands.isEmpty
                } else if !self.pendingToolCommands.isEmpty {
                    let command = self.pendingToolCommands.removeFirst()
                    await self.runTool(command, on: camera)
                    self.toolPending = !self.pendingToolCommands.isEmpty
                } else if !self.pendingWrites.isEmpty {
                    let write = self.pendingWrites.removeFirst()
                    await self.write(write.code, write.value, on: camera)
                } else {
                    break
                }
            }
            self?.workTask = nil
        }
    }

    /// Writes one value, checked against the camera's descriptor, then reads it back.
    private func write(_ code: PTPPropertyCode, _ value: PTPValue, on camera: NikonCamera) async {
        do {
            try await camera.session.set(code, to: value)
        } catch PTPSessionError.refused(let operation, let response)
            where operation == .getDevicePropDesc || operation == .getDevicePropDescEx
        {
            // No descriptor for this property: send it as the width the camera reported it in.
            guard let width = readings.raw[code]?.count, (1...8).contains(width),
                let number = value.uint64Value ?? value.int64Value.map({ UInt64(bitPattern: $0) })
            else {
                notice = "The camera didn't describe \(NikonSettingCatalogue.name(for: code)) (\(response)), so nothing was sent."
                return
            }
            var bytes = Data()
            for index in 0..<width { bytes.append(UInt8(truncatingIfNeeded: number >> (8 * UInt64(index)))) }
            do {
                try await camera.session.setRaw(code, bytes)
            } catch {
                notice = "The camera refused that change: \(describe(error))"
                return
            }
        } catch PTPSessionError.valueNotAllowed {
            notice = "The camera doesn't offer that value for \(NikonSettingCatalogue.name(for: code)) right now."
            return
        } catch PTPSessionError.notWritable {
            notice = "The camera won't change \(NikonSettingCatalogue.name(for: code)) in its current mode."
            return
        } catch {
            notice = "The camera refused that change: \(describe(error))"
            return
        }
        if let data = try? await camera.session.rawValue(of: code), self.camera === camera {
            apply(code, data)
            await camera.flag(code)
        }
        await cameraMenu.refresh(code, on: camera)
        await tileSettings.refresh(code, on: camera)
        if NikonWhiteBalance.movieTuneProperties.contains(code) || code == NikonCode.movieWhiteBalance {
            await readWhiteBalanceTune(on: camera)
        }
    }

    /// Turns the picture a quarter turn from where it is now, leaving Auto for a fixed angle.
    func rotatePreview(clockwise: Bool) {
        let current = previewRotation.quarterTurns(camera: feed.cameraRotation)
        previewRotation = .manual(quarterTurns: current + (clockwise ? 1 : -1))
    }

    func toggleSidebar() {
        sidebarVisible.toggle()
    }

    // MARK: Focus

    /// `point` is in the camera's own (unrotated) picture, 0...1 on each axis.
    func focus(atNormalized point: CGPoint) {
        guard let focus = feed.focus, focus.width > 0, focus.height > 0 else {
            notice = "Waiting for the camera's AF data before tap-to-focus works."
            return
        }
        let x = min(max(point.x, 0), 1) * Double(focus.width)
        let y = min(max(point.y, 0), 1) * Double(focus.height)
        pendingFocusPoint = (Int(x.rounded()), Int(y.rounded()))
        runWork()
    }

    /// Moves the AF point, then focuses once in AF-S. AF-C and AF-F chase the new point on their
    /// own; MF has nothing to drive.
    private func moveFocus(to point: (x: Int, y: Int), on camera: NikonCamera) async {
        do {
            try await camera.moveAFPoint(x: point.x, y: point.y)
            if readings.focusMode == "AF-S" {
                _ = try await camera.autofocus()
            }
        } catch {
            notice = "The camera rejected the focus point: \(describe(error))"
        }
    }

    var manualFocusEligibility: FocusDriveEligibility {
        switch readings.focusMode {
        case "AF-S", "AF-C": .drivable
        case "AF-F": .blockedByContinuousAF
        default: .unavailable
        }
    }

    var isTrackingSubject: Bool {
        feed.focus?.tracking == true || readings.afArea == "Subject-tracking AF"
    }

    func send(_ command: FocusCommand) {
        guard camera != nil else { return }
        if case .drive = command, manualFocusEligibility != .drivable {
            notice =
                manualFocusEligibility == .blockedByContinuousAF
                ? "In AF-F the camera keeps refocusing, so a focus drive wouldn't stick. Switch to AF-S or AF-C."
                : "In MF the lens's focus ring owns focus."
            return
        }
        // A new drive replaces drives still waiting: the newest press is what the operator wants.
        if case .drive = command {
            pendingFocusCommands.removeAll { if case .drive = $0 { true } else { false } }
        }
        pendingFocusCommands.append(command)
        focusCommandPending = true
        runWork()
    }

    private func run(_ command: FocusCommand, on camera: NikonCamera) async {
        switch command {
        case .drive(let towardNear, let pulses):
            do {
                switch try await camera.driveFocus(towardNear ? .near : .far, pulses: Int(pulses)) {
                case .moved:
                    break
                case .endOfTravel:
                    notice = towardNear ? "The lens is at its closest focus." : "The lens is at infinity."
                case .stepTooSmall:
                    notice = "That step is too small for this lens. Try a larger one."
                case .cancelled:
                    notice = "The lens was still moving, so the drive was stopped."
                case .refused(let response):
                    notice = "The camera didn't drive focus (\(response)). It may still be focusing; try again."
                }
            } catch {
                notice = "The camera didn't drive focus: \(describe(error))"
            }
        case .autofocus:
            do {
                _ = try await camera.autofocus()
            } catch {
                notice = "The camera didn't autofocus: \(describe(error))"
            }
        case .cancelAutofocus:
            try? await camera.cancelAutofocus()
        case .endTracking:
            do {
                try await camera.endTracking()
            } catch {
                notice = "The camera didn't end tracking: \(describe(error))"
            }
        }
    }

    // MARK: Helpers

    func appendLog(_ line: String) {
        let stamp = Self.logTime.string(from: Date())
        log.append("\(stamp)  \(line)")
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }

    private static let logTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }

    /// The camera refused the saved profile, hung up right after the app-control switch, or
    /// rejected the initiator: pair again.
    static func isSavedProfileUnavailable(_ error: Error) -> Bool {
        if let cameraError = error as? NikonCameraError, cameraError == .needsPairing { return true }
        switch error as? PTPTransportError {
        case .closed?, .initRefused(reason: 1)?: return true
        default: return false
        }
    }

    /// The camera holds a connection to another device (InitFail reason 2).
    static func isBusy(_ error: Error) -> Bool {
        if case PTPTransportError.initRefused(reason: 2) = error { return true }
        return false
    }

    /// Failures worth one quiet retry: the link hiccuped, the camera was not refusing.
    static func isTransient(_ error: Error) -> Bool {
        switch error as? PTPTransportError {
        case .timedOut?, .closed?, .unexpectedPacket?: return true
        default: return false
        }
    }

    /// The dial reached nobody: no route, host down or the connect deadline. A refused
    /// connection proves the host is up, so dialling again cannot help.
    static func isUnanswered(_ error: Error) -> Bool {
        switch error as? PTPTransportError {
        case .timedOut?:
            return true
        case .connectionFailed(let text)?:
            let lowered = text.lowercased()
            return !lowered.contains("refused") && !isPermissionText(lowered)
        default:
            return false
        }
    }

    private static func isPermissionText(_ lowered: String) -> Bool {
        lowered.contains("denied") || lowered.contains("prohibited") || lowered.contains("not permitted")
            || lowered.contains("-65570")
    }

    private func failureMessage(_ error: Error, host: String) -> String {
        if Self.isBusy(error) {
            return "The camera is connected to another device (a phone or another computer). Disconnect it there, then try again."
        }
        if error is CameraDidNotAnswer {
            return "No camera answered at \(host). Make sure this Mac is on the camera's Wi-Fi (or the same network as the camera) and that Connect to computer is on."
        }
        if let cameraError = error as? NikonCameraError {
            switch cameraError {
            case .pairingDeclined: return "Pairing was declined."
            case .pairingTimedOut: return "The camera didn't confirm pairing in time. Press OK on the camera when it shows the code, then try again."
            case .pairingUnavailable, .needsPairing:
                return "The camera didn't recognize this Mac. On the camera, open Network menu → Connect to computer, choose or create a profile, then connect again."
            default: break
            }
        }
        switch error as? PTPTransportError {
        case .initRefused(reason: 1)?:
            return "The camera didn't recognize this Mac. On the camera, open Network menu → Connect to computer, choose or create a profile, then connect again."
        case .connectionFailed(let text)? where Self.isPermissionText(text.lowercased()):
            return "macOS blocked local network access. Open System Settings → Privacy & Security → Local Network and turn on \(AppInfo.name), then try again."
        case .connectionFailed?, .timedOut?:
            return "Couldn't reach a camera at \(host). Make sure this Mac is on the camera's Wi-Fi (or the same network as the camera) and that Connect to computer is on. (\(describe(error)))"
        default:
            return describe(error)
        }
    }
}
