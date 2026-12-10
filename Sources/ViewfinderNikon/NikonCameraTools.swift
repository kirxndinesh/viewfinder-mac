import Foundation
import ViewfinderPTP

/// The camera tools beyond the basic set: power zoom, subject tracking, the flicker-reduction
/// shutter, the camera's monitor, pixel mapping, menu reset and card format.
///
/// Each is sent only when the camera lists its command in DeviceInfo. Only Format has a sourced
/// parameter layout (standard PTP FormatStore). The others use the guesses in
/// ``NikonUnsourcedLayout`` and are labelled "parameters unverified" wherever they appear.
public enum NikonCameraTool: String, CaseIterable, Sendable {
    case powerZoom
    case startTracking
    case flickerReductionShutter
    case monitorOff
    case pixelMapping
    case resetMenus
    case formatCard

    public var operation: PTPOperation {
        switch self {
        case .powerZoom: .powerZoom
        case .startTracking: .startTracking
        case .flickerReductionShutter: .flickerReductionShutter
        case .monitorOff: .monitorOff
        case .pixelMapping: .pixelMapping
        case .resetMenus: .resetMenu
        case .formatCard: .formatStore
        }
    }

    public var name: String {
        switch self {
        case .powerZoom: "Power zoom"
        case .startTracking: "Start subject tracking"
        case .flickerReductionShutter: "Flicker reduction shutter"
        case .monitorOff: "Camera monitor off"
        case .pixelMapping: "Pixel mapping"
        case .resetMenus: "Reset menus"
        case .formatCard: "Format memory card"
        }
    }

    /// Only Format's parameters are sourced: it is standard PTP FormatStore with the card's
    /// storage ID, as RED sends it.
    public var parametersSourced: Bool { self == .formatCard }

    /// Pixel mapping and menu reset go only to the simulator until their parameters are sourced.
    public var simulatorOnlyUntilSourced: Bool { self == .pixelMapping || self == .resetMenus }

    /// Changes or erases something on the camera, so it needs a confirmation each time.
    public var needsConfirmation: Bool { self == .pixelMapping || self == .resetMenus || self == .formatCard }
}

/// Which way a power-zoom lens moves.
public enum NikonZoomDirection: UInt32, Sendable, CaseIterable {
    case wide = 1
    case tele = 2
}

/// How fast a power-zoom lens moves.
public enum NikonZoomSpeed: UInt32, Sendable, CaseIterable {
    case slow = 1
    case medium = 2
    case fast = 3
}

/// Parameter layouts that are NOT sourced. RED passes a parameter array to each of these commands
/// and that array was never read, so these are Viewfinder's guesses, modelled on MfDrive
/// (direction, then amount). They are kept together so that sourcing one is a one-line change.
public enum NikonUnsourcedLayout {
    public static func powerZoom(_ direction: NikonZoomDirection, speed: NikonZoomSpeed) -> [UInt32] {
        [direction.rawValue, speed.rawValue]
    }
    public static let startTracking: [UInt32] = []
    /// The shutter in the same units the camera reports at 0x1D03D.
    public static func flickerReductionShutter(_ value: UInt32) -> [UInt32] { [value] }
    public static func monitor(off: Bool) -> [UInt32] { [off ? 1 : 0] }
    public static let pixelMapping: [UInt32] = []
    public static let resetMenus: [UInt32] = []
}

public enum NikonToolError: Error, Equatable, Sendable {
    /// The camera doesn't list this command.
    case notOffered(NikonCameraTool)
    /// Pixel mapping and menu reset have unsourced parameters and go only to the simulator.
    case simulatorOnly(NikonCameraTool)
    /// Not while the camera is recording.
    case whileRecording(NikonCameraTool)
    case refused(NikonCameraTool, PTPResponse)
    /// The camera was still busy when Viewfinder stopped waiting.
    case stillBusy(NikonCameraTool)
}

/// Tells the simulator (`Tools/fake_zr.py`) from a real camera.
public enum NikonSimulatorGate {
    /// True only for a Wi-Fi link to this Mac's own address whose firmware says "(simulated)".
    /// A real ZR is never at a loopback address, and the firmware text alone is not trusted.
    public static func isSimulator(kind: NikonLinkKind, host: String?, firmware: String?) -> Bool {
        guard kind == .wifi, let host, let firmware else { return false }
        let loopback: Set<String> = ["127.0.0.1", "::1", "localhost"]
        return loopback.contains(host.lowercased()) && firmware.contains("(simulated)")
    }
}

/// Settings the tools read back.
public enum NikonToolCode {
    /// Whether the camera's monitor is off (RED reads it after the command).
    public static let monitorOff = PTPPropertyCode(0xD1BA)
    /// The power-zoom lens position.
    public static let powerZoomPosition = PTPPropertyCode(0x0001_D073)
    /// The flicker-reduction shutter speed in use.
    public static let flickerReductionShutter = PTPPropertyCode(0x0001_D03D)
}

extension NikonCamera {
    /// Whether the camera lists the tool's command.
    public func offers(_ tool: NikonCameraTool) -> Bool {
        info?.supports(tool.operation) ?? false
    }

    /// Whether this link is the simulator. See ``NikonSimulatorGate``.
    public func isSimulator() async -> Bool {
        let host: String? = if let wifi = link as? PTPIPTransport { await wifi.host } else { nil }
        return NikonSimulatorGate.isSimulator(kind: kind, host: host, firmware: info?.firmware)
    }

    private func requireOffered(_ tool: NikonCameraTool) throws {
        guard offers(tool) else { throw NikonToolError.notOffered(tool) }
    }

