import Foundation
import Testing

@testable import ViewfinderNikon
@testable import ViewfinderPTP

// MARK: The full camera menu, no camera needed

@Suite("Camera menu")
struct NikonMenuTests {
    func code(_ raw: UInt32) -> PTPPropertyCode { PTPPropertyCode(raw) }

    func descriptor(
        _ raw: UInt32, _ type: PTPDataType = .uint8, writable: Bool = true, current: PTPValue,
        form: PTPPropertyForm = .none
    ) -> PTPPropertyDescriptor {
        PTPPropertyDescriptor(
            code: code(raw), dataType: type, isWritable: writable, factoryDefault: current, current: current,
            form: form, trailingBytes: 0)
    }

    @Test func theCatalogueNamesEverySettingInTheStudy() {
        // Every one of the 259 codes in the RED study has a name, each listed once.
        let codes = NikonSettingCatalogue.all.map(\.code)
        #expect(Set(codes).count == codes.count)
        #expect(codes.count >= 259)
        #expect(NikonSettingCatalogue.name(for: code(0xD1FB)) == "Record time codes")
        #expect(NikonSettingCatalogue.name(for: code(0xD1FE)) == "Drop frame")
        #expect(NikonSettingCatalogue.name(for: code(0x0001_D0C1)) == "Camera ID")
        #expect(NikonSettingCatalogue.name(for: code(0xD093)) == "Non-CPU lens data: lens number")
        #expect(NikonSettingCatalogue.group(for: code(0xD130)) == .bracketing)
        #expect(NikonSettingCatalogue.group(for: code(0xD072)) == .metadata)
        #expect(NikonSettingCatalogue.setting(for: code(0xD0E1))?.reportOnly == true)
        #expect(NikonSettingCatalogue.setting(for: code(0xD1FB))?.reportOnly == false)
    }

    @Test func valuesShowInTheirUnits() {
        #expect(NikonSettingCatalogue.label(.unsigned(8500), for: code(0x0001_D04A)) == "85 mm")
        #expect(NikonSettingCatalogue.label(.unsigned(140), for: code(0x0001_D04B)) == "f/1.4")
        #expect(NikonSettingCatalogue.label(.unsigned(200), for: code(0x500D)) == "1/50")
        #expect(NikonSettingCatalogue.label(.unsigned(20000), for: code(0x500D)) == "2s")
        #expect(NikonSettingCatalogue.label(.unsigned(15000), for: code(0x500D)) == "1.5s")
        #expect(NikonSettingCatalogue.label(.signed(2), for: code(0xD17C)) == "+2")
        #expect(NikonSettingCatalogue.label(.signed(-3), for: code(0xD17C)) == "−3")
        #expect(NikonSettingCatalogue.label(.signed(0), for: code(0xD17C)) == "0")
        #expect(NikonSettingCatalogue.label(.signed(-6), for: code(0xD05A)) == "−1 EV")
        #expect(NikonSettingCatalogue.label(.unsigned(25600), for: code(0xD0AE)) == "ISO 25600")
        #expect(NikonSettingCatalogue.label(.string("A"), for: code(0x0001_D0C1)) == "A")
    }

