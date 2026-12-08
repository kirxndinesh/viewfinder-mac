// USB-C camera link for macOS, over Apple's ImageCaptureCore.
//
// Derived from OpenCine's `Sources/OpenCineNikon/USBCameraTransport.swift` (Apache License 2.0,
// Copyright 2026 Erik Sutton and OpenCine contributors) at revision
// 80247e711f82520f64fb2d35420eba78ca353268. That file is compiled for iOS only. This copy was
// modified for Viewfinder in 2026:
// - builds on macOS, where ImageCaptureCore has no control-authorization step;
// - only takes Nikon cameras (USB vendor 0x04B0), so an iPhone or another camera plugged into
//   the Mac is never opened;
// - uses its own transaction gate, because OpenCine's is internal to its module;
// - drops the iPhone connector detection and reports attach and detach to the controller.
// The PTP behaviour (one ImageCaptureCore pass-through call per transaction, events from the
// delegate, the warm session kept across connects) is OpenCine's.

import Foundation
import ImageCaptureCore
import OpenCineNikon

/// A Nikon camera on this Mac's USB bus, as the connect screen lists it.
struct USBCameraEntry: Identifiable, Equatable, Sendable {
    /// `usb:<device-id>`, the same host key OpenCine uses for USB cameras.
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

    /// Stable `usb:<device-id>` key for a device.
    static func hostKey(for device: ICDevice) -> String {
        DiscoveredCamera.usbHostKeyPrefix + (device.uuidString ?? device.name ?? "unknown")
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

/// One camera over USB-C: each `executeTransaction` is one `requestSendPTPCommand` (whole PTP
/// containers), and `didReceivePTPEvent` feeds the event stream. ImageCaptureCore owns the USB
/// endpoints and the PTP session.
// SAFETY: `@unchecked Sendable`; mutable state is guarded by `lock`, and `gate` serializes
// transactions.
final class MacUSBCameraTransport: NSObject, CameraTransport, ICCameraDeviceDelegate,
    @unchecked Sendable
{
    init(device: ICCameraDevice) {
        self.device = device
        let (stream, continuation) = AsyncStream<PTPEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(64))
        eventIterator = stream.makeAsyncIterator()
        eventContinuation = continuation
        super.init()
    }

    let device: ICCameraDevice
    var kind: CameraTransportKind { .usb }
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
    private var eventIterator: AsyncStream<PTPEvent>.AsyncIterator
    private let eventContinuation: AsyncStream<PTPEvent>.Continuation

    /// Opens (or adopts) the ImageCaptureCore session and returns once it is open, without
    /// waiting for the card scan to finish.
    func open(
        timeout: Duration = CameraConnectionTimeout.usbSessionOpen, recycleFirst: Bool = false
    ) async throws {
        device.delegate = self
        MacUSBCameraBrowser.shared.adoptSession(self)
        let start = ContinuousClock.now
        var recycleCompleted = false
        var waitedForCardScan = false
        while true {
            try Task.checkCancellation()
            if ContinuousClock.now - start >= timeout {
                throw NativeCameraSessionError.timeout("USB camera session open")
            }
            let decision = USBICCSessionOpenPolicy.decision(
                hasOpenSession: device.hasOpenSession,
                prewarmInFlight: MacUSBCameraBrowser.shared.isPrewarmOpenInFlight(for: device),
                recycleFirst: recycleFirst,
                recycleCompleted: recycleCompleted,
                cardScanRunning: Self.isCardScanRunning(device),
                waitedForCardScan: waitedForCardScan)
            switch decision {
            case .waitForPrewarm:
                try await Task.sleep(for: .milliseconds(100))
            case .waitForCardScan:
                waitedForCardScan = true
                try await Task.sleep(for: .milliseconds(250))
            case .recycleThenOpen:
                await recycleStaleSession()
                recycleCompleted = true
            case .failStillOpenAfterRecycle:
                throw NativeCameraSessionError.connectionFailed(
                    "The USB link got stuck. Unplug the cable, plug it back in, and try again.")
            case .adoptExisting:
                lock.withLock { didOpenSession = true }
                return
            case .requestOpen:
                let elapsed = ContinuousClock.now - start
                let remaining = elapsed < timeout ? timeout - elapsed : .milliseconds(1)
                let timer = Task { [weak self] in
                    try? await Task.sleep(for: remaining)
                    guard !Task.isCancelled else { return }
                    self?.resumeOpen(
                        throwing: NativeCameraSessionError.timeout("USB camera session open"))
                }
                defer { timer.cancel() }
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    lock.withLock { openContinuation = continuation }
                    device.requestOpenSession()
                }
                return
            }
        }
    }

