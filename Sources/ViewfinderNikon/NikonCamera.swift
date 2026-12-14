import Foundation
import ViewfinderPTP

/// How the Mac reaches the camera.
public enum NikonLinkKind: Sendable, Equatable {
    case wifi
    case usb
}

/// Asked during first-time pairing over Wi-Fi.
public protocol NikonPairingDelegate: Sendable {
    /// The camera shows `code` on its screen. Return true once the person has checked that the
    /// codes match; they then press OK on the body.
    func confirmPairing(code: String) async -> Bool
}

public enum NikonCameraError: Error, Equatable, Sendable {
    /// The camera doesn't know this Mac. Connect again with a pairing delegate.
    case needsPairing
    /// The camera didn't produce a pairing code: it is probably not on its pairing screen.
    case pairingUnavailable
    case pairingDeclined
    /// The code was confirmed here, but OK was not pressed on the body in time.
    case pairingTimedOut
    case refused(PTPOperation, PTPResponse)
    case liveViewDidNotStart(PTPResponse)
    case closed
}

/// What the camera said about itself while the link was set up.
public struct NikonCameraInfo: Sendable, Equatable {
    public let manufacturer: String
    public let model: String
    public let firmware: String
    public let serialNumber: String
    public let operations: Set<PTPOperation>
    public let events: Set<PTPEventCode>
    public let standardProperties: Set<PTPPropertyCode>
    /// From GetVendorCodes. Empty when the list was unavailable or garbled.
    public let vendorProperties: Set<PTPPropertyCode>

    public func supports(_ operation: PTPOperation) -> Bool { operations.contains(operation) }

    /// Whether the camera offers a property (docs/protocol-notes.md §8.3): standard codes must be
    /// in DeviceInfo; vendor codes must be in the vendor list as they are or masked to their low 16
    /// bits, so 0x0001D1AA counts when 0xD1AA is listed. An empty list allows all, so a failed
    /// discovery never hides a control.
    public func supports(_ property: PTPPropertyCode) -> Bool {
        if property.rawValue < 0xD000 {
            return standardProperties.isEmpty || standardProperties.contains(property)
        }
        if vendorProperties.isEmpty { return true }
        return vendorProperties.contains(property)
            || vendorProperties.contains(PTPPropertyCode(property.rawValue & 0xFFFF))
    }
}

/// Things that happen on a running link.
public enum NikonCameraUpdate: Sendable, Equatable {
    /// An event from either channel, with duplicates removed.
    case event(PTPEvent)
    /// A watched or flagged property has a new value.
    case propertyChanged(PTPPropertyCode, Data)
    /// No fresh live-view frame for a while. The body may be in its menu; live view is not
    /// restarted automatically, because StartLiveView would shut the menu on the operator.
    case liveViewStalled(String)
    case liveViewResumed
    /// The link failed and is closed.
    case linkLost(String)
}

public enum NikonFocusDirection: UInt32, Sendable {
    case near = 1
    case far = 2
}

public enum NikonFocusDriveOutcome: Sendable, Equatable {
    case moved
    case endOfTravel
    case stepTooSmall
    /// The camera did not finish in time; the drive was cancelled.
    case cancelled
    case refused(PTPResponse)
}

public enum NikonClockSync: Sendable, Equatable {
    case alreadyInSync(offsetSeconds: Int)
    case set(previousOffsetSeconds: Int)
    case skippedWhileRecording
    /// Nothing has said yet whether the camera is recording: no live-view frame, record event or
    /// record command since connecting.
    case skippedRecordingStateUnknown
    case unreadable
}

