// USB-C camera link for macOS, over Apple's ImageCaptureCore.
//
// The device browser and session handling began as a copy of OpenCine's
// `Sources/OpenCineNikon/USBCameraTransport.swift` (Apache License 2.0, Copyright 2026 Erik Sutton
// and OpenCine contributors) at revision 80247e711f82520f64fb2d35420eba78ca353268, modified for
// Viewfinder in 2026:
// - builds on macOS, where ImageCaptureCore has no control-authorization step;
// - only takes Nikon cameras (USB vendor 0x04B0), so an iPhone or another camera plugged into
//   the Mac is never opened;
// - the transaction layer is Viewfinder's own: `PTPTransport` from ViewfinderPTP, with
//   containers built and read by `PTPUSBContainer`;
// - drops the iPhone connector detection and reports attach and detach to the controller.

import Foundation
import ImageCaptureCore
import ViewfinderPTP

/// A Nikon camera on this Mac's USB bus, as the connect screen lists it.
struct USBCameraEntry: Identifiable, Equatable, Sendable {
    /// `usb:<device-id>`.
    let id: String
    let name: String
    /// ImageCaptureCore has the camera's session open, so Connect won't wait for it.
    let sessionReady: Bool
    /// How much of the memory card ImageCaptureCore has read, 0–100.
    let cardScanPercent: Int
}

/// Watches the USB bus for Nikon cameras through ImageCaptureCore's `ICDeviceBrowser` and hands
/// out the live `ICCameraDevice` for a host key.
// SAFETY: `@unchecked Sendable`; mutable state is guarded by `lock`. ImageCaptureCore calls the
// delegate on the main thread.
final class MacUSBCameraBrowser: NSObject, ICDeviceBrowserDelegate, @unchecked Sendable {
    static let shared = MacUSBCameraBrowser()

    /// Nikon Corporation's USB vendor ID.
    static let nikonVendorID: Int32 = 0x04B0

    private let browser = ICDeviceBrowser()
    private let prewarmDelegate = USBPrewarmDelegate()
    private let lock = NSLock()
    private var devices: [ICCameraDevice] = []
    /// Host keys whose attach-time `requestOpenSession` has not answered yet. A second open while
    /// one is in flight is swallowed by ImageCaptureCore, so a connect must wait for this one.
    private var prewarmOpensInFlight: Set<String> = []
    /// The transport driving a session, so a cable pull can tear down that exact session.
    private weak var liveTransport: MacUSBCameraTransport?
    private var isStarted = false
    private var changeHandler: (@Sendable () -> Void)?
    private var logHandler: (@Sendable (String) -> Void)?

    /// Called on every attach and detach, and when a session opens.
    var onChange: (@Sendable () -> Void)? {
        get { lock.withLock { changeHandler } }
        set { lock.withLock { changeHandler = newValue } }
    }

    /// Lines for the connection log.
    var onLog: (@Sendable (String) -> Void)? {
        get { lock.withLock { logHandler } }
        set { lock.withLock { logHandler = newValue } }
    }

    /// Starts watching the bus. Idempotent; call on the main thread after the first window shows.
    func start() {
        let alreadyStarted = lock.withLock {
            let started = isStarted
            isStarted = true
            return started
        }
        guard !alreadyStarted else { return }
        browser.delegate = self
        // Cameras on this Mac's own ports only: no shared or network devices.
        browser.browsedDeviceTypeMask =
            ICDeviceTypeMask(
                rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)
            ?? .camera
        browser.start()
    }

    /// The Nikon cameras on the bus right now.
    func attachedCameras() -> [USBCameraEntry] {
        currentDevices().map { device in
            USBCameraEntry(
                id: Self.hostKey(for: device),
                name: device.name ?? "Nikon camera",
                sessionReady: device.hasOpenSession,
                cardScanPercent: device.contentCatalogPercentCompleted)
        }
    }

    /// The live device for a `usb:<device-id>` host key, if it is still plugged in.
    func device(forHostKey hostKey: String) -> ICCameraDevice? {
        currentDevices().first { Self.hostKey(for: $0) == hostKey }
    }

