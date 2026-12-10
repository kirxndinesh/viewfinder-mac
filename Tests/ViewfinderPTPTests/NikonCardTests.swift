import Foundation
import Testing

@testable import ViewfinderNikon
@testable import ViewfinderPTP

// MARK: Cards and photo mode (batches 5 and 6)
//
// ObjectInfo, partial reads and delete are standard PTP. The 4 GiB operations, the rating
// property and the release layouts come from OpenCine's notes: these tests prove the plumbing
// and the safety rules on the simulator, not that a ZR answers the same way.

@Suite("Card files")
struct NikonCardUnitTests {
    @Test func objectInfoRoundTripsAndToleratesAMissingTail() throws {
        let info = PTPObjectInfo(
            storageID: 0x0001_0001, format: 0x3801, protectionStatus: 1, compressedSize: 1234,
            imageWidth: 6048, imageHeight: 4032, filename: "DSC_0001.JPG", captureDate: "20261209T043000")
        let parsed = try PTPObjectInfo.parse(info.encoded())
        #expect(parsed == info)
        #expect(parsed.isProtected)
        #expect(!parsed.needsSizeQuery)

        // A camera that stops after the file name.
        var short = ByteWriter()
        short.append(info.encoded().prefix(52))
        short.ptpString("C0002.MOV")
        let cut = try PTPObjectInfo.parse(short.data)
        #expect(cut.filename == "C0002.MOV")
        #expect(cut.captureDate.isEmpty)

        let large = PTPObjectInfo(storageID: 1, format: 0x300D, compressedSize: 0xFFFF_FFFF, filename: "C0002.MOV")
        #expect(large.needsSizeQuery)
        #expect(NikonCardItem(handle: 7, info: large)?.size == nil)
    }

