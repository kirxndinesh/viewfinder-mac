import AppKit
import Foundation
import ImageIO
import OpenCineCore
import OpenCineMedia
import OpenCineNikon

// The Mac shell around OpenCine's Nikon stack.
//
// Wire behavior is OpenCine's, unchanged: `NativeCameraSession` does the PTP-IP handshake,
// pairing and every transaction; `NikonMonitorRuntime` owns the live-view pump, keep-alive, the
// event channel and the safe point where commands go out between frames. This file only decides
// when to connect, what to show, and which commands the operator queued. The connect, pairing,
// safe-point and polling sequences mirror OpenZCine's iOS app (`ios/Runner/NativeAppRoot.swift`).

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
}

/// Per-frame values, kept apart from the controls so the sidebar does not redraw at frame rate.
@MainActor
final class LiveFeed: ObservableObject {
    @Published var image: CGImage?
    @Published var focus: PTPLiveViewFocusInfo?
    @Published var timecode: String?
    @Published var framesPerSecond: Double = 0
    @Published var status: String?
    /// How the camera says it is held (live-view header byte 839). Drives the Auto rotation.
    @Published var cameraRotation: PTPLiveViewRotation = .landscape
    /// The latest histogram / waveform / parade / vectorscope sample, while any scope is on.
    @Published var scopes: ScopeAssistBundle?

    func reset() {
        image = nil
        focus = nil
        timecode = nil
        framesPerSecond = 0
        status = nil
        cameraRotation = .landscape
        scopes = nil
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
    func quarterTurns(camera: PTPLiveViewRotation) -> Int {
        switch self {
        case .auto:
            // OpenCine's own mapping from the body's orientation to a display rotation.
            let turns = Int((camera.displayDegreesClockwise / 90).rounded())
            return ((turns % 4) + 4) % 4
        case .none: return 0
        case .right: return 1
        case .upsideDown: return 2
        case .left: return 3
        }
    }

    static func manual(quarterTurns: Int) -> PreviewRotation {
        [.none, .right, .upsideDown, .left][((quarterTurns % 4) + 4) % 4]
    }
}

extension PTPLiveViewRotation {
    var label: String {
        switch self {
        case .landscape: "landscape"
        case .portraitGripUp: "vertical, grip up"
        case .portraitGripDown: "vertical, grip down"
        case .upsideDown: "upside down"
        }
    }
}

/// Whether the camera's pairing challenge arrived during one establishment attempt.
private final class PairingFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var acceptedValue = false
    private var pinValue: String?

    func accept(pin: String?) {
        lock.lock()
        acceptedValue = true
        pinValue = pin
        lock.unlock()
    }

    var accepted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return acceptedValue
    }

    var pin: String? {
        lock.lock()
        defer { lock.unlock() }
        return pinValue
    }
}

@MainActor
final class CameraController: ObservableObject {
    static let shared = CameraController()

    // MARK: Published state

