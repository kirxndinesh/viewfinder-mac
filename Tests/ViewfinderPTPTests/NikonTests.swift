import Foundation
import Testing

@testable import ViewfinderNikon
@testable import ViewfinderPTP

// MARK: Parsing, no camera needed

@Suite("Nikon parsing")
struct NikonParsingTests {
    /// A 1024-byte header with the fields the ZR fills in, big-endian.
    static func header(recording: Bool = true, roll: UInt32 = 0x0002_8000) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 1024)
        func put16(_ value: UInt16, at offset: Int) {
            bytes[offset] = UInt8(value >> 8)
            bytes[offset + 1] = UInt8(value & 0xFF)
        }
        func put32(_ value: UInt32, at offset: Int) {
            for index in 0..<4 { bytes[offset + index] = UInt8((value >> (24 - 8 * UInt32(index))) & 0xFF) }
        }
        put16(6048, at: 16)
        put16(3400, at: 18)
        bytes[42] = 2
        bytes[43] = 1
        bytes[44] = 2
        bytes[45] = 1
        put16(600, at: 48); put16(500, at: 50); put16(3024, at: 52); put16(1700, at: 54)
        put16(200, at: 56); put16(220, at: 58); put16(1000, at: 60); put16(900, at: 62)
        bytes[824] = 12; bytes[825] = 30; bytes[826] = 7; bytes[827] = 6
        bytes[828] = recording ? 1 : 0
        bytes[831] = 1
        bytes[832] = 13; bytes[833] = 4; bytes[834] = 59; bytes[835] = 23
        bytes[839] = 2
        put32(roll, at: 840)           // 2.5 degrees
        put32(0xFFFF_8000, at: 844)    // -0.5 degrees
        put32(0xFFFF_FFFF, at: 848)    // marked unreliable
        return bytes
    }

    static let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0xFF, 0xD9, 0x00, 0xFF, 0xD9]

    @Test func headerFieldsAreBigEndian() throws {
        let frame = try NikonLiveViewFrame(Data(Self.header() + Self.jpeg + [0x00, 0x00, 0x00]))
        let header = frame.header
        #expect(header.length == 1024)
        #expect(header.wholeWidth == 6048 && header.wholeHeight == 3400)
        #expect(header.inFocus && header.subjectDetectionActive && !header.trackingActive)
        #expect(header.boxes == [
            NikonAFBox(width: 600, height: 500, centerX: 3024, centerY: 1700),
            NikonAFBox(width: 200, height: 220, centerX: 1000, centerY: 900),
        ])
        #expect(header.selectedBox == 1)
        #expect(header.isRecording == true)
        #expect(header.timecode?.description == "13:04:59:23")
        #expect(header.rotation == .gripDown)
        #expect(header.audio == NikonAudioLevels(peakLeft: 12, peakRight: 14, left: 7, right: 6))
        #expect(header.roll == 2.5)
        #expect(header.pitch == -0.5)
        #expect(header.yaw == nil)
    }

    @Test func jpegRunsToTheLastEndMarker() throws {
        let frame = try NikonLiveViewFrame(Data(Self.header() + Self.jpeg + [0x00, 0x00, 0x00]))
        #expect([UInt8](frame.jpeg) == Self.jpeg)
    }

    @Test func olderBodiesUseA512ByteHeader() throws {
        let frame = try NikonLiveViewFrame(Data(Array(Self.header().prefix(512)) + Self.jpeg))
        #expect(frame.header.length == 512)
        #expect(frame.header.wholeWidth == 6048)
        #expect(frame.header.isRecording == nil)
        #expect(frame.header.audio == nil)
        #expect(frame.header.roll == nil)
    }

    @Test func jpegIsFoundAnywhereInTheFirstTwoKilobytes() throws {
        let frame = try NikonLiveViewFrame(Data([UInt8](repeating: 0, count: 700) + Self.jpeg))
        #expect([UInt8](frame.jpeg) == Self.jpeg)
    }

    @Test func aPayloadWithoutAJPEGIsRejected() {
        #expect(throws: PTPDecodingError.self) {
            try NikonLiveViewFrame(Data(Self.header()))
        }
    }

    @Test func eventListParses() throws {
        var writer = ByteWriter()
        writer.u32(2)
        writer.u16(0x4006); writer.u16(1); writer.u32(0xD1AA)
        writer.u16(0xC10A); writer.u16(0)
        let events = try NikonEventList.parse(writer.data)
        #expect(events == [
            PTPEvent(code: .devicePropChanged, parameters: [0xD1AA]),
            PTPEvent(code: .movieRecordStarted),
        ])
        #expect(try NikonEventList.parse(Data()) == [])
    }

    @Test func eventListRejectsGarbage() {
        var writer = ByteWriter()
        writer.u32(1_000_000)
        #expect(throws: PTPDecodingError.self) { try NikonEventList.parse(writer.data) }
        var short = ByteWriter()
        short.u32(1); short.u16(0x4006); short.u16(2); short.u32(1)
        #expect(throws: PTPDecodingError.self) { try NikonEventList.parse(short.data) }
    }

    @Test func duplicatesInsideTheWindowAreMerged() {
        var deduplicator = NikonEventDeduplicator(window: 2)
        let start = Date()
        let event = PTPEvent(code: .devicePropChanged, parameters: [0xD1AA])
        let first = deduplicator.admit(event, at: start)
        let repeated = deduplicator.admit(event, at: start.addingTimeInterval(1))
        let other = deduplicator.admit(PTPEvent(code: .devicePropChanged, parameters: [0xD1A9]), at: start)
        let later = deduplicator.admit(event, at: start.addingTimeInterval(3.5))
        #expect(first && !repeated && other && later)
    }

    @Test func pairingCodeForms() {
        #expect(NikonPairingCode.decode(Data("4821".utf8)) == "4821")
        #expect(NikonPairingCode.decode(Data("4821".utf8) + Data([0, 0])) == "4821")
        #expect(NikonPairingCode.decode(Data([0x34, 0, 0x38, 0, 0x32, 0, 0x31, 0])) == "4821")
        #expect(NikonPairingCode.decode(Data([4, 0x34, 0x38, 0x32, 0x31])) == "4821")
        #expect(NikonPairingCode.decode(Data([0xD5, 0x12, 0, 0])) == "4821")
        #expect(NikonPairingCode.decode(Data()) == nil)
    }

    @Test func clockTextRoundTrips() throws {
        let zone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let date = try #require(NikonCamera.parseClock("20261209T081530", timeZone: zone))
        #expect(NikonCamera.formatClock(date, timeZone: zone) == "20261209T081530")
        #expect(NikonCamera.parseClock("20261209T081530.5", timeZone: zone) == date)
        #expect(NikonCamera.parseClock("not a date") == nil)
    }

    @Test func propertySupportFollowsTheCamerasLists() {
        let info = NikonCameraInfo(
            manufacturer: "Nikon", model: "ZR", firmware: "2.00", serialNumber: "0000",
            operations: [], events: [], standardProperties: [PTPPropertyCode(0x5001)],
            vendorProperties: [PTPPropertyCode(0xD1AA), PTPPropertyCode(0x0001_D000)])
        #expect(info.supports(PTPPropertyCode(0x5001)))
        #expect(!info.supports(PTPPropertyCode(0x5011)))
        #expect(info.supports(PTPPropertyCode(0xD1AA)))
        #expect(info.supports(PTPPropertyCode(0x0001_D1AA)))   // masked, it is listed
        #expect(info.supports(PTPPropertyCode(0x0001_D000)))
        #expect(!info.supports(PTPPropertyCode(0xD000)))       // a different setting from 0x0001D000
        #expect(!info.supports(PTPPropertyCode(0xD1A9)))
        let unknown = NikonCameraInfo(
            manufacturer: "", model: "", firmware: "", serialNumber: "", operations: [], events: [],
            standardProperties: [], vendorProperties: [])
        #expect(unknown.supports(PTPPropertyCode(0xD1A9)))
    }
}