    @Test func dateTimesParseWithAndWithoutZones() throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        let plain = try #require(PTPDateTime.parse("20261209T043000", timeZone: utc))
        #expect(plain.timeIntervalSince1970 == 1_796_790_600)
        #expect(PTPDateTime.parse("20261209T043000.5", timeZone: utc) == plain)
        #expect(PTPDateTime.parse("20261209T043000Z", timeZone: TimeZone(secondsFromGMT: 3600)!) == plain)
        #expect(PTPDateTime.parse("20261209T100000+0530", timeZone: utc) == plain)
        #expect(PTPDateTime.parse("2026-12-09 04:30", timeZone: utc) == nil)
        #expect(PTPDateTime.parse("20261309T043000", timeZone: utc) == nil)
        #expect(PTPDateTime.parse("", timeZone: utc) == nil)
    }

    @Test func readsUseTheExtendedOperationOnlyPast4GiB() throws {
        let four: UInt64 = 1 << 32
        let small = try #require(
            try PTPPartialRead.plan(handle: 9, offset: 100, maximum: 4096, fileSize: 1000, extendedReadOffered: true))
        #expect(small.operation == .getPartialObject)
        #expect(small.parameters == [9, 100, 900])
        #expect(small.count == 900)

        // Ends exactly at 4 GiB - 1: still standard.
        let edge = try #require(
            try PTPPartialRead.plan(handle: 9, offset: four - 101, maximum: 100, fileSize: four + 10, extendedReadOffered: true))
        #expect(edge.operation == .getPartialObject)

        // Crosses 4 GiB: extended, with the offset and count split into low and high words.
        let across = try #require(
            try PTPPartialRead.plan(handle: 9, offset: four - 10, maximum: 100, fileSize: four + 500, extendedReadOffered: true))
        #expect(across.operation == .getPartialObjectEx)
        #expect(across.parameters == [9, UInt32.max - 9, 0, 100, 0])

        let above = try #require(
            try PTPPartialRead.plan(handle: 3, offset: four + 0x1234, maximum: 1 << 20, fileSize: 5 * four, extendedReadOffered: true))
        #expect(above.parameters == [3, 0x1234, 1, 1 << 20, 0])

        #expect(throws: PTPTransferError.largeFileNotSupported(5 * four)) {
            try PTPPartialRead.plan(handle: 3, offset: four, maximum: 10, fileSize: 5 * four, extendedReadOffered: false)
        }
        #expect(try PTPPartialRead.plan(handle: 3, offset: 1000, maximum: 10, fileSize: 1000, extendedReadOffered: true) == nil)
        #expect(throws: PTPTransferError.zeroChunkSize) {
            try PTPPartialRead.plan(handle: 3, offset: 0, maximum: 0, fileSize: 1000, extendedReadOffered: true)
        }
        #expect(try small.accept(500) == 500)
        #expect(throws: PTPTransferError.emptyChunk(at: 100)) { try small.accept(0) }
        #expect(throws: PTPTransferError.chunkTooLong(901, asked: 900)) { try small.accept(901) }
    }

    @Test func cameraFileNamesMustBePlainNames() {
        #expect(PTPFileName.safe("C0001.MOV") == "C0001.MOV")
        #expect(PTPFileName.safe("A002_C046_0630SB.R3D") == "A002_C046_0630SB.R3D")
        for bad in ["", "..", "../x.MOV", "DCIM/C0001.MOV", "a\\b", "a:b", ".hidden", "bell\u{07}.JPG",
                    "line\nbreak", "trailing ", String(repeating: "x", count: 256)] {
            #expect(PTPFileName.safe(bad) == nil, "\(bad)")
        }
        #expect(PTPFileName.stem(of: "a002_c046_0630sb.mp4") == PTPFileName.stem(of: "A002_C046_0630SB.R3D"))
        #expect(PTPFileName.fileExtension(of: "DSC_0001.NEF") == "nef")
        #expect(PTPFileName.fileExtension(of: "README") == "")
    }

    @Test func kindsComeFromTheExtensionFirst() {
        #expect(NikonMediaKind.of(name: "C0001.MOV", format: 0x3000) == .clip)
        #expect(NikonMediaKind.of(name: "A.MP4", format: 0x3000) == .clip)
        #expect(NikonMediaKind.of(name: "A.R3D", format: 0x3000) == .rawClip)
        #expect(NikonMediaKind.of(name: "A.NEV", format: 0x3000) == .rawClip)
        #expect(NikonMediaKind.of(name: "DSC.NEF", format: 0x3000) == .rawPhoto)
        #expect(NikonMediaKind.of(name: "DSC.HIF", format: 0x3000) == .photo)
        #expect(NikonMediaKind.of(name: "NOEXT", format: 0x3801) == .photo)
        #expect(NikonMediaKind.of(name: "NOEXT", format: 0x3000) == .other)
    }

    @Test func proxiesAndRawJpegPairsMatchByStem() throws {
        func item(_ handle: UInt32, _ name: String, storage: UInt32 = 1) throws -> NikonCardItem {
            try #require(NikonCardItem(
                handle: handle, info: PTPObjectInfo(storageID: storage, format: 0x3000, compressedSize: 10, filename: name)))
        }
        let r3d = try item(1, "A002_C046_0630SB.R3D", storage: 2)
        let proxy = try item(2, "A002_C046_0630SB.MP4", storage: 2)
        let nef = try item(3, "DSC_0001.NEF")
        let jpeg = try item(4, "DSC_0001.JPG")
        let other = try item(5, "DSC_0001.JPG", storage: 2)
        let all = [r3d, proxy, nef, jpeg, other]
        #expect(NikonCardIndex.proxy(for: r3d, in: all) == proxy)
        #expect(NikonCardIndex.proxy(for: proxy, in: all) == nil)
        #expect(NikonCardIndex.companion(for: nef, in: all) == jpeg)
        #expect(r3d.id != proxy.id)
    }

    @Test func ratingsUseTheFiveStepScale() {
        #expect((0...5).map(NikonRating.value(stars:)) == [0, 1, 25, 50, 75, 100])
        #expect(NikonRating.value(stars: 9) == 100)
        #expect(NikonRating.value(stars: -1) == 0)
        #expect(NikonRating.stars(value: 0) == 0)
        #expect(NikonRating.stars(value: 1) == 1)
        #expect(NikonRating.stars(value: 49) == 2)
        #expect(NikonRating.stars(value: 100) == 5)
        #expect(NikonRating.stars(value: 400) == 5)
    }
}

@Suite("Shutter press rules")
struct NikonShutterPressTests {
    let start = Date(timeIntervalSince1970: 1000)

    @Test func releaseStatesAndLayouts() {
        #expect(NikonReleaseState(.ok) == .done)
        #expect(NikonReleaseState(.deviceBusy) == .busy)
        #expect(NikonReleaseState(.silentReleaseBusy) == .busy)
        #expect(NikonReleaseState(.bulbReleaseBusy) == .shutterOpen)
        #expect(NikonReleaseState(.outOfFocus) == .failed(.outOfFocus))
        #expect(NikonStillLayout.releaseParameters(autofocus: true) == [0xFFFF_FFFE, 0])
        #expect(NikonStillLayout.releaseParameters(autofocus: false) == [0xFFFF_FFFF, 0])
        #expect(NikonPressMode(drive: 0x0001, shutter: 0x0001_00FA) == .single)
        #expect(NikonPressMode(drive: 0x0002, shutter: 0x0001_00FA) == .burst)
        #expect(NikonPressMode(drive: 0x8011, shutter: 0x0001_00FA) == .single)
        #expect(NikonPressMode(drive: 0x0002, shutter: 0xFFFF_FFFF) == .bulb)
        #expect(NikonPressMode(drive: nil, shutter: 0xFFFF_FFFD) == .time)
    }