    private func requireNotRecording(_ tool: NikonCameraTool) throws {
        if isRecording == true { throw NikonToolError.whileRecording(tool) }
    }

    private func readNumber(_ code: PTPPropertyCode) async -> UInt64? {
        guard let value = try? await session.value(of: code) else { return nil }
        return value.uint64Value ?? value.int64Value.map { UInt64(max(0, $0)) }
    }

    // MARK: Power zoom (parameters unverified)

    /// Drives a power-zoom lens one step and returns the position read back from 0x1D073.
    @discardableResult
    public func powerZoom(_ direction: NikonZoomDirection, speed: NikonZoomSpeed) async throws -> UInt64? {
        try requireOffered(.powerZoom)
        let tool = NikonCameraTool.powerZoom
        let operation = tool.operation
        let parameters = NikonUnsourcedLayout.powerZoom(direction, speed: speed)
        return try await exclusive {
            let result = try await session.send(PTPRequest(operation, parameters))
            guard result.isOK else { throw NikonToolError.refused(tool, result.response) }
            _ = try await waitUntilReady(polls: 20, interval: 0.05)
            return await readNumber(NikonToolCode.powerZoomPosition)
        }
    }

    /// Drives the zoom toward a remembered position, reading 0x1D073 after each step. Stops when
    /// within `tolerance`, when the lens stops moving, or after `maxSteps`. Returns where it ended.
    public func zoom(
        toPosition target: UInt64, tolerance: UInt64 = 2, speed: NikonZoomSpeed = .medium, maxSteps: Int = 60
    ) async throws -> UInt64? {
        try requireOffered(.powerZoom)
        guard var position = await readNumber(NikonToolCode.powerZoomPosition) else { return nil }
        var stalled = 0
        for _ in 0..<maxSteps {
            let distance = position > target ? position - target : target - position
            if distance <= tolerance { return position }
            // Slow down near the target so the last steps don't overshoot.
            let step: NikonZoomSpeed = distance > 40 ? speed : .slow
            guard let next = try await powerZoom(position < target ? .tele : .wide, speed: step) else {
                return nil
            }
            stalled = next == position ? stalled + 1 : 0
            position = next
            if stalled >= 2 { return position }
        }
        return position
    }

    // MARK: Subject tracking (parameters unverified)

    public func startTracking() async throws {
        try requireOffered(.startTracking)
        let result = try await session.send(PTPRequest(.startTracking, NikonUnsourcedLayout.startTracking))
        guard result.isOK else { throw NikonToolError.refused(.startTracking, result.response) }
    }

    // MARK: Flicker-reduction shutter (parameters unverified)

    /// Sends a flicker-reduction shutter value and returns what the camera then reports at 0x1D03D.
    @discardableResult
    public func setFlickerReductionShutter(_ value: UInt32) async throws -> UInt64? {
        try requireOffered(.flickerReductionShutter)
        let result = try await session.send(
            PTPRequest(.flickerReductionShutter, NikonUnsourcedLayout.flickerReductionShutter(value)))
        guard result.isOK else { throw NikonToolError.refused(.flickerReductionShutter, result.response) }
        return await readNumber(NikonToolCode.flickerReductionShutter)
    }

    // MARK: Camera monitor (parameters unverified)

    /// Turns the camera's own monitor off or on, then reads 0xD1BA as RED does. Returns the
    /// camera's reported state (true = off), or nil when it can't be read.
    @discardableResult
    public func setMonitor(off: Bool) async throws -> Bool? {
        try requireOffered(.monitorOff)
        let result = try await session.send(PTPRequest(.monitorOff, NikonUnsourcedLayout.monitor(off: off)))
        guard result.isOK else { throw NikonToolError.refused(.monitorOff, result.response) }
        return await readNumber(NikonToolCode.monitorOff).map { $0 != 0 }
    }

    // MARK: Maintenance

    /// Pixel mapping. Simulator only until its parameters are sourced. Waits until the camera is
    /// ready again; RED waits for a completion event whose code isn't sourced.
    public func pixelMapping(timeout: Double = 30) async throws {
        try requireOffered(.pixelMapping)
        guard await isSimulator() else { throw NikonToolError.simulatorOnly(.pixelMapping) }
        try requireNotRecording(.pixelMapping)
        try await exclusive {
            let result = try await session.send(PTPRequest(.pixelMapping, NikonUnsourcedLayout.pixelMapping))
            guard result.isOK else { throw NikonToolError.refused(.pixelMapping, result.response) }
            let polls = max(1, Int(timeout / 0.25))
            let ready = try await waitUntilReady(polls: polls, interval: 0.25)
            if ready == .deviceBusy { throw NikonToolError.stillBusy(.pixelMapping) }
        }
    }

    /// Resets the camera's menus. Simulator only until its parameters are sourced.
    public func resetMenus() async throws {
        try requireOffered(.resetMenus)
        guard await isSimulator() else { throw NikonToolError.simulatorOnly(.resetMenus) }
        try requireNotRecording(.resetMenus)
        let result = try await session.send(PTPRequest(.resetMenu, NikonUnsourcedLayout.resetMenus))
        guard result.isOK else { throw NikonToolError.refused(.resetMenus, result.response) }
    }

    /// Formats the card with this storage ID: standard PTP FormatStore, as RED sends it. Everything
    /// on the card is erased. Not while recording.
    public func format(storageID: UInt32) async throws {
        try requireOffered(.formatCard)
        try requireNotRecording(.formatCard)
        let result = try await session.send(PTPRequest(.formatStore, [storageID]))
        guard result.isOK else { throw NikonToolError.refused(.formatCard, result.response) }
    }
}