    @Test func anOnOffSettingWithoutAListStillOffersOffAndOn() {
        // Auto ISO control (movie) arrives described with no list; it is still a switch.
        let autoISO = NikonMenuEntry(code: code(0xD0AD), descriptor: descriptor(0xD0AD, current: .unsigned(0)))
        #expect(autoISO.editor == .pick([
            NikonChoice(value: .unsigned(0), label: "Off"), NikonChoice(value: .unsigned(1), label: "On"),
        ]))
        let signedLock = NikonMenuEntry(
            code: code(0x0001_D00F), descriptor: descriptor(0x0001_D00F, .int8, current: .signed(1)))
        #expect(signedLock.editor == .pick([
            NikonChoice(value: .signed(0), label: "Off"), NikonChoice(value: .signed(1), label: "On"),
        ]))
        let readOnly = NikonMenuEntry(
            code: code(0xD0AD), descriptor: descriptor(0xD0AD, writable: false, current: .unsigned(1)))
        #expect(readOnly.editor == .locked("The camera won't change this in its current mode"))
    }

    @Test func theClockIsSetOnlyFromTheCameraSection() {
        // The camera describes its date and time as writable text, but a typed date could be anything
        // and could land mid-take. Viewfinder sets it from the Mac's clock, never while recording.
        let clock = NikonMenuEntry(code: code(0x5011), descriptor: descriptor(0x5011, .string, current: .string("20261209T034339")))
        #expect(clock.editor == .locked("Set from the Mac with Set camera clock, in the Camera section"))
        #expect(!clock.isChangeable)
        let menu = NikonSettingsMenu(entries: [clock])
        let preset = NikonPreset.capture(menu, groups: [.status], name: "Day", camera: "ZR")
        #expect(preset.settings.isEmpty, "a preset never carries the date back to the camera")
    }

    @Test func eachRowSaysHowItCanChangeOrWhyNot() {
        let listed = NikonMenuEntry(
            code: code(0xD1FB),
            descriptor: descriptor(0xD1FB, current: .unsigned(1), form: .enumeration([.unsigned(0), .unsigned(1)])))
        #expect(listed.editor == .pick([
            NikonChoice(value: .unsigned(0), label: "0"), NikonChoice(value: .unsigned(1), label: "1"),
        ]))
        #expect(listed.isUnnamedValue, "the camera's own numbers, until their names are sourced")

        let speed = NikonMenuEntry(
            code: code(0xD17C),
            descriptor: descriptor(0xD17C, .int8, current: .signed(0),
                                   form: .range(minimum: .signed(-5), maximum: .signed(5), step: .signed(1))))
        guard case .pick(let speeds) = speed.editor else { Issue.record("AF speed should be a list"); return }
        #expect(speeds.first?.label == "−5" && speeds.last?.label == "+5" && speeds.count == 11)
        #expect(!speed.isUnnamedValue)

        let reel = NikonMenuEntry(
            code: code(0x0001_D0C2),
            descriptor: descriptor(0x0001_D0C2, .uint16, current: .unsigned(1),
                                   form: .range(minimum: .unsigned(1), maximum: .unsigned(999), step: .unsigned(1))))
        #expect(reel.editor == .number(low: 1, high: 999, step: 1))
        #expect(reel.value(forNumber: 42) == .unsigned(42))
        #expect(reel.value(forNumber: 1000) == nil)

        let cameraID = NikonMenuEntry(
            code: code(0x0001_D0C1), descriptor: descriptor(0x0001_D0C1, .string, current: .string("A")))
        #expect(cameraID.editor == .text)

        let lens = NikonMenuEntry(code: code(0xD0E1), descriptor: descriptor(0xD0E1, current: .unsigned(1)))
        #expect(lens.editor == .locked("Reported by the camera"))
        let blocked = NikonMenuEntry(
            code: code(0xD0A3), descriptor: descriptor(0xD0A3, writable: false, current: .unsigned(0)))
        #expect(blocked.editor == .locked("The camera won't change this in its current mode"))
        let undescribed = NikonMenuEntry(code: code(0xD999), descriptor: nil, readValue: .unsigned(3))
        #expect(undescribed.name == "Setting 0xD999" && undescribed.group == .other)
        #expect(undescribed.valueLabel == "3")
        #expect(!undescribed.isChangeable)
    }

    @Test func searchFindsByNameGroupValueOrCode() {
        let menu = NikonSettingsMenu(entries: [
            NikonMenuEntry(code: code(0xD1FE), descriptor: descriptor(0xD1FE, current: .unsigned(0))),
            NikonMenuEntry(code: code(0x0001_D0C1),
                           descriptor: descriptor(0x0001_D0C1, .string, current: .string("Unit B"))),
            NikonMenuEntry(code: code(0xD1AA), descriptor: descriptor(0xD1AA, .uint32, current: .unsigned(800))),
            NikonMenuEntry(code: code(0xD999), descriptor: nil, readValue: .unsigned(3)),
        ])
        #expect(menu.sections(matching: "drop").map(\.entries.first?.code) == [code(0xD1FE)])
        #expect(menu.sections(matching: "unit b").flatMap(\.entries).map(\.code) == [code(0x0001_D0C1)])
        #expect(menu.sections(matching: "0x1d0c1").flatMap(\.entries).map(\.code) == [code(0x0001_D0C1)])
        #expect(menu.sections(matching: "d999").flatMap(\.entries).map(\.code) == [code(0xD999)])
        #expect(menu.sections(matching: "iso 800").flatMap(\.entries).map(\.code) == [code(0xD1AA)])
        #expect(menu.sections(matching: "clip naming").first?.group == .timecode)
        // Groups keep the camera's order: exposure before timecode before unknown codes.
        #expect(menu.sections(matching: "").map(\.group) == [.exposure, .timecode, .other])
    }

    @Test func aPresetKeepsItsValuesExactly() throws {
        let menu = NikonSettingsMenu(entries: [
            NikonMenuEntry(code: code(0xD17C), descriptor: descriptor(
                0xD17C, .int8, current: .signed(-2),
                form: .range(minimum: .signed(-5), maximum: .signed(5), step: .signed(1)))),
            NikonMenuEntry(code: code(0x0001_D0C1),
                           descriptor: descriptor(0x0001_D0C1, .string, current: .string("B"))),
            NikonMenuEntry(code: code(0xD1FB), descriptor: descriptor(
                0xD1FB, current: .unsigned(2), form: .enumeration([.unsigned(0), .unsigned(2)]))),
            NikonMenuEntry(code: code(0xD0E1), descriptor: descriptor(0xD0E1, current: .unsigned(1))),
            NikonMenuEntry(code: code(0xD1AA), descriptor: descriptor(0xD1AA, .uint32, current: .unsigned(800))),
        ])
        let preset = NikonPreset.capture(
            menu, groups: [.focus, .timecode, .lens], name: "Interview", camera: "ZR",
            monitoring: Data("{\"zebra\":true}".utf8))
        // Report-only and unchosen groups stay out.
        #expect(Set(preset.settings.map(\.code)) == [0xD17C, 0x0001_D0C1, 0xD1FB])
        #expect(preset.groups == ["Focus", "Timecode and clip naming", "Lens"])
        let back = try NikonPreset.decode(try preset.encoded())
        #expect(back == preset)
        #expect(back.settings.first { $0.code == 0xD17C }?.value.ptpValue == .signed(-2))
        #expect(back.settings.first { $0.code == 0x0001_D0C1 }?.value.ptpValue == .string("B"))

        var newer = preset
        newer.version = NikonPreset.currentVersion + 1
        #expect(throws: NikonPresetError.newerVersion(NikonPreset.currentVersion + 1)) {
            try NikonPreset.decode(try newer.encoded())
        }
    }

    @Test func presetsSendSettingsThatShapeOthersFirst() {
        let settings = [0xD21A, 0xD0A0, 0x0001_D04A, 0xD093, 0xD0AF, 0xD23A].map {
            NikonPreset.Setting(code: UInt32($0), name: "", value: .unsigned(0), label: "")
        }
        let preset = NikonPreset(name: "", camera: "", groups: [], settings: settings)
        #expect(preset.sendOrder.map(\.code) == [0xD0AF, 0xD0A0, 0xD23A, 0xD093, 0xD21A, 0x0001_D04A])
    }

    @Test func aValueReadWithoutADescriptionIsStillShown() {
        #expect(NikonMenuEntry.plainValue(Data([0x34, 0x12])) == .unsigned(0x1234))
        var text = Data([3])
        text.append(contentsOf: [0x41, 0, 0x42, 0, 0, 0])
        #expect(NikonMenuEntry.plainValue(text) == .string("AB"))
    }
}