    @Test func aBurstChainsWhileHeldAndStopsAtTheCap() {
        var press = NikonShutterPress(mode: .burst)
        for _ in 0..<29 {
            press.didRelease()
            #expect(press.releasesAgain)
        }
        press.didRelease()
        #expect(!press.releasesAgain)

        var short = NikonShutterPress(mode: .burst)
        short.didRelease()
        short.buttonUp(at: start)
        #expect(!short.releasesAgain)
        // The frame in flight may finish, but not run on.
        #expect(!short.endsBusyRelease(busySince: start, at: start.addingTimeInterval(1)))
        #expect(short.endsBusyRelease(busySince: start, at: start.addingTimeInterval(1.6)))
    }

    @Test func oneFrameNeverChainsAndAStuckFrameIsEnded() {
        var press = NikonShutterPress(mode: .single)
        press.didRelease()
        #expect(!press.releasesAgain)
        press.buttonUp(at: start)
        #expect(!press.endsBusyRelease(busySince: start, at: start.addingTimeInterval(5)))
        #expect(press.endsBusyRelease(busySince: start, at: start.addingTimeInterval(10)))
    }

    @Test func bulbClosesWhenTheButtonComesUpOrAtTheLimit() {
        var press = NikonShutterPress(mode: .bulb)
        press.didRelease()
        press.shutterOpened(at: start)
        #expect(!press.closesShutter(at: start.addingTimeInterval(30)))
        press.buttonUp(at: start.addingTimeInterval(31))
        #expect(press.closesShutter(at: start.addingTimeInterval(31)))

        var lost = NikonShutterPress(mode: .bulb)
        lost.shutterOpened(at: start)
        #expect(lost.closesShutter(at: start.addingTimeInterval(600)))
    }

    @Test func timeStaysOpenUntilAskedToEnd() {
        var press = NikonShutterPress(mode: .time)
        press.shutterOpened(at: start)
        press.buttonUp(at: start)
        #expect(!press.closesShutter(at: start.addingTimeInterval(60)))
        press.requestEnd(at: start.addingTimeInterval(61))
        #expect(press.closesShutter(at: start.addingTimeInterval(61)))
        // A body that reports the open shutter as plain busy is ended the same way.
        #expect(press.endsBusyRelease(busySince: start, at: start.addingTimeInterval(61)))
    }
}

/// Byte `o` of a simulator pattern file (see `pattern_bytes` in Tools/fake_zr.py).
func simulatorPattern(offset: UInt64, count: Int) -> Data {
    var out = Data(count: count)
    for index in 0..<count {
        let o = offset + UInt64(index)
        let i = Int(o & 0xFFFF)
        out[index] = UInt8(truncatingIfNeeded: i * 7 + (i >> 8) * 3 + 0x5A) ^ UInt8(truncatingIfNeeded: o >> 16)
    }
    return out
}

@Suite("Cards and photo mode on the simulator", .serialized, .enabled(if: SimulatedCamera.isAvailable), .timeLimit(.minutes(1)))
struct NikonCardSimulatorTests {
    static let largeClipSize: UInt64 = 5 * (1 << 30) + 12345

    func ready(_ arguments: [String] = ["--paired", "--no-clips"]) async throws -> (SimulatedCamera, NikonCamera) {
        let simulator = try SimulatedCamera(extraArguments: arguments)
        let camera = NikonCamera(transport: try await simulator.connect(), kind: .wifi)
        try await camera.establish()
        return (simulator, camera)
    }

