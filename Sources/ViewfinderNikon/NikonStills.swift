import Foundation
import ViewfinderPTP

// Taking pictures (batch 6): the shutter release, held bursts, Bulb and Time.
//
// The release is InitiateCaptureRecInMedia (0x9207) with a first parameter that says whether to
// autofocus first and a second that targets the card. Progress is read by polling DeviceReady,
// and TerminateCapture (0x920C) ends a Bulb or Time exposure or a running release. The layouts
// come from OpenCine's notes and are not checked on a ZR: the app labels them "parameters
// unverified". Bulb and Time are read from the photo shutter speed (0xD100): 0xFFFFFFFF Bulb,
// 0xFFFFFFFD Time.

/// What DeviceReady says while a release is under way.
public enum NikonReleaseState: Equatable, Sendable {
    /// Finished: every frame of it is on the card.
    case done
    /// Focusing or exposing; ask again.
    case busy
    /// A Bulb or Time exposure is holding the shutter open.
    case shutterOpen
    case failed(PTPResponse)

    public init(_ response: PTPResponse) {
        switch response {
        case .ok: self = .done
        case .deviceBusy, .silentReleaseBusy, .movieFrameReleaseBusy: self = .busy
        case .bulbReleaseBusy: self = .shutterOpen
        default: self = .failed(response)
        }
    }
}

public enum NikonStillLayout {
    /// 0x9207's first parameter: autofocus then release, as a half then full press does; or
    /// release without focusing, which keeps a focus set by hand.
    public static func releaseParameters(autofocus: Bool) -> [UInt32] {
        [autofocus ? 0xFFFF_FFFE : 0xFFFF_FFFF, 0]
    }

    public static let terminateParameters: [UInt32] = [0, 0]

    /// Raw 0xD100 values that hold the shutter open.
    public static let bulb: UInt32 = 0xFFFF_FFFF
    public static let time: UInt32 = 0xFFFF_FFFD

    /// Release modes (0x5013) that keep firing while the shutter is held: continuous L, H, H+
    /// and the high-speed frame capture modes.
    public static let continuousDrives: Set<UInt16> = [0x0002, 0x8010, 0x8019, 0x810F, 0x811E, 0x813C, 0x8178]
}

/// What one press of the app's shutter button does.
public enum NikonPressMode: String, Sendable, Equatable {
    /// One frame.
    case single
    /// One frame per release, chained while the button is held.
    case burst
    /// The shutter stays open while the button is held.
    case bulb
    /// One press opens the shutter, the next closes it.
    case time

    public init(drive: UInt16?, shutter: UInt32?) {
        if shutter == NikonStillLayout.bulb {
            self = .bulb
        } else if shutter == NikonStillLayout.time {
            self = .time
        } else if let drive, NikonStillLayout.continuousDrives.contains(drive) {
            self = .burst
        } else {
            self = .single
        }
    }
}

/// The rules for one press, apart from the camera, so they can be tested on their own.
///
/// A release must always end. Besides the button coming up, a press ends when the app asks it
/// to (the window loses focus, the app is hidden, the link closes) and after hard limits, so a
/// lost mouse-up can't leave the shutter open or a burst running.
public struct NikonShutterPress: Sendable, Equatable {
    public struct Limits: Sendable, Equatable {
        /// Releases one held press may chain.
        public var burstReleases = 30
        /// Longest Bulb or Time exposure before the app closes the shutter itself.
        public var openShutter: TimeInterval = 600
        /// How long one frame may stay busy before the release is ended.
        public var busyFrame: TimeInterval = 10
        /// After the button comes up in a burst, how long a busy release may run on.
        public var burstRunOn: TimeInterval = 1.5
        public init() {}
    }

    public let mode: NikonPressMode
    public let limits: Limits
    public private(set) var held = true
    public private(set) var releases = 0
    public private(set) var endRequested = false
    public private(set) var endedAt: Date?
    public private(set) var openedAt: Date?

    public init(mode: NikonPressMode, limits: Limits = Limits()) {
        self.mode = mode
        self.limits = limits
    }

    public mutating func didRelease() { releases += 1 }

    public mutating func shutterOpened(at now: Date) {
        if openedAt == nil { openedAt = now }
    }

    /// The button came up. Bulb closes; a burst stops chaining; one frame and Time carry on.
    public mutating func buttonUp(at now: Date) {
        guard held else { return }
        held = false
        if mode == .bulb { requestEnd(at: now) }
        if mode == .burst, endedAt == nil { endedAt = now }
    }

    /// End now: a second press in Time, focus leaving the window, the link closing.
    public mutating func requestEnd(at now: Date) {
        endRequested = true
        held = false
        if endedAt == nil { endedAt = now }
    }

    /// After a release finishes: whether to send another.
    public var releasesAgain: Bool {
        mode == .burst && held && !endRequested && releases < limits.burstReleases
    }

    /// While the shutter is open: whether to close it now.
    public func closesShutter(at now: Date) -> Bool {
        if endRequested { return true }
        if mode == .bulb && !held { return true }
        if let openedAt, now.timeIntervalSince(openedAt) >= limits.openShutter { return true }
        return false
    }