// MARK: Against the simulator

@Suite("Camera menu on the simulator", .serialized)
struct NikonMenuSimulatorTests {
    func ready() async throws -> (SimulatedCamera, NikonCamera, NikonCameraInfo) {
        let simulator = try SimulatedCamera()
        let camera = NikonCamera(transport: try await simulator.connect(), kind: .wifi)
        let info = try await camera.establish()
        return (simulator, camera, info)
    }

    @Test func theMenuReadsEveryAdvertisedSetting() async throws {
        let (simulator, camera, info) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        let codes = NikonSettingsMenu.codes(for: info)
        #expect(codes.contains(PTPPropertyCode(0xD1FB)) && codes.contains(PTPPropertyCode(0x0001_D0C1)))
        let menu = await camera.readMenu(codes)
        #expect(menu.entries.count == codes.count, "every advertised setting has a row")
        let timecode = try #require(menu.entry(PTPPropertyCode(0xD1FB)))
        #expect(timecode.name == "Record time codes")
        if case .pick(let values) = timecode.editor { #expect(values.count == 3) } else { Issue.record("list") }
        #expect(menu.entry(PTPPropertyCode(0x0001_D0C1))?.editor == .text)
        #expect(menu.entry(PTPPropertyCode(0x0001_D0C3))?.editor == .number(low: 1, high: 999, step: 1))
        #expect(menu.entry(PTPPropertyCode(0x5001))?.isChangeable == false)
        await camera.close()
    }

    @Test func nonCPULensDataBelongsToTheChosenNumber() async throws {
        let (simulator, camera, _) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        let session = camera.session
        let number = PTPPropertyCode(0xD093), focal = PTPPropertyCode(0x0001_D04A)
        let aperture = PTPPropertyCode(0x0001_D04B), name = PTPPropertyCode(0x0001_D04C)

        try await session.set(number, to: .unsigned(3))
        try await session.set(focal, to: .unsigned(8500))
        try await session.set(aperture, to: .unsigned(200))
        try await session.set(name, to: .string("Helios 44"))
        try await session.set(number, to: .unsigned(1))
        #expect(try await session.value(of: focal) == .unsigned(5000))
        try await session.set(number, to: .unsigned(3))
        #expect(try await session.value(of: focal) == .unsigned(8500))
        #expect(try await session.value(of: aperture) == .unsigned(200))
        #expect(try await session.value(of: name) == .string("Helios 44"))
        await camera.close()
    }

    @Test func aPresetPutsSettingsBack() async throws {
        let (simulator, camera, info) = try await ready()
        defer { withExtendedLifetime(simulator) {} }
        let session = camera.session
        let menu = await camera.readMenu(NikonSettingsMenu.codes(for: info))
        let preset = NikonPreset.capture(menu, groups: [.timecode, .focus], name: "A cam", camera: "ZR")
        #expect(preset.settings.contains { $0.code == 0xD1FB })

        try await session.set(PTPPropertyCode(0xD1FB), to: .unsigned(2))
        try await session.set(PTPPropertyCode(0x0001_D0C1), to: .string("Z"))
        try await session.set(PTPPropertyCode(0xD17C), to: .signed(4))

        let outcomes = await camera.send(preset)
        let byCode = Dictionary(outcomes.map { ($0.0.code, $0.1) }, uniquingKeysWith: { first, _ in first })
        #expect(byCode[0xD1FB] == .applied)
        #expect(byCode[0x0001_D0C1] == .applied)
        #expect(byCode[0xD17C] == .applied)
        #expect(byCode[0xD1FC] == .alreadySet)
        #expect(try await session.value(of: PTPPropertyCode(0xD1FB)) == .unsigned(1))
        #expect(try await session.value(of: PTPPropertyCode(0x0001_D0C1)) == .string("A"))
        #expect(try await session.value(of: PTPPropertyCode(0xD17C)) == .signed(0))

        // A preset from another body: a code this camera lacks is skipped, not forced.
        let foreign = NikonPreset(name: "", camera: "Z9", groups: [], settings: [
            NikonPreset.Setting(code: 0xDFFF, name: "Unknown", value: .unsigned(1), label: "1"),
        ])
        let skipped = await camera.send(foreign)
        if case .notOffered = skipped.first?.1 {} else { Issue.record("expected the unknown code to be skipped") }
        await camera.close()
    }
}