/// A Nikon camera on a link: setting it up, the live-view pump, events, property watching,
/// focus, recording and the clock.
///
/// One loop owns the link's background traffic: live-view frames while live view runs,
/// otherwise a slow event poll that doubles as keep-alive. Your commands go through ``session``
/// and take the next free slot between frames. Multi-step commands (focus drives, moving the AF
/// point) pause the loop until their result is read, because a body can refuse other commands
/// until it has been.
public actor NikonCamera {
    public struct Timing: Sendable {
        public var idlePollInterval: Double = 1
        public var eventPollEveryFrames = 4
        public var propertyStrideIdle = 8
        public var propertyStrideFlagged = 2
        public var propertyBatch = 4
        public var minimumFrameInterval: Double = 1.0 / 60
        public var stallAfterRepeatedFrame: Double = 4
        public var stallAfterNoFrame: Double = 6
        public var pairingConfirmTimeout: Double = 90
        public var keepAliveInterval: Double = 10
        public init() {}
    }

    public nonisolated let session: PTPSession
    public nonisolated let kind: NikonLinkKind
    /// The link underneath the session, kept to ask a Wi-Fi link which address it reached.
    nonisolated let link: any PTPTransport
    /// Newest frame wins: a slow consumer skips frames instead of falling behind. Each stream has
    /// one consumer for the life of the link; ending its loop ends the stream.
    public nonisolated let frames: AsyncStream<NikonLiveViewFrame>
    public nonisolated let updates: AsyncStream<NikonCameraUpdate>
    private let frameSink: AsyncStream<NikonLiveViewFrame>.Continuation
    private let updateSink: AsyncStream<NikonCameraUpdate>.Continuation

    public var timing = Timing()
    public private(set) var info: NikonCameraInfo?
    public private(set) var isLiveViewRunning = false
    public private(set) var lastHeader: NikonLiveViewHeader?
    public private(set) var isClosed = false
    /// Whether the camera is recording, from the live-view header (authoritative), record events
    /// and this Mac's own record commands. Nil until one of them has said.
    public private(set) var isRecording: Bool?

    private var loop: Task<Void, Never>?
    private var socketEvents: Task<Void, Never>?
    private var deduplicator = NikonEventDeduplicator()
    private var watched: [PTPPropertyCode] = []
    private var watchCursor = 0
    private var flagged: [PTPPropertyCode] = []
    private var lastValues: [PTPPropertyCode: Data] = [:]

    // Exclusive sections run one at a time. The loop holds back while any section is queued or
    // running, and a section starts only once the loop's in-flight transaction has finished.
    private var sectionsQueued = 0
    private var sectionRunning = false
    private var loopInFlight = false
    private var gateWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastLoopTraffic = Date()

    public init(transport: any PTPTransport, kind: NikonLinkKind) {
        session = PTPSession(transport: transport)
        link = transport
        self.kind = kind
        (frames, frameSink) = AsyncStream.makeStream(of: NikonLiveViewFrame.self, bufferingPolicy: .bufferingNewest(1))
        (updates, updateSink) = AsyncStream.makeStream(of: NikonCameraUpdate.self, bufferingPolicy: .bufferingNewest(256))
    }

    /// Opens a PTP-IP link. Call ``establish(pairing:)`` next.
    public static func connectWiFi(
        host: String, port: UInt16 = PTPIPTransport.defaultPort, identity: PTPIPTransport.Identity,
        timeout: Double = 8
    ) async throws -> NikonCamera {
        let link = PTPIPTransport()
        try await link.connect(host: host, port: port, identity: identity, timeout: timeout)
        return NikonCamera(transport: link, kind: .wifi)
    }

    // MARK: Setting up

    /// Opens the session and takes remote control, pairing first if a delegate is given.
    ///
    /// Without a delegate this is the quiet path for a camera that already knows this Mac: it
    /// fails with ``NikonCameraError/needsPairing`` rather than starting a pairing on the body.
    @discardableResult
    public func establish(pairing: (any NikonPairingDelegate)? = nil) async throws -> NikonCameraInfo {
        if kind == .usb {
            // Over USB, ask for DeviceInfo before OpenSession: opening first has hung a cable.
            _ = try? await session.readDeviceInfo()
        }
        try await session.open()
        do {
            let probe = try? await session.readDeviceInfo()
            let offered = Set(probe?.operations ?? [])
            func offers(_ operation: PTPOperation) -> Bool { probe == nil || offered.contains(operation) }

            switch kind {
            case .wifi:
                if let pairing, offers(.getPairingInfo) {
                    try await pair(using: pairing)
                } else if offers(.changeApplicationMode) {
                    let mode = try await session.send(PTPRequest(.changeApplicationMode, [1]))
                    guard mode.isOK else { throw NikonCameraError.needsPairing }
                }
            case .usb:
                var inRemoteMode = false
                if offers(.changeApplicationMode) {
                    inRemoteMode = (try await session.send(PTPRequest(.changeApplicationMode, [1]))).isOK
                }
                if !inRemoteMode {
                    // A ZR over USB-C needs this before it will stream.
                    _ = try await session.send(PTPRequest(.changeCameraMode, [1]))
                }
            }

            let device = try await session.readDeviceInfo()
            var vendor: [PTPPropertyCode] = []
            if device.operations.contains(.getVendorCodes) {
                vendor = (try? await session.readVendorPropertyCodes()) ?? []
                if vendor.count < 8 { vendor = [] }
            }
            let described = NikonCameraInfo(
                manufacturer: device.manufacturer, model: device.model, firmware: device.deviceVersion,
                serialNumber: device.serialNumber, operations: Set(device.operations), events: Set(device.events),
                standardProperties: Set(device.properties), vendorProperties: Set(vendor))
            info = described
            startEventSocketReader()
            loop = Task { await self.run() }
            return described
        } catch {
            await session.close(sendCloseSession: kind == .wifi)
            isClosed = true
            frameSink.finish()
            updateSink.finish()
            throw error
        }
    }

    private func pair(using delegate: any NikonPairingDelegate) async throws {
        var code: String?
        for _ in 0..<10 {
            let result = try await session.send(PTPRequest(.getPairingInfo))
            if result.isOK, !result.data.isEmpty {
                code = NikonPairingCode.decode(result.data)
                break
            }
            // A body that already knows this Mac answers without a code.
            if result.response == .invalidStatus { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        guard let code else {
            let mode = try await session.send(PTPRequest(.changeApplicationMode, [1]))
            guard mode.isOK else { throw NikonCameraError.pairingUnavailable }
            return
        }
        guard await delegate.confirmPairing(code: code) else { throw NikonCameraError.pairingDeclined }
        let confirm = try await session.send(PTPRequest(.confirmPairing, [0x2001]))
        guard confirm.isOK else { throw NikonCameraError.refused(.confirmPairing, confirm.response) }
        // Remote control is granted once OK is pressed on the body.
        let deadline = Date().addingTimeInterval(timing.pairingConfirmTimeout)
        while true {
            let mode = try await session.send(PTPRequest(.changeApplicationMode, [1]))
            if mode.isOK { return }
            guard Date() < deadline else { throw NikonCameraError.pairingTimedOut }
            try await Task.sleep(for: .seconds(1))
        }
    }

    // MARK: Closing

    /// Stops live view, closes the session (Wi-Fi only) and the link. A recording keeps going:
    /// disconnecting never stops the camera.
    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        loop?.cancel()
        await loop?.value
        socketEvents?.cancel()
        if isLiveViewRunning {
            isLiveViewRunning = false
            _ = try? await session.send(PTPRequest(.endLiveView))
        }
        await session.close(sendCloseSession: kind == .wifi)
        frameSink.finish()
        updateSink.finish()
    }

    // MARK: Events

    private func startEventSocketReader() {
        let stream = session.events
        socketEvents = Task {
            for await event in stream { self.handle(event) }
        }
    }

    private func handle(_ event: PTPEvent) {
        switch event.code {
        case .movieRecordStarted: isRecording = true
        case .movieRecordComplete, .movieRecordInterrupted: isRecording = false
        default: break
        }
        // A second change to the same property inside the merge window is still re-read, even
        // though the duplicate event is not passed on.
        if event.code == .devicePropChanged, let code = event.parameters.first {
            flag(PTPPropertyCode(code))
        }
        guard deduplicator.admit(event) else { return }
        updateSink.yield(.event(event))
    }

    private func pollEvents() async throws {
        guard info?.supports(.getEventEx) ?? false else { return }
        let result = try await loopSend(PTPRequest(.getEventEx, [0]))
        guard result.isOK, let events = try? NikonEventList.parse(result.data) else { return }
        events.forEach(handle)
    }

    // MARK: Properties

    /// Properties re-read in turn while the link runs. Changes arrive as
    /// ``NikonCameraUpdate/propertyChanged(_:_:)``.
    public func watch(_ codes: [PTPPropertyCode]) {
        var seen = Set<PTPPropertyCode>()
        watched = codes.filter { (info?.supports($0) ?? true) && seen.insert($0).inserted }
        watchCursor = 0
    }

    /// Re-reads a property at the next free slot.
    public func flag(_ code: PTPPropertyCode) {
        if !flagged.contains(code) { flagged.append(code) }
    }

    /// The last value read for a property by the watcher, if any.
    public func lastValue(of code: PTPPropertyCode) -> Data? { lastValues[code] }

    private func refreshProperties() async throws {
        var batch = Array(flagged.prefix(timing.propertyBatch))
        flagged.removeFirst(batch.count)
        var budget = watched.count
        while batch.count < timing.propertyBatch, budget > 0 {
            budget -= 1
            let code = watched[watchCursor % watched.count]
            watchCursor += 1
            if !batch.contains(code) { batch.append(code) }
        }
        for code in batch {
            let operation: PTPOperation = code.isExtended ? .getDevicePropValueEx : .getDevicePropValue
            let result = try await loopSend(PTPRequest(operation, [code.rawValue]))
            guard result.isOK else { continue }
            if lastValues[code] != result.data {
                lastValues[code] = result.data
                updateSink.yield(.propertyChanged(code, result.data))
            }
        }
    }

    // MARK: Live view

    /// Starts live view and the frame pump. Frames arrive on ``frames``.
    public func startLiveView(imageSize: UInt8 = 2, compression: UInt8 = 2) async throws {
        guard !isLiveViewRunning else { return }
        try await exclusive {
            for code: UInt32 in [0xD1AC, 0xD1BC] where info?.supports(PTPPropertyCode(code)) ?? true {
                let value = code == 0xD1AC ? imageSize : compression
                _ = try await session.send(PTPRequest(.setDevicePropValue, [code], sending: Data([value])))
            }
            let start = try await session.send(PTPRequest(.startLiveView))
            guard start.isOK else { throw NikonCameraError.liveViewDidNotStart(start.response) }
            _ = try await waitUntilReady(polls: 40, interval: 0.05)
        }
        isLiveViewRunning = true
    }

    /// Paces the live-view loop. A hidden picture still needs the header (record state,
    /// timecode, meters, AF boxes), so live view keeps running, just slower.
    public func setMinimumFrameInterval(_ seconds: Double) {
        timing.minimumFrameInterval = max(0, seconds)
    }

    public func stopLiveView() async {
        guard isLiveViewRunning else { return }
        isLiveViewRunning = false
        _ = try? await exclusive { try await session.send(PTPRequest(.endLiveView)) }
    }

    // MARK: The loop

    private func run() async {
        var frameCount = 0
        var lastFrameAt = Date()      // any frame at all
        var lastJPEG: Data?
        var changedAt = Date()        // the picture last changed
        var stalled = false
        do {
            while !Task.isCancelled, !isClosed {
                if isLiveViewRunning {
                    let began = Date()
                    let result = try await loopSend(PTPRequest(.getLiveViewImageEx))
                    if result.isOK, let frame = try? NikonLiveViewFrame(result.data) {
                        lastHeader = frame.header
                        if let recording = frame.header.isRecording { isRecording = recording }
                        frameSink.yield(frame)
                        lastFrameAt = Date()
                        if frame.jpeg != lastJPEG {
                            lastJPEG = frame.jpeg
                            changedAt = Date()
                        }
                    }
                    let silentFor = Date().timeIntervalSince(lastFrameAt)
                    let frozenFor = Date().timeIntervalSince(changedAt)
                    if !stalled, silentFor > timing.stallAfterNoFrame {
                        stalled = true
                        updateSink.yield(.liveViewStalled("no frame for \(Int(silentFor)) s"))
                    } else if !stalled, silentFor < 1, frozenFor > timing.stallAfterRepeatedFrame {
                        stalled = true
                        updateSink.yield(.liveViewStalled("the same frame for \(Int(frozenFor)) s"))
                    } else if stalled, silentFor < 1, frozenFor < 1 {
                        stalled = false
                        updateSink.yield(.liveViewResumed)
                    }
                    frameCount += 1
                    if frameCount % timing.eventPollEveryFrames == 0 { try await pollEvents() }
                    let stride = flagged.isEmpty ? timing.propertyStrideIdle : timing.propertyStrideFlagged
                    if frameCount % stride == 0 { try await refreshProperties() }
                    let spare = timing.minimumFrameInterval - Date().timeIntervalSince(began)
                    if spare > 0 { try await Task.sleep(for: .seconds(spare)) }
                    if !result.isOK { try await Task.sleep(for: .milliseconds(50)) }
                } else {
                    stalled = false
                    lastJPEG = nil
                    lastFrameAt = Date()
                    changedAt = Date()
                    if info?.supports(.getEventEx) ?? false {
                        try await pollEvents()
                    } else if Date().timeIntervalSince(lastLoopTraffic) >= timing.keepAliveInterval {
                        // Keep-alive: a body drops a silent Wi-Fi link.
                        _ = try await loopSend(PTPRequest(.deviceReady))
                    }
                    try await refreshProperties()
                    try await idle(timing.idlePollInterval)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !isClosed else { return }
            updateSink.yield(.linkLost("\(error)"))
            isClosed = true
            isLiveViewRunning = false
            await session.close(sendCloseSession: false)
            frameSink.finish()
            updateSink.finish()
        }
    }

    /// Sleeps up to `seconds`, waking early when live view starts or a property is flagged.
    private func idle(_ seconds: Double) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !isLiveViewRunning, flagged.isEmpty, !isClosed {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func wakeGate() {
        let waiting = gateWaiters
        gateWaiters = []
        waiting.forEach { $0.resume() }
    }

    /// A loop transaction: waits out exclusive sections first, and is tracked so a section can
    /// wait for it to finish.
    private func loopSend(_ request: PTPRequest) async throws -> PTPResult {
        while sectionsQueued > 0 {
            await withCheckedContinuation { gateWaiters.append($0) }
        }
        loopInFlight = true
        lastLoopTraffic = Date()
        defer {
            loopInFlight = false
            wakeGate()
        }
        return try await session.send(request)
    }

    /// Runs `body` with the loop paused, after its in-flight transaction has finished, and with
    /// no other section running.
    public func exclusive<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        sectionsQueued += 1
        while sectionRunning || loopInFlight {
            await withCheckedContinuation { gateWaiters.append($0) }
        }
        sectionRunning = true
        defer {
            sectionRunning = false
            sectionsQueued -= 1
            wakeGate()
        }
        return try await body()
    }

    // MARK: Readiness and retries

    /// Polls DeviceReady until it stops answering busy. Returns the last answer.
    @discardableResult
    func waitUntilReady(polls: Int, interval: Double) async throws -> PTPResponse {
        var last = PTPResponse.deviceBusy
        for _ in 0..<polls {
            last = try await session.send(PTPRequest(.deviceReady)).response
            if last != .deviceBusy { return last }
            try await Task.sleep(for: .seconds(interval))
        }
        return last
    }

    /// Sends a request, retrying answers that mean "not yet" (busy, or a refusal while AF settles)
    /// for up to `seconds`.
    private func sendRetryingTransient(_ request: PTPRequest, for seconds: Double = 1.2) async throws -> PTPResult {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            let result = try await session.send(request)
            let transient: Set<PTPResponse> = [.deviceBusy, .accessDenied, .storeNotAvailable]
            guard transient.contains(result.response), Date() < deadline else { return result }
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    // MARK: Focus

    /// Moves the AF point, in the header's whole-image coordinates. A body still holding an
    /// unread drive result answers busy, so readiness is settled and the move retried.
    public func moveAFPoint(x: Int, y: Int) async throws {
        try await exclusive {
            var last = PTPResponse.deviceBusy
            for attempt in 0..<4 {
                if attempt > 0 {
                    try await waitUntilReady(polls: 20, interval: 0.05)
                    try await Task.sleep(for: .milliseconds(120))
                }
                last = try await session.send(PTPRequest(.changeAfArea, [UInt32(max(0, x)), UInt32(max(0, y))])).response
                if last != .deviceBusy { break }
            }
            guard last == .ok else { throw NikonCameraError.refused(.changeAfArea, last) }
        }
    }

    /// Runs autofocus once. Returns `.ok` when focus was found, `.outOfFocus` when not. In MF the
    /// body answers at once without driving.
    @discardableResult
    public func autofocus() async throws -> PTPResponse {
        try await exclusive {
            let start = try await sendRetryingTransient(PTPRequest(.afDrive))
            guard start.isOK else { throw NikonCameraError.refused(.afDrive, start.response) }
            return try await waitUntilReady(polls: 60, interval: 0.05)
        }
    }

    public func cancelAutofocus() async throws {
        let result = try await session.send(PTPRequest(.afDriveCancel))
        guard result.isOK else { throw NikonCameraError.refused(.afDriveCancel, result.response) }
    }

    public func endTracking() async throws {
        let result = try await session.send(PTPRequest(.endTracking))
        guard result.isOK else { throw NikonCameraError.refused(.endTracking, result.response) }
    }

    /// Drives the focus motor and reads the result back, as the body requires before it takes
    /// other focus commands (docs/protocol-notes.md §14.3).
    public func driveFocus(_ direction: NikonFocusDirection, pulses: Int) async throws -> NikonFocusDriveOutcome {
        try await exclusive {
            let steps = UInt32(min(max(pulses, 1), 32_767))
            let start = try await sendRetryingTransient(PTPRequest(.mfDrive, [direction.rawValue, steps]))
            guard start.isOK else { return .refused(start.response) }
            for _ in 0..<12 {
                let ready = try await session.send(PTPRequest(.deviceReady)).response
                switch ready {
                case .ok: return .moved
                case .mfDriveStepEnd: return .endOfTravel
                case .mfDriveStepInsufficiency: return .stepTooSmall
                case .deviceBusy: try await Task.sleep(for: .milliseconds(120))
                default: return .refused(ready)
                }
            }
            // Still moving after the budget. Cancel from a task nothing can cancel: a cancel sent
            // from a cancelled task never reached the camera. Then settle readiness.
            let session = self.session
            await Task.detached { _ = try? await session.send(PTPRequest(.afDriveCancel)) }.value
            _ = try await waitUntilReady(polls: 8, interval: 0.12)
            return .cancelled
        }
    }

    // MARK: Recording

    public func startRecording() async throws {
        let result = try await session.send(PTPRequest(.startMovieRecInCard))
        guard result.isOK else { throw NikonCameraError.refused(.startMovieRecInCard, result.response) }
        isRecording = true
    }

    public func stopRecording() async throws {
        let result = try await session.send(PTPRequest(.endMovieRec))
        guard result.isOK else { throw NikonCameraError.refused(.endMovieRec, result.response) }
        isRecording = false
    }

    // MARK: Clock

    public static let dateTime = PTPPropertyCode(0x5011)

    /// Sets the camera's clock to the Mac's local time when they differ by more than `tolerance`
    /// seconds. Never while recording, and never without first reading the camera's clock.
    ///
    /// Until the recording state is known this does nothing: call it after the first live-view
    /// frame, which carries the authoritative record flag. Writing the clock mid-clip would break
    /// the clip's timecode, so an unknown state counts as "maybe recording".
    public func syncClock(to now: Date = Date(), tolerance: Int = 5) async throws -> NikonClockSync {
        switch isRecording {
        case true?: return .skippedWhileRecording
        case nil: return .skippedRecordingStateUnknown
        case false?: break
        }
        guard let raw = try? await session.rawValue(of: Self.dateTime),
            case let .string(text)? = try? PTPValue.decode(raw, as: .string),
            let cameraTime = Self.parseClock(text)
        else { return .unreadable }
        let offset = Int(cameraTime.timeIntervalSince(now).rounded())
        guard abs(offset) > tolerance else { return .alreadyInSync(offsetSeconds: offset) }
        let newText = Self.formatClock(now)
        do {
            try await session.set(Self.dateTime, to: .string(newText))
        } catch PTPSessionError.refused(_, _) {
            // No descriptor for the clock on this body: write the string as read.
            try await session.setRaw(Self.dateTime, try PTPValue.string(newText).encoded(as: .string))
        }
        return .set(previousOffsetSeconds: offset)
    }

    /// "YYYYMMDDThhmmss", local wall time; any sub-second suffix is ignored.
    public static func parseClock(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let digits = text.prefix(15)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        return formatter.date(from: String(digits))
    }

    public static func formatClock(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        return formatter.string(from: date)
    }
}

extension NikonCamera {
    /// The PTP-IP identity Viewfinder sends. A body keys its pairing record to these 16 bytes and
    /// the name, so they must never change once a camera has paired: these are the values the
    /// app has always sent, so cameras already paired with this Mac keep working. Nikon is said
    /// to refuse GUIDs it considers random (docs/protocol-notes.md section 3.3).
    public static let viewfinderIdentity = PTPIPTransport.Identity(
        guid: Data([0x4F, 0x70, 0x65, 0x6E, 0x5A, 0x43, 0x69, 0x6E, 0x65, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66]),
        name: "WTU-iPhone")
}