    static let hostKeyPrefix = "usb:"

    /// Stable `usb:<device-id>` key for a device.
    static func hostKey(for device: ICDevice) -> String {
        hostKeyPrefix + (device.uuidString ?? device.name ?? "unknown")
    }

    static func isNikon(_ device: ICDevice) -> Bool {
        if device.usbVendorID == nikonVendorID { return true }
        // Some modules report no vendor ID; fall back to the name the camera gives itself.
        return device.usbVendorID == 0 && (device.name ?? "").localizedCaseInsensitiveContains("nikon")
    }

    private func currentDevices() -> [ICCameraDevice] {
        lock.withLock { devices }
    }

    private func log(_ line: String) {
        onLog?(line)
    }

    // MARK: ICDeviceBrowserDelegate

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let camera = device as? ICCameraDevice else { return }
        guard Self.isNikon(camera) else {
            log(
                "usb: ignoring \(camera.name ?? "a device") (vendor \(String(format: "0x%04X", camera.usbVendorID)))")
            return
        }
        lock.withLock {
            if !devices.contains(where: { $0 === camera }) { devices.append(camera) }
        }
        // Open the session at plug-in. ImageCaptureCore reads the whole memory card before it
        // passes commands through (minutes on a full card, measured on the ZR by OpenCine), so
        // that clock starts now rather than when Connect is pressed. The delegate turns down the
        // per-file thumbnail and metadata reads that make the scan slow.
        if !camera.hasOpenSession {
            lock.withLock { _ = prewarmOpensInFlight.insert(Self.hostKey(for: camera)) }
            camera.delegate = prewarmDelegate
            camera.requestOpenSession()
        }
        log("usb: \(camera.name ?? "Nikon camera") plugged in")
        onChange?()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        let transport = lock.withLock { () -> MacUSBCameraTransport? in
            let wasOurs = devices.contains { $0 === device }
            devices.removeAll { $0 === device }
            prewarmOpensInFlight.remove(Self.hostKey(for: device))
            return wasOurs ? liveTransport : nil
        }
        // The browser's removal is the dependable unplug signal; the device's own `didRemove`
        // doesn't always arrive. `closeIfDetached` checks identity, so unplugging another camera
        // leaves a live session alone.
        transport?.closeIfDetached(device)
        if Self.isNikon(device) {
            log("usb: \(device.name ?? "Nikon camera") unplugged")
        }
        onChange?()
    }

    fileprivate func prewarmOpenCompleted(for device: ICDevice, error: (any Error)?) {
        lock.withLock { _ = prewarmOpensInFlight.remove(Self.hostKey(for: device)) }
        if let error {
            log("usb: session open at plug-in failed: \(error.localizedDescription)")
        }
        onChange?()
    }

    func isPrewarmOpenInFlight(for device: ICDevice) -> Bool {
        lock.withLock { prewarmOpensInFlight.contains(Self.hostKey(for: device)) }
    }

    fileprivate func adoptSession(_ transport: MacUSBCameraTransport) {
        lock.withLock { liveTransport = transport }
    }

    /// Takes the delegate back for a device its transport has finished with, leaving the
    /// ImageCaptureCore session open so the next connect skips the card scan. Matched by
    /// transport, so a late close from an old transport can't release a newer one.
    fileprivate func parkSession(for transport: MacUSBCameraTransport) {
        lock.withLock { if liveTransport === transport { liveTransport = nil } }
        transport.device.delegate = prewarmDelegate
    }
}