    func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vf-card-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func listsBothCardsWithKindsPairsAndTheLargeClipsRealSize() async throws {
        let (simulator, camera) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        let batches = Recorder<Int>()
        let items = try await camera.listCards(batch: 3) { await batches.add($0.count) }
        #expect(items.count == 8)
        #expect(await batches.items.count >= 3)
        #expect(Set(items.map(\.storageID)) == [0x0001_0001, 0x0002_0001])
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        #expect(byName["C0001.MOV"]?.kind == .clip)
        #expect(byName["DSC_0001.NEF"]?.kind == .rawPhoto)
        #expect(byName["A002_C046_0630SB.R3D"]?.kind == .rawClip)
        #expect(byName["DSC_0003.NEF"]?.isProtected == true)
        let r3d = try #require(byName["A002_C046_0630SB.R3D"])
        #expect(NikonCardIndex.proxy(for: r3d, in: items)?.name == "A002_C046_0630SB.MP4")
        let large = try #require(byName["C0002.MOV"])
        #expect(large.isLarge && large.size == nil)
        #expect(try await camera.fileSize(of: large) == Self.largeClipSize)
        let thumb = try #require(try await camera.thumbnail(large.handle))
        #expect(thumb.prefix(2) == Data([0xFF, 0xD8]))
        await camera.close()
    }