// MARK: Against the simulator

/// Keeps everything a stream delivers, so a test can wait for something without owning the
/// stream's only iterator.
actor Recorder<Element: Sendable> {
    private(set) var items: [Element] = []
    func add(_ item: Element) { items.append(item) }

    nonisolated func follow(_ stream: AsyncStream<Element>) -> Task<Void, Never> {
        Task { for await item in stream { await self.add(item) } }
    }
}

/// Polls `condition` until it holds or `seconds` pass.
func eventually(_ seconds: Double = 5, _ condition: () async -> Bool) async throws -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if await condition() { return true }
        try await Task.sleep(for: .milliseconds(50))
    }
    return await condition()
}

final class AnsweringOperator: NikonPairingDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var codes: [String] = []
    let answer: Bool
    init(answer: Bool) { self.answer = answer }
    var shownCodes: [String] { lock.withLock { codes } }
    func confirmPairing(code: String) async -> Bool {
        lock.withLock { codes.append(code) }
        return answer
    }
}

@Suite(
    "Nikon runtime against the simulated ZR", .enabled(if: SimulatedCamera.isAvailable), .serialized,
    .timeLimit(.minutes(1)))
struct NikonRuntimeTests {
    static let movieISO = PTPPropertyCode(0xD1AA)
    static let effectiveISO = PTPPropertyCode(0xD0B5)