/// Holds a device between plug-in and connect: absorbs the delegate callbacks and turns down
/// ImageCaptureCore's per-file thumbnail and metadata reads.
private final class USBPrewarmDelegate: NSObject, ICCameraDeviceDelegate, @unchecked Sendable {
    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        MacUSBCameraBrowser.shared.prewarmOpenCompleted(for: device, error: error)
    }
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {}
    func didRemove(_ device: ICDevice) {}
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        MacUSBCameraBrowser.shared.onChange?()
    }
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(
        _ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem,
        error: (any Error)?
    ) {}
    func cameraDevice(
        _ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?,
        for item: ICCameraItem, error: (any Error)?
    ) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didCompleteDeleteFilesWithError error: (any Error)?) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, shouldGetThumbnailOf item: ICCameraItem) -> Bool {
        false
    }
    func cameraDevice(_ camera: ICCameraDevice, shouldGetMetadataOf item: ICCameraItem) -> Bool {
        false
    }
}

/// One camera over USB-C. Each transaction is one `requestSendPTPCommand` carrying whole PTP
/// containers (built and read by `PTPUSBContainer`), and `didReceivePTPEvent` feeds the event
/// stream. ImageCaptureCore owns the USB endpoints and the PTP session, so OpenSession may answer
/// "already open" and CloseSession is never sent. Untested on a cable.
// SAFETY: `@unchecked Sendable`; mutable state is guarded by `lock`, and `gate` serializes
// transactions.
final class MacUSBCameraTransport: NSObject, PTPTransport, ICCameraDeviceDelegate, @unchecked Sendable {
    /// Longest wait for ImageCaptureCore to open the session. It answers only after reading the
    /// whole card, which takes minutes on a full one.
    static let sessionOpenTimeout: Duration = .seconds(120)
    /// Longest wait for one transaction.
    static let transactionTimeout: Duration = .seconds(15)

    init(device: ICCameraDevice) {
        self.device = device
        (events, eventContinuation) = AsyncStream<PTPEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        super.init()
    }

    let device: ICCameraDevice
    let events: AsyncStream<PTPEvent>
    var hostKey: String { MacUSBCameraBrowser.hostKey(for: device) }

    private let gate = TransactionGate()
    private let lock = NSLock()
    private var nextTransactionID: UInt32 = 1
    private var isClosed = false
    private var openContinuation: CheckedContinuation<Void, Error>?
    private var didOpenSession = false
    private var recycleCloseContinuation: CheckedContinuation<Void, Never>?
    private var recycleCloseInFlight = false
    /// The command ImageCaptureCore hasn't answered yet; `close()` fails it so an unplug never
    /// leaves the gate held by a call that will never return.
    private var inFlight: OneShotTransaction?
    private let eventContinuation: AsyncStream<PTPEvent>.Continuation

    /// Opens (or adopts) the ImageCaptureCore session and returns once it is open, without
    /// waiting for the card scan to finish.
    ///
    /// The order of decisions: wait for the plug-in open still in flight; with `recycleFirst`
    /// (a retry after a failed first attempt), let a running card scan finish, then close the
    /// stale session once and open a fresh one; otherwise adopt an open session or ask for one.
    func open(timeout: Duration = sessionOpenTimeout, recycleFirst: Bool = false) async throws {
        device.delegate = self
        MacUSBCameraBrowser.shared.adoptSession(self)
        let start = ContinuousClock.now
        var recycled = false
        var waitedForCardScan = false
        while true {
            try Task.checkCancellation()
            if ContinuousClock.now - start >= timeout {
                throw PTPTransportError.timedOut("USB camera session open")
            }
            let open = device.hasOpenSession
            if MacUSBCameraBrowser.shared.isPrewarmOpenInFlight(for: device), !open {
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            if recycleFirst, open, !recycled {
                if Self.isCardScanRunning(device) {
                    waitedForCardScan = true
                    try await Task.sleep(for: .milliseconds(250))
                    continue
                }
                if !waitedForCardScan {
                    await recycleStaleSession()
                    recycled = true
                    continue
                }
            }
            if recycleFirst, open, recycled {
                throw PTPTransportError.connectionFailed(
                    "The USB link got stuck. Unplug the cable, plug it back in, and try again.")
            }
            if open {
                lock.withLock { didOpenSession = true }
                return
            }
            let elapsed = ContinuousClock.now - start
            let remaining = elapsed < timeout ? timeout - elapsed : .milliseconds(1)
            let timer = Task { [weak self] in
                try? await Task.sleep(for: remaining)
                guard !Task.isCancelled else { return }
                self?.resumeOpen(throwing: PTPTransportError.timedOut("USB camera session open"))
            }
            defer { timer.cancel() }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock { openContinuation = continuation }
                device.requestOpenSession()
            }
            return
        }
    }