    @Test func readsPast4GiBReturnTheRightBytes() async throws {
        let (simulator, camera) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        let items = try await camera.listCards()
        let large = try #require(items.first { $0.name == "C0002.MOV" })
        let total = try await camera.fileSize(of: large)
        let four: UInt64 = 1 << 32
        for (offset, count) in [(four - 40_000, UInt64(70_000)), (four + 3 * 65_536 + 17, 100_000), (total - 5000, 9000)] {
            let plan = try #require(
                try PTPPartialRead.plan(handle: large.handle, offset: offset, maximum: count, fileSize: total, extendedReadOffered: true))
            #expect(plan.operation == .getPartialObjectEx)
            let data = try await camera.read(plan)
            #expect(data == simulatorPattern(offset: offset, count: Int(plan.count)), "at \(offset)")
        }
        await camera.close()
    }

    @Test func downloadsInChunksAndResumesAPartialFile() async throws {
        let (simulator, camera) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        let items = try await camera.listCards()
        let jpeg = try #require(items.first { $0.name == "DSC_0002.JPG" })
        let expected = try #require(try await camera.thumbnail(jpeg.handle))  // the simulator's JPEG is its own thumbnail
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let steps = Recorder<UInt64>()
        let first = try await camera.download(jpeg, into: folder, chunk: 10_000) { done, _ in await steps.add(done) }
        #expect(try Data(contentsOf: first) == expected)
        #expect(await steps.items.count > 2)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("DSC_0002.JPG.part").path))

        // A .part with the first bytes already there is continued, and the name doesn't clash.
        try expected.prefix(7000).write(to: folder.appendingPathComponent("DSC_0002.JPG.part"))
        let resumed = Recorder<UInt64>()
        let second = try await camera.download(jpeg, into: folder, chunk: 10_000) { done, _ in await resumed.add(done) }
        #expect(second.lastPathComponent == "DSC_0002 2.JPG")
        #expect(try Data(contentsOf: second) == expected)
        #expect(await resumed.items.first == 7000)

        // A pattern file across several chunks.
        let nef = try #require(items.first { $0.name == "DSC_0001.NEF" })
        let raw = try await camera.download(nef, into: folder, chunk: 4 << 20)
        let written = try Data(contentsOf: raw)
        #expect(written.count == 24_500_000)
        #expect(written.suffix(5000) == simulatorPattern(offset: 24_495_000, count: 5000))
        await camera.close()
    }

    @Test func deleteRemovesOneFileAndRefusesProtectedOnesAndRecording() async throws {
        let (simulator, camera) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        let items = try await camera.listCards()
        let protected = try #require(items.first { $0.name == "DSC_0003.NEF" })
        await #expect(throws: NikonCardError.protected("DSC_0003.NEF")) { try await camera.delete(protected) }
        let jpeg = try #require(items.first { $0.name == "DSC_0002.JPG" })
        try await camera.startRecording()
        await #expect(throws: NikonCardError.whileRecording) { try await camera.delete(jpeg) }
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        await #expect(throws: NikonCardError.whileRecording) { _ = try await camera.download(jpeg, into: folder) }
        try await camera.stopRecording()
        try await camera.delete(jpeg)
        let after = try await camera.listCards()
        #expect(after.count == items.count - 1)
        #expect(!after.contains { $0.name == "DSC_0002.JPG" })
        await camera.close()
    }

    @Test func ratingsAreWrittenAndReadBack() async throws {
        let (simulator, camera) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        let items = try await camera.listCards()
        let jpeg = try #require(items.first { $0.name == "DSC_0001.JPG" })
        #expect(try await camera.rating(of: jpeg) == 0)
        #expect(try await camera.setRating(3, for: jpeg) == 3)
        #expect(try await camera.rating(of: jpeg) == 3)
        #expect(try await camera.setRating(0, for: jpeg) == 0)
        await camera.close()
    }

    @Test func aReleaseInVideoModeIsRefused() async throws {
        let (simulator, camera) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        #expect(await camera.offersStillRelease)
        await #expect(throws: NikonStillError.notInPhotoMode) { try await camera.releaseShutter(autofocus: true) }
        await camera.close()
    }

    @Test func oneFrameLandsOnTheCardAndIsAnnounced() async throws {
        let (simulator, camera) = try await ready(["--paired", "--no-clips", "--photo"])
        defer { withExtendedLifetime(simulator) {} }
        let updates = Recorder<NikonCameraUpdate>()
        let following = updates.follow(camera.updates)
        let before = try await camera.listCards().count
        let runner = NikonShutterRunner(camera: camera, mode: .single, autofocus: true)
        let outcome = try await runner.run()
        #expect(outcome == NikonShutterOutcome(releases: 1, terminated: false, failure: nil))
        #expect(try await eventually {
            await updates.items.contains { if case .event(let e) = $0 { e.code == .objectAdded } else { false } }
        })
        // RAW + JPEG fine: two files.
        #expect(try await camera.listCards().count == before + 2)
        await camera.close()
        await following.value
    }

    @Test func aHeldBurstStopsWhenTheButtonComesUp() async throws {
        let (simulator, camera) = try await ready(["--paired", "--no-clips", "--photo"])
        defer { withExtendedLifetime(simulator) {} }
        try await camera.session.set(PTPPropertyCode(0x5013), to: .unsigned(0x0002))
        let runner = NikonShutterRunner(camera: camera, mode: .burst, autofocus: false, pollInterval: 0.05)
        let running = Task { try await runner.run() }
        try await Task.sleep(for: .milliseconds(600))
        await runner.buttonUp()
        let outcome = try await running.value
        #expect(outcome.releases >= 2)
        #expect(outcome.releases < 30)
        #expect(!outcome.terminated)
        #expect(try await camera.releaseState() == .done)
        await camera.close()
    }

    func openShutter(_ mode: NikonPressMode, limits: NikonShutterPress.Limits = .init(),
                     end: @escaping @Sendable (NikonShutterRunner) async -> Void) async throws -> NikonShutterOutcome {
        let (simulator, camera) = try await ready(["--paired", "--no-clips", "--photo"])
        defer { withExtendedLifetime(simulator) {} }
        let raw: UInt64 = mode == .bulb ? 0xFFFF_FFFF : 0xFFFF_FFFD
        try await camera.session.set(PTPPropertyCode(0xD100), to: .unsigned(raw))
        let before = try await camera.listCards().count
        let runner = NikonShutterRunner(camera: camera, mode: mode, autofocus: false, limits: limits, pollInterval: 0.05)
        let running = Task { try await runner.run() }
        #expect(try await eventually(3) { (try? await camera.releaseState()) == .shutterOpen })
        await end(runner)
        let outcome = try await running.value
        // Closed, and the frame is on the card.
        #expect(try await camera.releaseState() == .done)
        #expect(try await camera.listCards().count == before + 2)
        await camera.close()
        return outcome
    }

    @Test func bulbClosesWhenTheButtonComesUp() async throws {
        let outcome = try await openShutter(.bulb) { runner in
            try? await Task.sleep(for: .milliseconds(400))
            await runner.buttonUp()
        }
        #expect(outcome.terminated && outcome.releases == 1)
    }

    @Test func bulbClosesWhenTheMouseUpIsLostAndTheWindowLosesFocus() async throws {
        let outcome = try await openShutter(.bulb) { runner in
            try? await Task.sleep(for: .milliseconds(400))
            await runner.requestEnd()  // what the app sends when it stops being active
        }
        #expect(outcome.terminated)
    }

    @Test func bulbClosesAtTheLimitWhenNothingElseEndsIt() async throws {
        var limits = NikonShutterPress.Limits()
        limits.openShutter = 0.5
        let outcome = try await openShutter(.bulb, limits: limits) { _ in }
        #expect(outcome.terminated)
    }

    @Test func timeIgnoresTheButtonComingUpAndClosesOnTheNextPress() async throws {
        let outcome = try await openShutter(.time) { runner in
            await runner.buttonUp()
            try? await Task.sleep(for: .milliseconds(500))
            #expect(await runner.state.closesShutter(at: Date()) == false)
            await runner.requestEnd()
        }
        #expect(outcome.terminated)
    }
}