    func connected(_ simulator: SimulatedCamera) async throws -> NikonCamera {
        NikonCamera(transport: try await simulator.connect(), kind: .wifi)
    }

    @Test func pairingShowsTheCodeAndGrantsControl() async throws {
        let simulator = try SimulatedCamera(extraArguments: ["--confirm-after", "0.3"])
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        let person = AnsweringOperator(answer: true)
        let info = try await camera.establish(pairing: person)
        #expect(person.shownCodes == ["4821"])
        #expect(info.model == "ZR")
        #expect(info.supports(.getLiveViewImageEx))
        #expect(!info.vendorProperties.isEmpty)
        await camera.close()
    }

    /// Some bodies end the link when OK is pressed instead of granting control on it. That is a
    /// pairing that worked: the same initiator dials again and is let in without a code. The app's
    /// controller relies on both halves (CameraController.pairAndReconnect).
    @Test func aBodyThatDropsTheLinkAfterPairingLetsTheSameMacBackIn() async throws {
        let simulator = try SimulatedCamera(extraArguments: ["--confirm-after", "0.3", "--pairing-drops-link"])
        defer { withExtendedLifetime(simulator) {} }
        let first = try await connected(simulator)
        let person = AnsweringOperator(answer: true)
        do {
            _ = try await first.establish(pairing: person)
            Issue.record("the body should have ended the confirming link")
        } catch let error as NikonCameraError {
            // The link ending is not a refusal.
            #expect(![.pairingDeclined, .pairingTimedOut, .needsPairing, .pairingUnavailable].contains(error))
        } catch {}
        #expect(person.shownCodes == ["4821"])
        await first.close()

        let second = try await connected(simulator)
        let again = AnsweringOperator(answer: true)
        let info = try await second.establish(pairing: again)
        #expect(again.shownCodes.isEmpty)
        #expect(info.model == "ZR")
        await second.close()
    }

    @Test func anUnknownMacIsToldToPair() async throws {
        let simulator = try SimulatedCamera(extraArguments: [])
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        await #expect(throws: NikonCameraError.needsPairing) { try await camera.establish() }
        #expect(await camera.isClosed)
    }

