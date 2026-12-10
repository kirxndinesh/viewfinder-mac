import Foundation
import Testing

@testable import ViewfinderNikon
@testable import ViewfinderPTP

// MARK: Camera tools (batch 4)
//
// Only Format's parameters are sourced. For the other tools these tests prove the plumbing:
// that a tool is sent only when the camera lists it, that the simulator-only gate holds, and
// that what the app shows is what the camera reports back. They don't prove the parameters.

@Suite("Camera tools")
struct NikonToolsTests {
    @Test func theSimulatorGateOpensOnlyForTheSimulator() {
        #expect(NikonSimulatorGate.isSimulator(kind: .wifi, host: "127.0.0.1", firmware: "V1.00 (simulated)"))
        #expect(NikonSimulatorGate.isSimulator(kind: .wifi, host: "::1", firmware: "V1.00 (simulated)"))
        // Your ZR's address, even with a firmware string that claims to be the simulator.
        #expect(!NikonSimulatorGate.isSimulator(kind: .wifi, host: "192.168.1.1", firmware: "V1.00 (simulated)"))
        #expect(!NikonSimulatorGate.isSimulator(kind: .wifi, host: "127.0.0.1", firmware: "V2.00"))
        #expect(!NikonSimulatorGate.isSimulator(kind: .usb, host: nil, firmware: "V1.00 (simulated)"))
        #expect(!NikonSimulatorGate.isSimulator(kind: .wifi, host: nil, firmware: nil))
    }

    @Test func onlyFormatHasSourcedParametersAndTheRiskyOnesAskFirst() {
        #expect(NikonCameraTool.allCases.filter(\.parametersSourced) == [.formatCard])
        #expect(Set(NikonCameraTool.allCases.filter(\.needsConfirmation)) == [.pixelMapping, .resetMenus, .formatCard])
        #expect(Set(NikonCameraTool.allCases.filter(\.simulatorOnlyUntilSourced)) == [.pixelMapping, .resetMenus])
    }
}

@Suite("Camera tools on the simulator", .serialized, .enabled(if: SimulatedCamera.isAvailable), .timeLimit(.minutes(1)))
struct NikonToolsSimulatorTests {
    func ready(_ arguments: [String] = ["--paired", "--describe-all"]) async throws
        -> (SimulatedCamera, NikonCamera)
    {
        let simulator = try SimulatedCamera(extraArguments: arguments)
        let camera = NikonCamera(transport: try await simulator.connect(), kind: .wifi)
        try await camera.establish()
        return (simulator, camera)
    }

    @Test func toolsTheCameraDoesNotListAreNotSent() async throws {
        let (simulator, camera) = try await ready(["--paired", "--no-camera-tools"])
        defer { withExtendedLifetime(simulator) {} }
        for tool in NikonCameraTool.allCases {
            #expect(await camera.offers(tool) == false, "\(tool)")
        }
        await #expect(throws: NikonToolError.notOffered(.powerZoom)) {
            try await camera.powerZoom(.tele, speed: .slow)
        }
        await #expect(throws: NikonToolError.notOffered(.formatCard)) {
            try await camera.format(storageID: 0x0001_0001)
        }
        await camera.close()
    }

    @Test func formatErasesOnlyTheChosenCard() async throws {
        let (simulator, camera) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        let before = try await camera.session.cards()
        let first = try #require(before.first { $0.id == 0x0001_0001 })
        let second = try #require(before.first { $0.id == 0x0002_0001 })
        #expect(first.info.freeSpaceInBytes < first.info.maxCapacity)

        try await camera.format(storageID: first.id)
        let after = try await camera.session.cards()
        #expect(after.first { $0.id == first.id }?.info.freeSpaceInBytes == first.info.maxCapacity)
        #expect(after.first { $0.id == second.id }?.info == second.info, "the other card is untouched")
        await camera.close()
    }

    @Test func formatIsNotSentWhileRecording() async throws {
        let (simulator, camera) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        try await camera.startRecording()
        await #expect(throws: NikonToolError.whileRecording(.formatCard)) {
            try await camera.format(storageID: 0x0001_0001)
        }
        try await camera.stopRecording()
        let card = try await camera.session.cards().first { $0.id == 0x0001_0001 }
        #expect(card.map { $0.info.freeSpaceInBytes < $0.info.maxCapacity } == true, "nothing was erased")
        await camera.close()
    }

    @Test func powerZoomMovesRecallsAPositionAndYieldsToTheCameraZoom() async throws {
        let (simulator, camera) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        #expect(try await camera.powerZoom(.tele, speed: .fast) == 310)
        #expect(try await camera.powerZoom(.wide, speed: .slow) == 305)
        // A remembered position is reached by driving and reading the position back.
        #expect(try await camera.zoom(toPosition: 120) == 120)
        #expect(try await camera.zoom(toPosition: 700) == 700)

        // The camera's own magnify blocks power zoom, as RED's code expects.
        try await camera.session.set(PTPPropertyCode(0xD1BD), to: .unsigned(2))
        await #expect(throws: NikonToolError.refused(.powerZoom, .invalidStatus)) {
            try await camera.powerZoom(.tele, speed: .slow)
        }
        await camera.close()
    }

    @Test func monitorFlickerAndTrackingReadTheCameraBack() async throws {
        let (simulator, camera) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        #expect(try await camera.setMonitor(off: true) == true)
        #expect(try await camera.session.value(of: NikonToolCode.monitorOff) == .unsigned(1))
        #expect(try await camera.setMonitor(off: false) == false)
        #expect(try await camera.setFlickerReductionShutter(9_800) == 9_800)
        try await camera.startTracking()
        await camera.close()
    }

    @Test func pixelMappingAndResetReachOnlyTheSimulator() async throws {
        // Posing as a real body: both are refused here, before anything is sent.
        do {
            let (simulator, camera) = try await ready(["--paired", "--describe-all", "--firmware", "V2.00"])
            defer { withExtendedLifetime(simulator) {} }
            #expect(await camera.isSimulator() == false)
            let timecode = PTPPropertyCode(0xD1FB)
            try await camera.session.set(timecode, to: .unsigned(0))
            await #expect(throws: NikonToolError.simulatorOnly(.resetMenus)) { try await camera.resetMenus() }
            await #expect(throws: NikonToolError.simulatorOnly(.pixelMapping)) { try await camera.pixelMapping() }
            #expect(try await camera.session.value(of: timecode) == .unsigned(0), "no reset reached the camera")
            #expect(try await camera.session.send(PTPRequest(.deviceReady)).response == .ok, "no pixel mapping running")
            await camera.close()
        }
        // The simulator itself: both run.
        do {
            let (simulator, camera) = try await ready()
            defer { withExtendedLifetime(simulator) {} }
            #expect(await camera.isSimulator())
            let timecode = PTPPropertyCode(0xD1FB)
            try await camera.session.set(timecode, to: .unsigned(0))
            try await camera.resetMenus()
            #expect(try await camera.session.value(of: timecode) == .unsigned(1), "back to its initial value")
            let started = Date()
            try await camera.pixelMapping(timeout: 10)
            #expect(Date().timeIntervalSince(started) > 1, "waited for the camera to finish")
            await camera.close()
        }
    }
}