    /// While a release reports busy since `busySince`: whether to end it with TerminateCapture.
    public func endsBusyRelease(busySince: Date, at now: Date) -> Bool {
        switch mode {
        case .bulb, .time:
            // Some bodies may report a held shutter as plain busy rather than Bulb busy.
            if closesShutter(at: now) { return true }
            return now.timeIntervalSince(busySince) >= limits.openShutter
        case .burst:
            if let endedAt, now.timeIntervalSince(endedAt) >= limits.burstRunOn { return true }
            return now.timeIntervalSince(busySince) >= limits.busyFrame
        case .single:
            return now.timeIntervalSince(busySince) >= limits.busyFrame
        }
    }
}

public enum NikonStillError: Error, Equatable, Sendable {
    case notOffered(PTPOperation)
    /// The camera is in video mode.
    case notInPhotoMode
    case whileRecording
    case refused(PTPOperation, PTPResponse)
}

/// How a press ended.
public struct NikonShutterOutcome: Sendable, Equatable {
    public var releases: Int
    /// Whether TerminateCapture was sent.
    public var terminated: Bool
    public var failure: NikonReleaseState?
}

extension NikonCamera {
    /// Whether the camera lists the release, DeviceReady and TerminateCapture.
    public var offersStillRelease: Bool {
        guard let info else { return false }
        return info.supports(.initiateCaptureRecInMedia) && info.supports(.deviceReady)
    }

    /// Sends the release (parameters unverified). Not while recording.
    public func releaseShutter(autofocus: Bool) async throws {
        guard info?.supports(.initiateCaptureRecInMedia) ?? false else {
            throw NikonStillError.notOffered(.initiateCaptureRecInMedia)
        }
        if isRecording == true { throw NikonStillError.whileRecording }
        let request = PTPRequest(.initiateCaptureRecInMedia, NikonStillLayout.releaseParameters(autofocus: autofocus))
        let result = try await exclusive { try await session.send(request) }
        guard result.isOK else {
            if result.response == .invalidStatus { throw NikonStillError.notInPhotoMode }
            throw NikonStillError.refused(.initiateCaptureRecInMedia, result.response)
        }
    }

    /// One DeviceReady poll.
    public func releaseState() async throws -> NikonReleaseState {
        let result = try await exclusive { try await session.send(PTPRequest(.deviceReady)) }
        return NikonReleaseState(result.response)
    }

    /// Ends a Bulb or Time exposure or a running release. Frames already taken stay on the card.
    public func endRelease() async throws {
        guard info?.supports(.terminateCapture) ?? false else { throw NikonStillError.notOffered(.terminateCapture) }
        let result = try await exclusive {
            try await session.send(PTPRequest(.terminateCapture, NikonStillLayout.terminateParameters))
        }
        guard result.isOK else { throw NikonStillError.refused(.terminateCapture, result.response) }
    }
}

/// Runs one press against the camera: releases, polls, chains a burst, holds Bulb and Time open,
/// and always ends what it started. ``buttonUp()`` and ``requestEnd()`` may come from any thread.
public actor NikonShutterRunner {
    public let camera: NikonCamera
    public let autofocus: Bool
    public var pollInterval: Double
    private var press: NikonShutterPress

    public init(
        camera: NikonCamera, mode: NikonPressMode, autofocus: Bool,
        limits: NikonShutterPress.Limits = .init(), pollInterval: Double = 0.1
    ) {
        self.camera = camera
        self.autofocus = autofocus
        self.pollInterval = pollInterval
        press = NikonShutterPress(mode: mode, limits: limits)
    }

    public var mode: NikonPressMode { press.mode }
    public var state: NikonShutterPress { press }

    public func buttonUp() { press.buttonUp(at: Date()) }
    public func requestEnd() { press.requestEnd(at: Date()) }

    /// Runs the press to its end. Throws only when the first release is refused.
    public func run(frameTaken: @escaping @Sendable (Int) async -> Void = { _ in }) async throws -> NikonShutterOutcome {
        var outcome = NikonShutterOutcome(releases: 0, terminated: false, failure: nil)
        repeat {
            do {
                try await camera.releaseShutter(autofocus: autofocus)
            } catch {
                if press.releases == 0 { throw error }
                break
            }
            press.didRelease()
            outcome.releases = press.releases
            let busySince = Date()
            var finished = false
            while !finished {
                let state: NikonReleaseState
                do {
                    state = try await camera.releaseState()
                } catch {
                    // The link failed mid-release: one last try to close the shutter.
                    try? await camera.endRelease()
                    outcome.terminated = true
                    return outcome
                }
                let now = Date()
                switch state {
                case .done:
                    finished = true
                    await frameTaken(press.releases)
                case .busy:
                    if press.endsBusyRelease(busySince: busySince, at: now) {
                        try? await camera.endRelease()
                        outcome.terminated = true
                        finished = true
                    }
                case .shutterOpen:
                    press.shutterOpened(at: now)
                    if press.closesShutter(at: now) {
                        try? await camera.endRelease()
                        outcome.terminated = true
                        // The frame is written after the shutter closes: wait for it.
                        _ = try? await waitForDone()
                        await frameTaken(press.releases)
                        finished = true
                    }
                case .failed:
                    outcome.failure = state
                    return outcome
                }
                if !finished { try? await Task.sleep(for: .seconds(pollInterval)) }
            }
            if outcome.terminated { break }
        } while press.releasesAgain
        return outcome
    }

    private func waitForDone(polls: Int = 50) async throws -> NikonReleaseState {
        var last = NikonReleaseState.busy
        for _ in 0..<polls {
            last = try await camera.releaseState()
            if last != .busy && last != .shutterOpen { return last }
            try await Task.sleep(for: .seconds(pollInterval))
        }
        return last
    }
}