    private static func isCardScanRunning(_ device: ICCameraDevice) -> Bool {
        device.hasOpenSession && (1...99).contains(device.contentCatalogPercentCompleted)
    }

    func executeTransaction(
        operationCode: PTPOperationCode, transactionID: UInt32?, parameters: [UInt32],
        dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?
    ) async throws -> PTPIPTransactionResult {
        try await run(
            operationCode: operationCode, transactionID: transactionID, parameters: parameters,
            dataOut: dataOut, deadline: deadline, admission: nil)
    }

    func executeTransaction(
        operationCode: PTPOperationCode, transactionID: UInt32?, parameters: [UInt32],
        dataPhase: PTPDataPhase, dataOut: Data?, deadline: Duration?,
        admission: NikonCommandAdmission
    ) async throws -> PTPIPTransactionResult {
        try await run(
            operationCode: operationCode, transactionID: transactionID, parameters: parameters,
            dataOut: dataOut, deadline: deadline, admission: admission)
    }

    private func run(
        operationCode: PTPOperationCode, transactionID explicitID: UInt32?, parameters: [UInt32],
        dataOut: Data?, deadline: Duration?, admission: NikonCommandAdmission?
    ) async throws -> PTPIPTransactionResult {
        try await gate.wait()
        defer { gate.signal() }
        try Task.checkCancellation()
        try admission?.requireCurrent()

        let (closed, transactionID) = claimTransactionID(explicit: explicitID)
        guard !closed else { throw NativeCameraSessionError.connectionClosed }

        // A USB command container has no data-phase field: ImageCaptureCore infers the direction.
        let command = PTPUSBTransaction.commandContainer(
            operationCode: operationCode, transactionID: transactionID, parameters: parameters)

        let box = OneShotTransaction()
        lock.withLock { inFlight = box }
        defer { lock.withLock { if inFlight === box { inFlight = nil } } }
        return try await withCheckedThrowingContinuation { continuation in
            box.store(continuation)
            do {
                try admission?.requireCurrent()
            } catch {
                box.resume(throwing: error)
                return
            }
            // ImageCaptureCore's completion can't be cancelled: on a missed deadline the call
            // resumes with a timeout and the late answer falls into the spent box.
            let timer: Task<Void, Never>? = deadline.map { limit in
                Task {
                    try? await Task.sleep(for: limit)
                    guard !Task.isCancelled else { return }
                    box.resume(
                        throwing: NativeCameraSessionError.timeout(
                            "USB \(String(describing: operationCode)) transaction"))
                }
            }
            device.requestSendPTPCommand(command, outData: dataOut) { first, second, error in
                defer { timer?.cancel() }
                if let error {
                    box.resume(throwing: error)
                    return
                }
                // The order of the two blobs is documented inconsistently, so the response
                // container is found by its shape (as OpenCine does).
                do {
                    box.resume(
                        returning: try Self.decode(
                            operationCode: operationCode, first: first, second: second))
                } catch {
                    box.resume(throwing: error)
                }
            }
        }
    }

    func nextEvent() async throws -> PTPEvent {
        guard let event = await eventIterator.next() else {
            throw NativeCameraSessionError.connectionClosed
        }
        return event
    }

    func closeIfDetached(_ detached: ICDevice) {
        guard detached === device else { return }
        close()
    }

    func close() {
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
        pending?.resume(throwing: NativeCameraSessionError.connectionClosed)
        resumeOpen(throwing: NativeCameraSessionError.connectionClosed)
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

    private static func decode(operationCode: PTPOperationCode, first: Data, second: Data) throws
        -> PTPIPTransactionResult
    {
        if let result = try? PTPUSBTransaction.result(
            operationCode: operationCode, responseBytes: second, dataBytes: first)
        {
            return result
        }
        return try PTPUSBTransaction.result(
            operationCode: operationCode, responseBytes: first, dataBytes: second)
    }

    private func claimTransactionID(explicit: UInt32?) -> (isClosed: Bool, transactionID: UInt32) {
        lock.withLock {
            let id = explicit ?? nextTransactionID
            if explicit == nil { nextTransactionID &+= 1 }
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
                throwing: NativeCameraSessionError.connectionFailed(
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
        close()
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
        guard let event = try? PTPUSBTransaction.event(from: eventData) else { return }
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
    private var continuation: CheckedContinuation<PTPIPTransactionResult, Error>?

    func store(_ continuation: CheckedContinuation<PTPIPTransactionResult, Error>) {
        lock.withLock { self.continuation = continuation }
    }

    func resume(returning value: PTPIPTransactionResult) {
        take()?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        take()?.resume(throwing: error)
    }

    private func take() -> CheckedContinuation<PTPIPTransactionResult, Error>? {
        lock.withLock {
            let stored = continuation
            continuation = nil
            return stored
        }
    }
}