    @Test func aDeclinedCodeStopsPairing() async throws {
        let simulator = try SimulatedCamera(extraArguments: [])
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        await #expect(throws: NikonCameraError.pairingDeclined) {
            try await camera.establish(pairing: AnsweringOperator(answer: false))
        }
    }

    @Test func aPairedCameraSkipsTheCode() async throws {
        let simulator = try SimulatedCamera()
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        let person = AnsweringOperator(answer: true)
        try await camera.establish(pairing: person)
        #expect(person.shownCodes.isEmpty)
        await camera.close()
    }

    @Test func liveViewStreamsFramesWithTheirHeaders() async throws {
        let simulator = try SimulatedCamera()
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        try await camera.establish()
        let frames = Recorder<NikonLiveViewFrame>()
        let following = frames.follow(camera.frames)
        try await camera.startLiveView()
        #expect(try await eventually { await frames.items.count >= 5 })
        let last = try #require(await frames.items.last)
        #expect(last.header.wholeWidth == 6048)
        #expect(last.header.boxes.count == 1)
        #expect(last.header.timecode?.running == true)
        #expect(Array(last.jpeg.prefix(2)) == [0xFF, 0xD8])
        #expect(await camera.lastHeader != nil)
        await camera.stopLiveView()
        await camera.close()
        await following.value
    }

    @Test func movingTheAFPointShowsInTheHeader() async throws {
        let simulator = try SimulatedCamera()
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        try await camera.establish()
        try await camera.startLiveView()
        try await camera.moveAFPoint(x: 1000, y: 800)
        #expect(try await eventually {
            await camera.lastHeader?.boxes.first.map { ($0.centerX, $0.centerY) == (1000, 800) } ?? false
        })
        await camera.close()
    }

    @Test func focusDrivesReportTheirResult() async throws {
        let simulator = try SimulatedCamera()
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        try await camera.establish()
        try await camera.startLiveView()
        #expect(try await camera.driveFocus(.far, pulses: 100) == .moved)
        #expect(try await camera.driveFocus(.near, pulses: 32_767) == .endOfTravel)
        await camera.close()
    }

    @Test func focusDrivesAreRefusedInMF() async throws {
        let simulator = try SimulatedCamera(extraArguments: ["--paired", "--focus-mode", "mf"])
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        try await camera.establish()
        #expect(try await camera.driveFocus(.far, pulses: 100) == .refused(.deviceBusy))
        await camera.close()
    }

    @Test(arguments: ["socket", "poll", "both"])
    func recordingEventsArriveOnce(delivery: String) async throws {
        let simulator = try SimulatedCamera(extraArguments: ["--paired", "--event-delivery", delivery])
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        try await camera.establish()
        let updates = Recorder<NikonCameraUpdate>()
        let following = updates.follow(camera.updates)
        try await camera.startRecording()
        let started = NikonCameraUpdate.event(PTPEvent(code: .movieRecordStarted))
        #expect(try await eventually { await updates.items.contains(started) })
        // Give a second copy (from the other channel, in "both") time to arrive.
        try await Task.sleep(for: .milliseconds(1500))
        #expect(await updates.items.filter { $0 == started }.count == 1)
        try await camera.stopRecording()
        await camera.close()
        await following.value
    }

    @Test func aChangedPropertyIsReadBack() async throws {
        let simulator = try SimulatedCamera()
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        try await camera.establish()
        let updates = Recorder<NikonCameraUpdate>()
        let following = updates.follow(camera.updates)
        try await camera.session.set(Self.movieISO, to: .unsigned(1600))
        let expected = try PTPValue.unsigned(1600).encoded(as: .uint32)
        #expect(try await eventually {
            await updates.items.contains(.propertyChanged(Self.movieISO, expected))
        })
        // The simulator also changes the effective ISO, and says so.
        #expect(try await eventually {
            await updates.items.contains { if case .propertyChanged(Self.effectiveISO, _) = $0 { true } else { false } }
        })
        #expect(await camera.lastValue(of: Self.movieISO) == expected)
        await camera.close()
        await following.value
    }

    @Test func watchedPropertiesAreRefreshed() async throws {
        let simulator = try SimulatedCamera()
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        try await camera.establish()
        await camera.watch([Self.movieISO, Self.movieISO, PTPPropertyCode(0x5001)])
        #expect(try await eventually { await camera.lastValue(of: Self.movieISO) != nil })
        #expect(try await eventually { await camera.lastValue(of: PTPPropertyCode(0x5001)) != nil })
        await camera.close()
    }

    @Test func theClockIsSetOnceWhenItDrifts() async throws {
        let simulator = try SimulatedCamera()
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        try await camera.establish()
        #expect(try await camera.syncClock() == .skippedRecordingStateUnknown)
        try await camera.startLiveView()
        #expect(try await eventually { await camera.isRecording == false })
        let now = Date()
        guard case let .set(offset) = try await camera.syncClock(to: now) else {
            Issue.record("the simulator's clock runs 4 minutes behind, so it should have been set")
            return
        }
        #expect((-245)...(-235) ~= offset)
        // The body keeps whole seconds, so the read-back can be up to a second off.
        guard case let .alreadyInSync(drift) = try await camera.syncClock(to: now) else {
            Issue.record("a clock set a moment ago should already be in sync")
            return
        }
        #expect(abs(drift) <= 1)
        await camera.close()
    }

    @Test func theClockIsLeftAloneDuringARecording() async throws {
        let simulator = try SimulatedCamera()
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        try await camera.establish()
        try await camera.startRecording()   // no live view, so no header to say so
        #expect(try await camera.syncClock() == .skippedWhileRecording)
        try await camera.stopRecording()
        #expect(await camera.isRecording == false)
        await camera.close()
    }

    @Test(arguments: ["socket", "poll"])
    func aRecordingTheCameraEndsIsNoticed(delivery: String) async throws {
        let simulator = try SimulatedCamera(extraArguments: ["--paired", "--event-delivery", delivery])
        defer { withExtendedLifetime(simulator) {} }
        let camera = try await connected(simulator)
        try await camera.establish()
        try await camera.startRecording()
        #expect(await camera.isRecording == true)
        // The card fills: the body stops on its own and says so with an event, nothing from here.
        simulator.send(SIGHUP)
        #expect(try await eventually { await camera.isRecording == false })
        await camera.close()
    }

    @Test func aVanishedCameraIsReported() async throws {
        let simulator = try SimulatedCamera()
        let camera = try await connected(simulator)
        try await camera.establish()
        let updates = Recorder<NikonCameraUpdate>()
        let following = updates.follow(camera.updates)
        simulator.stop()
        #expect(try await eventually(20) {
            await updates.items.contains { if case .linkLost = $0 { true } else { false } }
        })
        #expect(await camera.isClosed)
        await following.value
    }
}
