import Darwin
import Foundation
import Testing

@testable import ViewfinderNikon
@testable import ViewfinderPTP

/// Runs Tools/fake_zr.py on a free port for one test, and stops it afterwards.
final class SimulatedCamera {
    let port: UInt16
    private let process = Process()
    // Signalled when the simulator exits. Process.waitUntilExit() is not used: called from a
    // Swift concurrency thread it can miss the exit and wait forever.
    private let exited = DispatchSemaphore(value: 0)
    private var stopped = false

    static let script = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Tools/fake_zr.py")

    static var isAvailable: Bool {
        FileManager.default.fileExists(atPath: script.path)
            && FileManager.default.isExecutableFile(atPath: "/usr/bin/env")
    }

    init(extraArguments: [String] = ["--paired", "--describe-all"]) throws {
        port = try Self.freePort()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-u", Self.script.path, "--port", String(port)] + extraArguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [exited] _ in exited.signal() }
        try process.run()
    }

    deinit {
        stop()
    }

    /// Sends the simulator a signal: SIGHUP fills the card mid-recording, SIGUSR1 turns the ISO
    /// dial, SIGUSR2 turns the body.
    func send(_ signal: Int32) {
        kill(process.processIdentifier, signal)
    }

    /// Stops the simulator, as if the camera went away.
    func stop() {
        guard !stopped else { return }
        stopped = true
        if process.isRunning { process.terminate() }
        if exited.wait(timeout: .now() + 3) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + 2)
        }
    }

    /// Connects once the simulator is listening (it takes a moment to start).
    func connect(timeout: Double = 10) async throws -> PTPIPTransport {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let link = PTPIPTransport()
            do {
                try await link.connect(host: "127.0.0.1", port: port, identity: testIdentity, timeout: 2)
                return link
            } catch PTPTransportError.connectionFailed where Date() < deadline {
                try await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    static func freePort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                bind(fd, pointer, length) == 0 && getsockname(fd, pointer, &length) == 0
            }
        }
        guard bound else { throw PTPTransportError.connectionFailed("no free port") }
        return UInt16(bigEndian: address.sin_port)
    }
}

let testIdentity = PTPIPTransport.Identity(guid: Data(repeating: 0x42, count: 16), name: "ViewfinderPTPTests")

@Suite("Against the simulated ZR", .enabled(if: SimulatedCamera.isAvailable), .timeLimit(.minutes(1)))
struct SimulatorTests {
    @Test func handshakeAndDiscovery() async throws {
        let camera = try SimulatedCamera()
        defer { withExtendedLifetime(camera) {} }
        let link = try await camera.connect()
        let responder = try #require(await link.responder)
        #expect(responder.name == "Nikon ZR (simulated)")
        #expect(responder.protocolVersion == 0x0001_0000)

        let session = PTPSession(transport: link)
        try await session.open()
        let info = try await session.readDeviceInfo()
        #expect(info.manufacturer == "Nikon Corporation")
        #expect(info.model == "ZR")
        #expect(info.operations.contains(.getDevicePropDescEx))

        let vendor = try await session.readVendorPropertyCodes()
        #expect(vendor.contains(PTPPropertyCode(0x0001_D001)))
        #expect(await session.advertisedProperties.contains(PTPPropertyCode(0xD1AA)))

        let cards = try await session.cards()
        #expect(cards.map(\.id) == [0x0001_0001, 0x0002_0001])
        #expect(cards.first?.info.maxCapacity == 128_000_000_000)
        #expect(cards.first?.info.freeSpaceInBytes == 97_000_000_000)
        await session.close()
    }