    @Published private(set) var phase: ConnectionPhase = .idle
    @Published private(set) var isConnected = false
    @Published private(set) var discovered: [DiscoveredCamera] = []
    @Published private(set) var isSearching = false
    @Published var manualHost: String =
        UserDefaults.standard.string(forKey: "lastHost") ?? "192.168.1.1"
    @Published private(set) var properties = PTPCameraPropertySnapshot()
    @Published private(set) var isRecording: Bool?
    @Published private(set) var recordPending = false
    @Published private(set) var storage: PTPStorageInfo?
    @Published private(set) var identity: NativeCameraIdentity?
    @Published private(set) var advertised: [PTPPropertyCode: [String]] = [:]
    @Published private(set) var apertureOptions: [String] = []
    @Published var notice: String?
    @Published private(set) var log: [String] = []
    /// Nikon cameras plugged into this Mac's USB ports.
    @Published private(set) var usbCameras: [USBCameraEntry] = []
    /// How the current (or last attempted) connection reaches the camera.
    @Published private(set) var linkKind: CameraTransportKind = .ptpIP
    @Published var streamPreset: LiveViewStreamPreset =
        LiveViewStreamPreset(rawValue: UserDefaults.standard.string(forKey: "streamPreset") ?? "")
        ?? .balanced
    {
        didSet {
            UserDefaults.standard.set(streamPreset.rawValue, forKey: streamKey("streamPreset"))
            reconcileStreamSettings()
        }
    }
    @Published var qualityBias: LiveViewQualityBias =
        LiveViewQualityBias(rawValue: UserDefaults.standard.string(forKey: "qualityBias") ?? "")
        ?? .balanced
    {
        didSet {
            UserDefaults.standard.set(qualityBias.rawValue, forKey: streamKey("qualityBias"))
            reconcileStreamSettings()
        }
    }
    /// On-screen rotation of the live picture. Display only: nothing is sent to the camera.
    /// Defaults to Auto: a ZR held vertically (grip down) reports it and comes out upright.
    @Published var previewRotation: PreviewRotation =
        PreviewRotation(rawValue: UserDefaults.standard.string(forKey: "previewRotation") ?? "")
        ?? .auto
    {
        didSet { UserDefaults.standard.set(previewRotation.rawValue, forKey: "previewRotation") }
    }
    /// Whether the controls sidebar is showing. Hidden, the picture gets the whole window.
    @Published var sidebarVisible = UserDefaults.standard.object(forKey: "sidebarVisible") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sidebarVisible, forKey: "sidebarVisible") }
    }
    /// Stops the picture stream but keeps the control link (the runtime's "covered" demand).
    @Published var pictureHidden = false {
        didSet { if !pictureHidden { reconcileStreamSettings() } }
    }

    let feed = LiveFeed()
    /// LUT, peaking, zebras, false color, scopes and guides. Display only.
    let monitor = MonitorSettings()

    // MARK: Private state

    private var session: NativeCameraSession?
    private var runtime: NikonMonitorRuntime?
    private var connectTask: Task<Void, Never>?
    private var currentHost: String?
    /// The USB camera's own name, for labels (its host key is an opaque device ID).
    private var currentUSBName: String?
    private var userDisconnecting = false
    private var pairedHosts = Set(UserDefaults.standard.stringArray(forKey: "pairedHosts") ?? [])

    private var announced = CameraAnnouncedPropertyQueue()
    private var pollIndex = 0
    private var lastStorageRead: Date?
    private var pendingFocusPoint: (x: UInt32, y: UInt32)?
    private var afSettlePolls = 0
    private var pendingWrites: [PTPCameraPropertyWrite] = []
    private var frameTimes: [Date] = []
    private var lastFrameAt: Date?
    private var headerReportsRecording = false
    /// The live-view size and compression the running stream was configured with. The pump only
    /// sends these when live view starts, so a change restarts the preview (as OpenZCine does).
    private var appliedStream: (size: UInt8, compression: UInt8)?
    /// The movie file type exactly as the camera reported it (0xD0AF). The snapshot keeps only
    /// its label, and the codec's tone property is looked up from the raw value.
    private var rawFileType: UInt32?
    private lazy var assists = AssistRenderer { [weak self] output in self?.receiveAssist(output) }
    private var frameSequence: UInt64 = 0
    /// The newest frame on screen, so a processed frame that finishes late never replaces it.
    private var shownSequence: UInt64 = 0
    private var lastScopeSample = Date.distantPast

    private init() {
        PTPIPTransport.connectionLog = { line in
            Task { @MainActor in CameraController.shared.appendLog(line) }
        }
        MacUSBCameraBrowser.shared.onLog = { line in
            Task { @MainActor in CameraController.shared.appendLog(line) }
        }
        MacUSBCameraBrowser.shared.onChange = {
            Task { @MainActor in CameraController.shared.refreshUSBCameras() }
        }
    }

    var hasSession: Bool { session != nil || connectTask != nil }
    var isWorking: Bool { connectTask != nil }
    var currentHostLabel: String {
        if let currentHost, DiscoveredCamera.isUSBHostKey(currentHost) { return "USB-C" }
        return currentHost ?? manualHost
    }

    /// The heading while a connection is being made.
    var connectingTitle: String {
        if let currentHost, DiscoveredCamera.isUSBHostKey(currentHost) {
            return "Connecting to \(currentUSBName ?? "the camera") over USB-C"
        }
        return "Connecting to \(currentHostLabel)"
    }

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
            LiveViewStreamPreset(rawValue: defaults.string(forKey: streamKey("streamPreset")) ?? "")
            ?? (usb ? .quality : .balanced)
        qualityBias =
            LiveViewQualityBias(rawValue: defaults.string(forKey: streamKey("qualityBias")) ?? "")
            ?? (usb ? .detail : .balanced)
    }

    // MARK: Discovery

    /// One passive Bonjour browse for `_ptp._tcp`, which a Z body advertises when it has joined
    /// the same network as this Mac (router or hotspot). Sends nothing to any camera. See
    /// `BonjourCameraSearch` for why this doesn't use OpenCine's own Bonjour source.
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

    // MARK: Connect

    func connect(to rawHost: String) {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, connectTask == nil, session == nil else { return }
        UserDefaults.standard.set(host, forKey: "lastHost")
        manualHost = host
        currentHost = host
        currentUSBName = nil
        linkKind = .ptpIP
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
        guard let currentHost, DiscoveredCamera.isUSBHostKey(currentHost) else {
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

    // MARK: USB-C

    /// The same connection RED Control, ZineControl and Parallax Monitor make over a cable: the
    /// camera's USB set to MTP/PTP, and the PTP remote-control session that otherwise runs over
    /// Wi-Fi, carried by ImageCaptureCore instead. Recording works, unlike USB streaming.

    static let usbUnpluggedMessage =
        "No camera on USB-C. Plug the camera into this Mac with a USB-C data cable, set the camera's Network menu → USB to MTP/PTP, then connect."

    /// Starts watching this Mac's USB ports for Nikon cameras. Call once the window is up.
    func startUSBWatch() {
        MacUSBCameraBrowser.shared.start()
        refreshUSBCameras()
    }

    func refreshUSBCameras() {
        usbCameras = MacUSBCameraBrowser.shared.attachedCameras()
    }

    func connectUSB(_ camera: USBCameraEntry) {
        guard connectTask == nil, session == nil else { return }
        currentHost = camera.id
        currentUSBName = camera.name
        linkKind = .usb
        userDisconnecting = false
        notice = nil
        connectTask = Task { [weak self] in
            await self?.runUSBConnect(hostKey: camera.id)
            self?.connectTask = nil
        }
    }

    private func runUSBConnect(hostKey: String) async {
        phase = .connecting(usbProgressMessage(hostKey: hostKey))
        do {
            let session = try await openUSBSession(hostKey: hostKey)
            if Task.isCancelled || userDisconnecting {
                await session.shutdown()
                phase = .idle
                return
            }
            attach(session, host: hostKey)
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

    /// Opens a remote-control session over USB-C: ImageCaptureCore's session first, then
    /// OpenCine's handshake on top of it, with no pairing (a cable needs none). A first attempt
    /// that fails on a session left over from an earlier connect is retried once on a fresh
    /// session, as OpenCine's iPhone app does.
    private func openUSBSession(hostKey: String) async throws -> NativeCameraSession {
        let diagnostics: @Sendable (String) -> Void = { line in
            Task { @MainActor in CameraController.shared.appendLog(line) }
        }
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
                return try await NativeCameraSession.establish(
                    transport: transport, host: hostKey, cameraName: device.name,
                    requestPairing: false, onEstablishmentDiagnostic: diagnostics)
            } catch {
                transport.close()
                attempt += 1
                guard attempt < 2, !Task.isCancelled, !(error is CancellationError) else {
                    throw error
                }
                appendLog("usb: trying again on a fresh session after: \(describe(error))")
            }
        }
    }

    private func usbProgressMessage(hostKey: String) -> String {
        guard
            let camera = MacUSBCameraBrowser.shared.attachedCameras().first(where: { $0.id == hostKey })
        else { return "Waiting for the camera…" }
        if (1...99).contains(camera.cardScanPercent) {
            return "macOS is reading the camera's memory card (\(camera.cardScanPercent)%). It does this once each time the cable goes in; a full card takes longest."
        }
        return camera.sessionReady ? "Starting remote control…" : "Opening the camera…"
    }

    private func usbFailureMessage(_ error: Error) -> String {
        if error is USBLinkError { return Self.usbUnpluggedMessage }
        if NativeCameraSession.isBusyEstablishFailure(error) {
            return "The camera is connected to another device (a phone or another computer). Disconnect it there, then try again."
        }
        if let sessionError = error as? NativeCameraSessionError {
            switch sessionError {
            case .timeout:
                return "The camera didn't answer over USB-C. Check that its Network menu → USB is set to MTP/PTP (not USB streaming or iPhone), quit Photos or Image Capture if either opened, then try again. (\(describe(error)))"
            case .connectionClosed:
                return "The USB-C connection closed. Use a data cable (not a charge-only one), plug it in firmly, then try again."
            default:
                break
            }
        }
        return "Couldn't control the camera over USB-C: \(describe(error)). Check that the camera's Network menu → USB is set to MTP/PTP, then try again."
    }

    private func reconnectUSB(hostKey: String, reason: String) async {
        for attempt in 1...3 {
            guard !Task.isCancelled, !userDisconnecting else { return }
            phase = .reconnecting(
                "Lost the camera on USB-C (\(reason)). Reconnecting, attempt \(attempt) of 3…")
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
                let session = try await openUSBSession(hostKey: key)
                guard !Task.isCancelled, !userDisconnecting else {
                    await session.shutdown()
                    return
                }
                currentHost = key
                resetCameraState()
                attach(session, host: key)
                return
            } catch {
                appendLog("usb reconnect \(attempt) failed: \(describe(error))")
            }
        }
        guard !userDisconnecting else { return }
        resetCameraState()
        phase = .failed(
            "Lost the camera on USB-C (\(reason)) and couldn't reconnect. Check the cable, then connect again.")
    }

    /// Forgets that this Mac was paired with `host`, so the next connect starts the camera's
    /// pairing step again.
    func forgetPairing(host: String) {
        pairedHosts.remove(host)
        savePairedHosts()
        appendLog("forgot pairing for \(host)")
    }

    var isPaired: Bool { pairedHosts.contains(manualHost.trimmingCharacters(in: .whitespaces)) }

    private func runConnect(host: String) async {
        do {
            let session = try await openSession(host: host)
            if Task.isCancelled || userDisconnecting {
                await session.shutdown()
                phase = .idle
                return
            }
            attach(session, host: host)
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

    /// A camera that knows this Mac reconnects on its saved profile; one that does not (or whose
    /// profile went stale) goes through the camera's pairing step. Same order as OpenZCine.
    private func openSession(host: String) async throws -> NativeCameraSession {
        if pairedHosts.contains(host) {
            phase = .connecting("Connecting to \(host)…")
            do {
                return try await establish(host: host, requestPairing: false)
            } catch {
                guard Self.isSavedProfileUnavailable(error) else { throw error }
                appendLog("saved profile unavailable (\(describe(error))); pairing again")
                phase = .connecting("The camera's saved profile for this Mac is out of date. Pairing again…")
            }
        }
        return try await pairAndReconnect(host: host)
    }

    private func establish(
        host: String, requestPairing: Bool,
        onPairingChallenge: NativePairingChallengeHandler? = nil
    ) async throws -> NativeCameraSession {
        let diagnostics: @Sendable (String) -> Void = { line in
            Task { @MainActor in CameraController.shared.appendLog(line) }
        }
        var attempt = 0
        while true {
            do {
                let session = try await NativeCameraSession.establish(
                    host: host,
                    guid: PTPIPInitiator.appGUID,
                    friendlyName: PTPIPInitiator.friendlyName,
                    requestPairing: requestPairing,
                    onPairingChallenge: onPairingChallenge,
                    onEstablishmentDiagnostic: diagnostics)
                return session
            } catch {
                attempt += 1
                // One silent in-place retry for the transient failures OpenCine allows it for.
                guard attempt < 2, !Task.isCancelled,
                    NativeCameraSession.isRetryableEstablishFailure(
                        error, requestPairing: requestPairing)
                else { throw error }
                appendLog("establish retry after: \(describe(error))")
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Runs the camera's pairing step, then reconnects on the new profile. The body shows a code,
    /// the operator confirms on the camera, and the body drops this first link: OpenZCine closes
    /// the pairing session and reconnects with its saved profile, and so does this.
    private func pairAndReconnect(host: String) async throws -> NativeCameraSession {
        phase = .connecting("Contacting \(host) and starting pairing…")
        let flag = PairingFlag()
        let handler: NativePairingChallengeHandler = { challenge in
            flag.accept(pin: challenge.pin)
            await MainActor.run {
                let controller = CameraController.shared
                controller.phase = .pairing(pin: challenge.pin)
                controller.appendLog(
                    "pairing challenge from \(challenge.cameraName ?? "camera"), code \(challenge.pin ?? "(none)")")
            }
            return true
        }

        do {
            let session = try await establish(
                host: host, requestPairing: true, onPairingChallenge: handler)
            if !flag.accepted {
                // The body has no pairing step (older Z bodies): this link is ready to use.
                rememberPairing(host)
                return session
            }
            await session.shutdown()
        } catch {
            guard flag.accepted else { throw error }
            appendLog("pairing link ended: \(describe(error))")
        }

        rememberPairing(host)
        phase = .awaitingCameraConfirm(pin: flag.pin)
        let deadline = Date().addingTimeInterval(120)
        var lastError: Error?
        try await Task.sleep(for: .seconds(2))
        while Date() < deadline {
            try Task.checkCancellation()
            do {
                return try await NativeCameraSession.establish(
                    host: host,
                    guid: PTPIPInitiator.appGUID,
                    friendlyName: PTPIPInitiator.friendlyName,
                    requestPairing: false)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                appendLog("waiting for the camera to confirm: \(describe(error))")
            }
            try await Task.sleep(for: .seconds(3))
        }
        throw lastError
            ?? NativeCameraSessionError.timeout("Waiting for the camera to confirm pairing")
    }

    private func rememberPairing(_ host: String) {
        pairedHosts.insert(host)
        savePairedHosts()
    }

    private func savePairedHosts() {
        UserDefaults.standard.set(Array(pairedHosts).sorted(), forKey: "pairedHosts")
    }

    // MARK: Session lifetime

    private func attach(_ session: NativeCameraSession, host: String) {
        self.session = session
        identity = session.identity
        linkKind = session.transportKind
        loadStreamSettings()
        if session.transportKind != .usb { rememberPairing(host) }
        appendLog(
            "connected over \(session.transportKind == .usb ? "USB-C" : "Wi-Fi"): "
                + "\(session.identity.manufacturer) \(session.identity.model) "
                + "fw \(session.identity.deviceVersion) [\(session.identity.establishmentSummary)]")

        let runtime = NikonMonitorRuntime(link: session)
        runtime.onReadback = { [weak self, weak runtime] write, readback in
            guard let self, let runtime, self.runtime === runtime else { return }
            if let readback {
                self.apply(write.property, readback)
                self.announced.cancel(write.property)
            } else {
                self.notice = "The camera didn't confirm the last change."
            }
        }
        runtime.onRecordQueued = { [weak self] _ in self?.recordPending = true }
        runtime.onRecordCommand = { [weak self] start, accepted in
            guard let self else { return }
            self.recordPending = false
            if !accepted {
                self.notice =
                    start
                    ? "The camera refused to start recording." : "The camera refused to stop recording."
            } else if !self.headerReportsRecording {
                // Bodies whose live-view header carries no record flag: the camera's OK is the report.
                self.setRecording(start)
            }
        }
        runtime.onClosed = { [weak self] reason in
            self?.appendLog("camera session closed (\(reason))")
        }
        self.runtime = runtime
        pushFacts()

        runtime.startEventDrain(
            receive: { [weak self] event in self?.handle(event) },
            unexpectedEnd: { [weak self] in self?.linkLost("event channel ended") })
        runtime.startKeepAlive(
            isBusy: { [weak self] in self?.framesFlowing ?? false },
            failures: { [weak self] count in
                if count > 0 { self?.appendLog("keep-alive failures: \(count)") }
            },
            recover: { [weak self] in self?.linkLost("keep-alive failed") })
        startPreview(runtime)

        isConnected = true
        phase = .connected
    }

    private var framesFlowing: Bool {
        guard let lastFrameAt else { return false }
        return Date().timeIntervalSince(lastFrameAt) < 5
    }

    /// Restarts live view when the size or detail the stream runs with no longer matches the
    /// operator's choice. Waits while the picture is hidden: unhiding reconciles.
    private func reconcileStreamSettings() {
        guard let runtime, !pictureHidden, let applied = appliedStream else { return }
        let size = streamPreset.liveViewImageSize
        let compression = qualityBias.liveViewImageCompression
        guard applied.size != size || applied.compression != compression else { return }
        // Clear first so a second change during the restart can't start another one.
        appliedStream = nil
        appendLog("restarting live view for size \(size), compression \(compression)")
        startPreview(runtime, readSettings: false)
    }

    private func startPreview(_ runtime: NikonMonitorRuntime, readSettings: Bool = true) {
        runtime.startPreview(
            bootstrap: { [weak self] in
                if readSettings { await self?.bootstrap() }
            },
            demand: { [weak self] in
                guard let self else {
                    return NikonPreviewDemand(mode: .covered, size: 0, compression: 0)
                }
                return NikonPreviewDemand(
                    mode: self.pictureHidden ? .covered : .picture,
                    size: self.streamPreset.liveViewImageSize,
                    compression: self.qualityBias.liveViewImageCompression)
            },
            consume: { [weak self] frame, delivery in
                self?.consume(frame, delivery) ?? false
            },
            safePoint: { [weak self] count, pollEveryCall in
                await self?.safePoint(frameCounter: count, pollEveryCall: pollEveryCall)
            },
            applied: { [weak self] demand in
                guard let self else { return }
                self.appliedStream = (demand.size, demand.compression)
                self.appendLog("live view size \(demand.size), compression \(demand.compression)")
                // The operator may have changed a setting while this one was being applied.
                self.reconcileStreamSettings()
            },
            resetCadence: { [weak self] in self?.frameTimes.removeAll() },
            health: { _ in },
            event: { [weak self] event in self?.previewEvent(event) })
    }

    /// The operator's Disconnect. Ends live view and sends CloseSession so the camera frees its
    /// connection slot at once. It never stops a recording in progress.
    func disconnect() async {
        userDisconnecting = true
        connectTask?.cancel()
        connectTask = nil
        // Leave the monitor at once; the camera gets EndLiveView and CloseSession right away, and
        // the background pumps take a moment more to wind down.
        isConnected = false
        if let runtime {
            self.runtime = nil
            runtime.session.close(.requested)
            await runtime.teardown?.value
        } else if let session {
            await session.shutdown()
        }
        session = nil
        resetCameraState()
        phase = .idle
    }

    /// The link died or wedged: retire the pumps, release the camera (bounded CloseSession), then
    /// reconnect on the saved profile. Never re-pairs and never sends a record command.
    private func linkLost(_ reason: String) {
        guard !userDisconnecting, let host = currentHost, let session else { return }
        appendLog("link lost: \(reason)")
        let runtime = self.runtime
        self.runtime = nil
        self.session = nil
        runtime?.recovering()
        isConnected = false
        feed.status = "Reconnecting…"
        connectTask?.cancel()
        connectTask = Task { [weak self] in
            await session.shutdown()
            await self?.reconnect(host: host, reason: reason)
            self?.connectTask = nil
        }
    }

    private func reconnect(host: String, reason: String) async {
        if DiscoveredCamera.isUSBHostKey(host) {
            await reconnectUSB(hostKey: host, reason: reason)
            return
        }
        for attempt in 1...3 {
            guard !Task.isCancelled, !userDisconnecting else { return }
            phase = .reconnecting("Lost the camera (\(reason)). Reconnecting, attempt \(attempt) of 3…")
            // Spacing covers the ZR's slot release after a close (OpenCine measures ~1.2 s).
            try? await Task.sleep(for: .seconds(Double(attempt) * 2))
            guard !Task.isCancelled, !userDisconnecting else { return }
            do {
                let session = try await establish(host: host, requestPairing: false)
                guard !Task.isCancelled, !userDisconnecting else {
                    await session.shutdown()
                    return
                }
                resetCameraState()
                attach(session, host: host)
                return
            } catch {
                appendLog("reconnect \(attempt) failed: \(describe(error))")
                if NativeCameraSession.isBusyEstablishFailure(error) {
                    resetCameraState()
                    phase = .failed(failureMessage(error, host: host))
                    return
                }
            }
        }
        guard !userDisconnecting else { return }
        resetCameraState()
        phase = .failed(
            "Lost the camera (\(reason)) and couldn't reconnect. Check the Wi-Fi connection, then press Connect.")
    }

    private func resetCameraState() {
        isConnected = false
        properties = PTPCameraPropertySnapshot()
        isRecording = nil
        recordPending = false
        storage = nil
        identity = nil
        advertised = [:]
        apertureOptions = []
        announced.removeAll()
        pollIndex = 0
        lastStorageRead = nil
        pendingFocusPoint = nil
        afSettlePolls = 0
        pendingWrites = []
        frameTimes = []
        lastFrameAt = nil
        headerReportsRecording = false
        appliedStream = nil
        rawFileType = nil
        monitor.setCameraTransfer(nil)
        feed.reset()
    }

    // MARK: Runtime callbacks

    private func bootstrap() async {
        guard let runtime else { return }
        feed.status = "Reading camera settings…"
        await runtime.bootstrapProperties(initial: properties) { [weak self] observation in
            self?.receive(observation)
        }
        pushFacts()
        feed.status = "Opening live view…"
    }

    private func receive(_ observation: NikonBootstrapObservation) {
        switch observation {
        case .property(let property, let data):
            apply(property, data)
        case .storage(let info):
            storage = info
            lastStorageRead = Date()
            pushFacts()
        case .apertures(let labels):
            apertureOptions = labels
            pushFacts()
        case .options(let property, let labels):
            advertised[property] = labels
            pushFacts()
        default:
            break
        }
    }

    private func consume(_ frame: PTPLiveViewFrame, _ delivery: NikonLiveViewPump.Delivery) -> Bool {
        let now = Date()
        if !delivery.headerOnly {
            frameSequence &+= 1
            let plan = monitor.plan
            var scopes: ScopeRequest?
            if let request = plan.scopes, now.timeIntervalSince(lastScopeSample) >= request.interval {
                scopes = request
                lastScopeSample = now
            } else if plan.scopes == nil, feed.scopes != nil {
                feed.scopes = nil
                assists.resetScopes()
            }
            if let effects = plan.effects {
                // LUT, peaking, zebras or false color: decode and process off the main thread.
                assists.submit(
                    .init(sequence: frameSequence, source: .jpeg(frame.jpeg), effects: effects, scopes: scopes))
            } else {
                guard let image = Self.decodeJPEG(frame.jpeg) else { return false }
                feed.image = image
                shownSequence = frameSequence
                if let scopes {
                    assists.submit(
                        .init(sequence: frameSequence, source: .image(image), effects: nil, scopes: scopes))
                }
            }
        }
        lastFrameAt = now
        frameTimes.append(now)
        frameTimes.removeAll { now.timeIntervalSince($0) > 2 }
        feed.framesPerSecond = Double(frameTimes.count) / 2
        if delivery.first { feed.status = nil }
        if delivery.first || frame.rotation != feed.cameraRotation {
            feed.cameraRotation = frame.rotation
            appendLog("camera orientation: \(frame.rotation.label) (header \(frame.rotation.rawValue))")
        }
        feed.focus = frame.focus
        if let timecode = frame.timecode, timecode.on {
            feed.timecode = String(
                format: "%02d:%02d:%02d:%02d", timecode.hour, timecode.minute, timecode.second,
                timecode.frame)
        } else {
            feed.timecode = nil
        }
        if let recording = frame.isRecording {
            headerReportsRecording = true
            setRecording(recording)
        }
        return true
    }

    /// A frame back from the assist renderer. Dropped if a newer frame is already showing, or if
    /// the assists it was made for have since been turned off.
    private func receiveAssist(_ output: AssistRenderer.Output) {
        guard isConnected, !pictureHidden else { return }
        if let image = output.image, output.sequence > shownSequence, monitor.plan.effects != nil {
            feed.image = image
            shownSequence = output.sequence
        }
        if let scopes = output.scopes, monitor.plan.scopes != nil {
            feed.scopes = scopes
        }
    }

    /// Runs between frames. Order follows OpenZCine: the operator's focus tap, then queued record
    /// and setting writes, then the camera's event queue and one background property read.
    private func safePoint(frameCounter: Int, pollEveryCall: Bool) async {
        guard let session, let runtime else { return }

        if let point = pendingFocusPoint {
            pendingFocusPoint = nil
            do {
                try await session.changeAfArea(x: point.x, y: point.y)
                let photography = StillCapturePolicy.prefersPhotographyChrome(
                    selector: properties.captureSelector)
                if StillCapturePolicy.focusPointNeedsAutofocusDrive(
                    focusMode: properties.activeFocusMode(photography: photography),
                    photography: photography)
                {
                    try await session.afDrive()
                    afSettlePolls = 4
                }
            } catch {
                notice = "The camera rejected the focus point: \(describe(error))"
            }
            return
        }
        if afSettlePolls > 0 {
            afSettlePolls -= 1
            if case .inProgress = (try? await session.pollStillReleaseReadiness()) {
            } else {
                afSettlePolls = 0
            }
            return
        }

        if await runtime.serviceControlSafePoint() { return }

        if !pendingWrites.isEmpty {
            let write = pendingWrites.removeFirst()
            do {
                try await session.writeCameraProperty(write)
                if let readback = try? await session.readCameraProperty(write.property) {
                    apply(write.property, readback)
                }
            } catch {
                notice = "The camera refused that change: \(describe(error))"
            }
            return
        }

        let framePeriod = 1000 / max(1, Double(properties.fps ?? 30))
        let roundTrip = session.readLastCommandRoundTripMilliseconds()
        runtime.pollDeviceEventsAtSafePoint(
            frameCounter: frameCounter, framePeriodMilliseconds: framePeriod,
            roundTripMilliseconds: roundTrip
        ) { [weak self] event in self?.handle(event) }

        let stride =
            announced.isEmpty
            ? CameraAnnouncedPropertyQueue.idlePollStride
                * LiveViewPollPacing.idlePollStrideMultiplier(
                    roundTripMilliseconds: roundTrip, framePeriodMilliseconds: framePeriod)
            : CameraAnnouncedPropertyQueue.announcedPollStride
        guard pollEveryCall || frameCounter % max(1, stride) == 0 else { return }

        if !announced.isEmpty {
            for property in announced.nextBatch() {
                await read(property, from: session)
            }
            return
        }
        if Date().timeIntervalSince(lastStorageRead ?? .distantPast)
            > CameraMonitorPollPolicy.storageRefreshInterval
        {
            lastStorageRead = Date()
            if let info = try? await session.readStorageInfo(), self.session === session {
                storage = info
                pushFacts()
            }
            return
        }
        let property = PTPPropertyCode.nextMonitorPollProperty(
            pollIndex: pollIndex, isRecording: isRecording ?? false,
            captureSelector: properties.captureSelector)
        pollIndex &+= 1
        if session.supportsProperty(property) {
            await read(property, from: session)
        }
    }

    private func read(_ property: PTPPropertyCode, from session: NativeCameraSession) async {
        guard let data = try? await session.readCameraProperty(property), self.session === session
        else { return }
        apply(property, data)
    }

    private func handle(_ event: PTPEvent) {
        switch event.eventCode {
        case .devicePropChanged:
            if let raw = event.parameters.first, let property = PTPPropertyCode(rawValue: raw) {
                announced.note(property)
            }
        case .movieRecordStarted:
            setRecording(true)
        case .movieRecordComplete, .movieRecordInterrupted:
            setRecording(false)
        default:
            break
        }
    }

    private func previewEvent(_ event: NikonMonitorRuntime.PreviewEvent) {
        switch event {
        case .opening:
            feed.status = "Opening live view…"
        case .restart(let reason, let delay):
            appendLog("live view stalled: \(reason)")
            feed.status = "Live view stalled. Restarting in \(Int(delay.rounded(.up))) s…"
        case .reconnect(let reason, _):
            appendLog("live view didn't start: \(reason)")
            feed.status = "Live view didn't start. Reconnecting…"
        case .reconnectReady:
            linkLost("live view didn't start")
        case .recover(let reason):
            linkLost(reason)
        }
    }

    private func apply(_ property: PTPPropertyCode, _ data: Data) {
        properties = properties.applying(property: property, data: data)
        if property == .movieFileType, data.count >= 4 {
            rawFileType = data.prefix(4).enumerated().reduce(UInt32(0)) {
                $0 | UInt32($1.element) << (8 * UInt32($1.offset))
            }
        }
        monitor.setCameraTransfer(
            rawFileType.flatMap { properties.movieTone(forFileType: $0)?.monitorTransfer })
        pushFacts()
    }

    private func setRecording(_ recording: Bool) {
        guard isRecording != recording else { return }
        isRecording = recording
        pushFacts()
    }

    /// The camera-reported values the runtime encodes writes against (ISO auto, shutter circuit,
    /// codec) and the domains it admits. Never an optimistic UI value.
    private func pushFacts() {
        guard let runtime else { return }
        runtime.updateFacts(
            NikonControlFacts(
                holdsControl: true,
                liveViewReady: lastFrameAt != nil,
                reported: properties,
                recording: isRecording,
                whiteBalancePresets: whiteBalancePresets,
                shutterLabels: advertisedShutterLabels,
                apertureLabels: apertureOptions,
                storage: storage))
    }

    // MARK: Operator commands

    /// Explicit start or stop from the camera-reported state, never a blind toggle.
    func toggleRecording() {
        guard let runtime, !recordPending else { return }
        let start = !(isRecording ?? false)
        runtime.queueRecord(start: start, operation: OperationID())
    }

    func set(_ setting: NikonControlSetting, to label: String) {
        guard let runtime else { return }
        pushFacts()
        if runtime.queueSettingWrites(label, for: setting, operation: nil) == 0 {
            notice = "\(label) can't be sent to the camera in its current mode."
        }
    }

    func setFocusMode(_ label: String) {
        guard
            let write = PTPCameraPropertyWrite.request(
                control: .focusMode, label: label, snapshot: properties)
        else {
            notice = "\(label) isn't a focus mode this camera accepts."
            return
        }
        pendingWrites.removeAll { $0.property == write.property }
        pendingWrites.append(write)
    }

    /// Turns the picture a quarter turn from where it is now, leaving Auto for a fixed angle.
    func rotatePreview(clockwise: Bool) {
        let current = previewRotation.quarterTurns(camera: feed.cameraRotation)
        previewRotation = .manual(quarterTurns: current + (clockwise ? 1 : -1))
    }

    func toggleSidebar() {
        sidebarVisible.toggle()
    }

    /// `point` is in the camera's own (unrotated) picture, 0...1 on each axis.
    func focus(atNormalized point: CGPoint) {
        guard let info = feed.focus, info.coordinateWidth > 0, info.coordinateHeight > 0 else {
            notice = "Waiting for the camera's AF data before tap-to-focus works."
            return
        }
        let x = min(max(point.x, 0), 1) * Double(info.coordinateWidth)
        let y = min(max(point.y, 0), 1) * Double(info.coordinateHeight)
        pendingFocusPoint = (UInt32(x.rounded()), UInt32(y.rounded()))
    }

    // MARK: Option lists and readouts

    var codec: String { properties.fileType ?? "" }

    var isoOptions: [String] {
        var options: [String]
        if ISOPickerPolicy.showsDualBaseCircuits(codec: codec) {
            let merged = Set(ISOPickerPolicy.lowBaseOptions + ISOPickerPolicy.highBaseOptions)
            options = merged.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
        } else {
            options = ISOPickerPolicy.unifiedOptions
        }
        if let iso = properties.iso.map(String.init), !options.contains(iso) {
            options.append(iso)
            options.sort { (Int($0) ?? 0) < (Int($1) ?? 0) }
        }
        return options
    }

    var isoLabel: String {
        if let auto = ISOPickerPolicy.autoISOLabel(
            iso: properties.iso.map { Int($0) }, isoAuto: properties.isoAuto, codec: codec)
        {
            return auto
        }
        return properties.iso.map(String.init) ?? "—"
    }

    var isoSelection: String? { properties.iso.map(String.init) }

    private var advertisedShutterLabels: [String] {
        switch properties.shutterMode {
        case .angle: advertised[.movieShutterAngle] ?? []
        case .speed: advertised[.movieShutterSpeed] ?? []
        case nil: (advertised[.movieShutterAngle] ?? []) + (advertised[.movieShutterSpeed] ?? [])
        }
    }

    var shutterOptions: [String] {
        let labels = advertisedShutterLabels
        if !labels.isEmpty { return labels }
        return properties.shutterMode == .speed
            ? ShutterPickerPolicy.speedOptions : ShutterPickerPolicy.angleOptions
    }

    var shutterLabel: String? {
        properties.shutterMode == .speed
            ? properties.shutterSpeed : (properties.shutterAngle ?? properties.shutterSpeed)
    }

    var whiteBalancePresets: [String] {
        PTPCameraPropertyDecoders.whiteBalanceOptions(
            advertised: advertised[.movieWhiteBalance] ?? [], codec: codec)
    }

    var whiteBalanceLabel: String? {
        if properties.wbMode == "Color temp", let kelvin = properties.wbKelvin {
            return WhiteBalanceKelvinPolicy.label(for: Int(kelvin))
        }
        return properties.wbMode
    }

    var focusModeOptions: [String] {
        advertised[.movieFocusMode] ?? FocusPickerPolicy.afModeOptions
    }

    var storageLabel: String? {
        guard let storage else { return nil }
        let free = Double(storage.freeSpaceBytes) / 1_000_000_000
        if storage.totalCapacityBytes == PTPStorageInfo.unknownCapacityBytes
            || storage.totalCapacityBytes == 0
        {
            return String(format: "%.1f GB free", free)
        }
        let total = Double(storage.totalCapacityBytes) / 1_000_000_000
        return String(format: "%.1f of %.0f GB free", free, total)
    }

    var formatLabel: String {
        [properties.resolution, properties.fps.map { "\($0)p" }, properties.fileType]
            .compactMap { $0 }
            .joined(separator: " · ")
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

    /// Same signal OpenZCine escalates to pairing on: the body refused the saved profile, or hung
    /// up right after the app-control switch, or rejected the initiator.
    static func isSavedProfileUnavailable(_ error: Error) -> Bool {
        guard let sessionError = error as? NativeCameraSessionError else { return false }
        switch sessionError {
        case .savedProfileRequired, .connectionClosed, .initFailed(.rejectedInitiator):
            return true
        default:
            return false
        }
    }

    private func failureMessage(_ error: Error, host: String) -> String {
        if NativeCameraSession.isBusyEstablishFailure(error) {
            return "The camera is connected to another device (a phone or another computer). Disconnect it there, then try again."
        }
        if error is NikonBodyWake.SilentError {
            return "No camera answered at \(host). Make sure this Mac is on the camera's Wi-Fi (or the same network as the camera) and that Connect to computer is on."
        }
        if let sessionError = error as? NativeCameraSessionError {
            switch sessionError {
            case .initFailed(.rejectedInitiator):
                return "The camera didn't recognize this Mac. On the camera, open Network menu → Connect to computer, choose or create a profile, then connect again."
            case .localNetworkPermissionDenied:
                return "macOS blocked local network access. Open System Settings → Privacy & Security → Local Network and turn on \(AppInfo.name), then try again."
            case .noHost, .connectionFailed, .timeout:
                return "Couldn't reach a camera at \(host). Make sure this Mac is on the camera's Wi-Fi (or the same network as the camera) and that Connect to computer is on. (\(describe(error)))"
            case .pairingRejected:
                return "Pairing was declined."
            default:
                break
            }
        }
        return describe(error)
    }

    static func decodeJPEG(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(
            source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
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