    private static func isCardScanRunning(_ device: ICCameraDevice) -> Bool {
        device.hasOpenSession && (1...99).contains(device.contentCatalogPercentCompleted)
    }

    func perform(_ request: PTPRequest) async throws -> PTPResult {
        try await gate.wait()
        defer { gate.signal() }
        try Task.checkCancellation()

        let (closed, transactionID) = claimTransactionID(for: request.operation)
        guard !closed else { throw PTPTransportError.closed }
        let command = PTPUSBContainer.command(request, transactionID: transactionID)
        let outgoing: Data? =
            switch request.dataPhase {
            case .none: nil
            case .send(let data): data
            }

        let box = OneShotTransaction()
        lock.withLock { inFlight = box }
        defer { lock.withLock { if inFlight === box { inFlight = nil } } }
        let operation = request.operation
        return try await withCheckedThrowingContinuation { continuation in
            box.store(continuation)
            // ImageCaptureCore's completion can't be cancelled: on a missed deadline the call
            // resumes with a timeout and the late answer falls into the spent box.
            let timer = Task {
                try? await Task.sleep(for: Self.transactionTimeout)
                guard !Task.isCancelled else { return }
                box.resume(throwing: PTPTransportError.timedOut("USB \(operation)"))
            }
            device.requestSendPTPCommand(command, outData: outgoing) { first, second, error in
                timer.cancel()
                if let error {
                    box.resume(throwing: PTPTransportError.connectionFailed(error.localizedDescription))
                    return
                }
                do {
                    box.resume(returning: try PTPUSBContainer.result(for: operation, first, second))
                } catch {
                    box.resume(throwing: PTPTransportError.unexpectedPacket(type: 0, while: "reading a USB response"))
                }
            }
        }
    }

    func closeIfDetached(_ detached: ICDevice) {
        guard detached === device else { return }
        shutDown()
    }

    func close() async {
        shutDown()
    }

    private func shutDown() {
        let (alreadyClosed, pending) = lock.withLock { () -> (Bool, OneShotTransaction?) in
            let was = isClosed
            isClosed = true
            let pending = was ? nil : inFlight
            if !was { inFlight = nil }
            return (was, pending)
        }
        guard !alreadyClosed else { return }
        eventContinuation.finish()
        // Fail the command ImageCaptureCore is still holding: after an unplug its completion may
        // never run, and until it returns it holds the gate that teardown queues behind.
        pending?.resume(throwing: PTPTransportError.closed)
        resumeOpen(throwing: PTPTransportError.closed)
        // Keep the session warm rather than closing it: closing throws away the card scan, so
        // the next connect would wait for it again. The session ends with the cable.
        MacUSBCameraBrowser.shared.parkSession(for: self)
    }