    @Test func describeReadWriteAndHearTheChange() async throws {
        let camera = try SimulatedCamera()
        defer { withExtendedLifetime(camera) {} }
        let session = PTPSession(transport: try await camera.connect())
        try await session.open()

        // Standard operation, 16-bit code in the answer.
        let iso = try await session.describe(PTPPropertyCode(0xD1AA))
        #expect(iso.dataType == .uint32)
        guard case let .enumeration(isoValues) = iso.form else { Issue.record("ISO has no list"); return }
        #expect(isoValues.count == 16)
        // Ex operation, 32-bit code.
        let tone = try await session.describe(PTPPropertyCode(0x0001_D001))
        #expect(tone.dataType == .uint8)
        #expect(tone.form == .enumeration([.unsigned(0), .unsigned(1), .unsigned(2)]))
        // 64-bit packed screen sizes.
        let sizes = try await session.describe(PTPPropertyCode(0xD0A0))
        #expect(sizes.dataType == .uint64)
        // A property with no list, and a read-only one.
        let battery = try await session.describe(PTPPropertyCode(0x5001))
        #expect(battery.form == .none && !battery.isWritable)
        #expect(try await session.value(of: PTPPropertyCode(0x5001)) == .unsigned(80))
        #expect(try await session.value(of: PTPPropertyCode(0x5011)).description.count == 17)

        #expect(try await session.value(of: PTPPropertyCode(0xD1AA)) == .unsigned(800))
        let events = session.events
        try await session.set(PTPPropertyCode(0xD1AA), to: .unsigned(1600))
        #expect(try await session.value(of: PTPPropertyCode(0xD1AA)) == .unsigned(1600))
        let event = try await withTimeout(5, "property-changed event") { () async -> PTPEvent? in
            for await event in events where event.code == .devicePropChanged { return event }
            return nil
        }
        #expect(event?.parameters.first == 0xD1AA)

        // The session refuses a value off the list without sending it; sent raw, the camera refuses.
        await #expect(throws: PTPSessionError.valueNotAllowed(PTPPropertyCode(0xD1AA), .unsigned(1234))) {
            try await session.set(PTPPropertyCode(0xD1AA), to: .unsigned(1234))
        }
        await #expect(throws: PTPSessionError.refused(.setDevicePropValue, .invalidDevicePropValue)) {
            try await session.setRaw(PTPPropertyCode(0xD1AA), Data([0xD2, 0x04, 0, 0]))
        }
        await session.close()
    }

    /// The simulator mirrors the ZR manual's frame size and rate table for each codec.
    @Test func frameSizesFollowTheCodec() async throws {
        let camera = try SimulatedCamera()
        defer { withExtendedLifetime(camera) {} }
        let session = PTPSession(transport: try await camera.connect())
        try await session.open()

        func listed() async throws -> [UInt64] {
            guard case let .enumeration(values) = try await session.describe(PTPPropertyCode(0xD0A0)).form else { return [] }
            return values.compactMap(\.uint64Value)
        }
        let h265 = try await listed()
        #expect(h265.count == 21)
        #expect(h265.contains(NikonScreenSize(width: 1920, height: 1080, framesPerSecond: 240).raw))
        #expect(!h265.contains(NikonScreenSize(width: 6048, height: 3402, framesPerSecond: 25).raw))

        // H.264 offers Full HD only; the frame size moves to a pair the codec lists.
        try await session.set(PTPPropertyCode(0xD0AF), to: .unsigned(0x0000_0801))
        let h264 = try await listed()
        #expect(h264.count == 5 && h264.allSatisfy { NikonScreenSize(raw: $0).width == 1920 })
        guard case let .unsigned(now) = try await session.value(of: PTPPropertyCode(0xD0A0)) else {
            Issue.record("no frame size"); return
        }
        #expect(now == NikonScreenSize(width: 1920, height: 1080, framesPerSecond: 25).raw)
        await session.close()
    }

    @Test func concurrentCallersAreServedInTurn() async throws {
        let camera = try SimulatedCamera()
        defer { withExtendedLifetime(camera) {} }
        let session = PTPSession(transport: try await camera.connect())
        try await session.open()
        _ = try await session.describe(PTPPropertyCode(0xD1AA))
        try await withThrowingTaskGroup(of: PTPValue.self) { group in
            for _ in 0..<40 {
                group.addTask { try await session.value(of: PTPPropertyCode(0xD1AA)) }
            }
            for try await value in group { #expect(value == .unsigned(800)) }
        }
        await session.close()
    }

    @Test func aSecondInitiatorIsTurnedAway() async throws {
        let camera = try SimulatedCamera()
        defer { withExtendedLifetime(camera) {} }
        let first = try await camera.connect()
        let second = PTPIPTransport()
        await #expect(throws: PTPTransportError.initRefused(reason: 2)) {
            try await second.connect(host: "127.0.0.1", port: camera.port, identity: testIdentity, timeout: 3)
        }
        await first.close()
    }
}

@Suite("Timeouts")
struct TimeoutTests {
    /// A listener that accepts TCP but never answers must not hang the app: the timeout has to
    /// cut the waiting read loose.
    @Test func silentCameraTimesOut() async throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                bind(fd, pointer, length) == 0 && listen(fd, 4) == 0 && getsockname(fd, pointer, &length) == 0
            }
        }
        try #require(ready)
        let port = UInt16(bigEndian: address.sin_port)

        let started = Date()
        let link = PTPIPTransport()
        await #expect(throws: PTPTransportError.timedOut("connecting to 127.0.0.1")) {
            try await link.connect(host: "127.0.0.1", port: port, identity: testIdentity, timeout: 0.5)
        }
        #expect(Date().timeIntervalSince(started) < 5)
    }
}