    /// Closes a stale adopted session and waits (at most 5 s) for the acknowledgement, so a
    /// fresh open can follow.
    private func recycleStaleSession() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.withLock {
                recycleCloseContinuation = continuation
                recycleCloseInFlight = true
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.resumeRecycleClose()
            }
            device.requestCloseSession()
        }
    }

    private func resumeRecycleClose() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            let stored = recycleCloseContinuation
            recycleCloseContinuation = nil
            return stored
        }
        continuation?.resume()
    }

    /// OpenSession is transaction 0 in PTP; everything after counts up from 1.
    private func claimTransactionID(for operation: PTPOperation) -> (isClosed: Bool, transactionID: UInt32) {
        lock.withLock {
            if operation == .openSession {
                nextTransactionID = 1
                return (isClosed, 0)
            }
            let id = nextTransactionID
            nextTransactionID = nextTransactionID >= 0xFFFF_FFFE ? 1 : nextTransactionID + 1
            return (isClosed, id)
        }
    }

    private func resumeOpen(throwing error: Error) {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            let stored = openContinuation
            openContinuation = nil
            return stored
        }
        continuation?.resume(throwing: error)
    }

    /// Resumes `open()` once the session is open. It deliberately doesn't wait for the card scan:
    /// pass-through commands need only an open session.
    private func resumeOpenIfReady() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            guard didOpenSession else { return nil }
            let stored = openContinuation
            openContinuation = nil
            return stored
        }
        continuation?.resume()
    }

    // MARK: ICDeviceDelegate

    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        MacUSBCameraBrowser.shared.prewarmOpenCompleted(for: device, error: nil)
        if let error {
            resumeOpen(
                throwing: PTPTransportError.connectionFailed(
                    "The camera refused the USB session: \(error.localizedDescription)"))
            return
        }
        lock.withLock { didOpenSession = true }
        resumeOpenIfReady()
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        // A close we asked for (stale-session recycle) resumes the waiting open; any other close
        // is a teardown.
        let wasRecycle = lock.withLock { () -> Bool in
            let was = recycleCloseInFlight
            recycleCloseInFlight = false
            return was
        }
        if wasRecycle {
            resumeRecycleClose()
            return
        }
        shutDown()
    }

    func didRemove(_ device: ICDevice) {
        closeIfDetached(device)
    }

    // MARK: ICCameraDeviceDelegate

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        resumeOpenIfReady()
        MacUSBCameraBrowser.shared.onChange?()
    }

    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
        guard let event = try? PTPUSBContainer.event(eventData) else { return }
        eventContinuation.yield(event)
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, shouldGetThumbnailOf item: ICCameraItem) -> Bool {
        false
    }
    func cameraDevice(_ camera: ICCameraDevice, shouldGetMetadataOf item: ICCameraItem) -> Bool {
        false
    }
    func cameraDevice(
        _ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem,
        error: (any Error)?
    ) {}
    func cameraDevice(
        _ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?,
        for item: ICCameraItem, error: (any Error)?
    ) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didCompleteDeleteFilesWithError error: (any Error)?) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}

/// Lets one transaction at a time onto the cable, first come first served. A task cancelled
/// while it waits leaves the queue without ever holding the gate.
// SAFETY: `@unchecked Sendable`; all state is guarded by `lock`.
private final class TransactionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var waiters: [(id: UInt64, continuation: CheckedContinuation<Void, Error>)] = []
    private var nextWaiterID: UInt64 = 0

    func wait() async throws {
        let id = lock.withLock { () -> UInt64 in
            nextWaiterID &+= 1
            return nextWaiterID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let acquired = lock.withLock { () -> Bool in
                    if Task.isCancelled { return false }
                    if !held {
                        held = true
                        return true
                    }
                    waiters.append((id, continuation))
                    return false
                }
                if acquired {
                    continuation.resume()
                } else if Task.isCancelled, !lock.withLock({ waiters.contains { $0.id == id } }) {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let removed = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: index).continuation
            }
            removed?.resume(throwing: CancellationError())
        }
    }

    func signal() {
        let next = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            if waiters.isEmpty {
                held = false
                return nil
            }
            return waiters.removeFirst().continuation
        }
        next?.resume()
    }
}

/// A transaction continuation that resumes once, whichever of the answer and the deadline wins.
// SAFETY: `@unchecked Sendable`; the continuation is guarded by `lock`.
private final class OneShotTransaction: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<PTPResult, Error>?

    func store(_ continuation: CheckedContinuation<PTPResult, Error>) {
        lock.withLock { self.continuation = continuation }
    }

    func resume(returning value: PTPResult) {
        take()?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        take()?.resume(throwing: error)
    }

    private func take() -> CheckedContinuation<PTPResult, Error>? {
        lock.withLock {
            let stored = continuation
            continuation = nil
            return stored
        }
    }
}
