import Foundation
import Testing

@testable import ViewfinderNikon
@testable import ViewfinderPTP

@Suite("Nikon values")
struct NikonValueTests {
    func le(_ value: UInt64, _ width: Int) -> Data {
        Data((0..<width).map { UInt8((value >> (8 * UInt64($0))) & 0xFF) })
    }

    @Test func screenSizeFields() {
        let size = NikonScreenSize(raw: (6048 << 48) | (3402 << 32) | (25 << 16))
        #expect(size.width == 6048 && size.height == 3402 && size.framesPerSecond == 25)
        #expect(size.label == "6K 6048×3402 · 25p")
        #expect(NikonScreenSize(raw: (3840 << 48) | (2160 << 32) | (50 << 16)).resolutionLabel == "4K UHD 3840×2160")
    }

    @Test func frameRatesUseTheManualsWording() {
        func at(_ fps: Int) -> NikonScreenSize { NikonScreenSize(width: 1920, height: 1080, framesPerSecond: fps) }
        #expect([24, 30, 60, 120, 240].map { at($0).rateLabel } == ["23.976p", "29.97p", "59.94p", "119.88p", "239.76p"])
        #expect([23, 29, 59, 119, 239].map { at($0).rateLabel } == ["23.976p", "29.97p", "59.94p", "119.88p", "239.76p"])
        #expect([25, 50, 100, 200].map { at($0).rateLabel } == ["25p", "50p", "100p", "200p"])
        #expect(abs(at(24).exactFramesPerSecond - 23.976) < 0.001 && at(25).exactFramesPerSecond == 25)
        #expect(at(60).label == "Full HD 1920×1080 · 59.94p")
        // RAW sizes have no name in the manual, only their image area.
        #expect(NikonScreenSize(width: 4032, height: 2268, framesPerSecond: 25).resolutionLabel == "4032×2268")
        #expect(NikonScreenSize(width: 4032, height: 2268, framesPerSecond: 25).cropLabel == "FX")
        #expect(NikonScreenSize(width: 3984, height: 2240, framesPerSecond: 25).cropLabel == "DX")
        #expect(NikonScreenSize(width: 3840, height: 2160, framesPerSecond: 25).cropLabel == nil)
    }

    @Test func recordingFormatsSplitIntoSizeAndRate() {
        let uhd = [120, 100, 60, 50, 30, 25, 24].map { NikonScreenSize(width: 3840, height: 2160, framesPerSecond: $0) }
        let k54 = [60, 50, 30, 25, 24].map { NikonScreenSize(width: 5376, height: 3024, framesPerSecond: $0) }
        let hd = [240, 200].map { NikonScreenSize(width: 1920, height: 1080, framesPerSecond: $0) }
        let formats = NikonRecordingFormats(k54 + uhd + hd)
        #expect(formats.sizes.map(\.width) == [5376, 3840, 1920])
        #expect(formats.rates(at: uhd[3]).count == 7)
        // The rate menu starts with the current size and reaches every listed value.
        let groups = formats.rateGroups(current: uhd[5])
        #expect(groups.map(\.size.width) == [3840, 5376, 1920])
        #expect(groups.flatMap(\.rates).count == formats.listed.count)
        // A size change keeps the rate where it can, else takes the nearest listed one.
        #expect(formats.value(forSize: k54[0], keeping: uhd[5]) == k54[3])  // 25p stays 25p
        #expect(formats.value(forSize: k54[0], keeping: uhd[0]) == k54[0])  // 119.88p → 59.94p
        #expect(formats.value(forSize: uhd[0], keeping: hd[0]) == uhd[0])   // 239.76p → 119.88p
        #expect(formats.value(forSize: uhd[0], keeping: nil) == uhd[0])
        // Every value it returns is one the camera listed.
        for size in formats.sizes {
            for current in formats.listed {
                #expect(formats.value(forSize: size, keeping: current).map(formats.listed.contains) == true)
            }
        }
    }

    @Test func rateLabelsNeverLookAlike() {
        // Where a body lists a whole rate beside the one below it, the whole one reads whole.
        let both = NikonRecordingFormats([24, 23].map { NikonScreenSize(width: 3840, height: 2160, framesPerSecond: $0) })
        #expect(both.listed.map(both.rateLabel) == ["24p", "23.976p"])
        // Two values that differ only in bits nobody has decoded keep their difference visible.
        let plain = NikonScreenSize(width: 1920, height: 1080, framesPerSecond: 30)
        let other = NikonScreenSize(raw: plain.raw | 0x0004)
        let twins = NikonRecordingFormats([plain, other])
        #expect(twins.rateLabel(plain) == "29.97p · 0x001E0000" && twins.rateLabel(other) == "29.97p · 0x001E0004")
        // The same rate at different sizes is not a clash.
        let apart = NikonRecordingFormats([plain, NikonScreenSize(width: 3840, height: 2160, framesPerSecond: 30)])
        #expect(apart.listed.map(apart.rateLabel) == ["29.97p", "29.97p"])
    }

    @Test func fileTypesAndTheirTones() {
        let h265 = NikonFileType(raw: 0x0001_0A00)
        #expect(h265.label == "H.265 10-bit" && h265.container == "MOV")
        #expect(h265.toneProperty == NikonCode.toneH265 && h265.fixedTone == nil)
        let h265Eight = NikonFileType(raw: 0x0001_0800)
        #expect(h265Eight.toneProperty == nil && h265Eight.fixedTone == .sdr)
        let r3d = NikonFileType(raw: 0x0031_0C03)
        #expect(r3d.codec == .r3dNE && r3d.fixedTone == .log3G10 && r3d.container == "R3D")
        #expect(NikonFileType(raw: 0x0010_0A00).toneProperty == NikonCode.toneProRes)
        #expect(NikonFileType(raw: 0x0002_0C02).toneProperty == NikonCode.toneNRAW)
        #expect(NikonFileType(raw: 0x0011_0C00).label == "ProRes RAW HQ 12-bit")
        #expect(NikonFileType(raw: 0x0077_0800).codec.label == "Codec 0x77")
    }

    @Test func exposureLabels() {
        #expect(NikonExposureLabels.shutterSpeed((1 << 16) | 50) == "1/50")
        #expect(NikonExposureLabels.shutterSpeed((2 << 16) | 1) == "2\"")
        #expect(NikonExposureLabels.shutterSpeed((13 << 16) | 10) == "1.3\"")
        #expect(NikonExposureLabels.shutterSpeed((10 << 16) | 25) == "1/3")
        #expect(NikonExposureLabels.shutterSpeed(0xFFFF_FFFF) == "Bulb")
        #expect(NikonExposureLabels.shutterAngle(18000) == "180°")
        #expect(NikonExposureLabels.shutterAngle(17280) == "172.8°")
        #expect(NikonExposureLabels.fNumber(280) == "f/2.8")
        #expect(NikonExposureLabels.fNumber(1100) == "f/11")
        #expect(NikonExposureLabels.fNumber(0xFFFF) == nil)
    }

    @Test func whiteBalanceTuneGrid() throws {
        let centre = try #require(NikonWhiteBalance.tuneCells(612))
        #expect(centre.amberBlue == 0 && centre.greenMagenta == 0)
        let corner = try #require(NikonWhiteBalance.tuneCells(1224))
        #expect(corner.amberBlue == 6 && corner.greenMagenta == 6)
        #expect(NikonWhiteBalance.tuneCells(613) == nil)
        #expect(NikonWhiteBalance.tuneValue(amberBlue: -6, greenMagenta: -6) == 0)
        #expect(NikonWhiteBalance.tuneValue(amberBlue: 7, greenMagenta: 0) == nil)
        #expect(NikonWhiteBalance.tuneLabel(amberBlue: 3, greenMagenta: -2) == "A1.5, G0.5")
        #expect(NikonWhiteBalance.movieTuneProperty(forMode: 0x8010) == PTPPropertyCode(0xD218))
    }

    @Test func batteryBars() {
        #expect(NikonBattery(raw: 0) == .unknown)
        #expect(NikonBattery(raw: 1) == .critical)
        #expect(NikonBattery(raw: 20) == .bars(1))
        #expect(NikonBattery(raw: 21) == .bars(2))
        #expect(NikonBattery(raw: 100) == .bars(5))
    }

    @Test func readingsDecodeWhatTheSimulatorSends() {
        var readings = NikonReadings()
        readings.apply(NikonCode.effectiveISO, le(800, 4))
        readings.apply(NikonCode.shutterMode, le(2, 1))
        readings.apply(NikonCode.shutterAngle, le(18000, 4))
        readings.apply(NikonCode.movieShutterSpeed, le((1 << 16) | 50, 4))
        readings.apply(NikonCode.movieFNumber, le(280, 2))
        readings.apply(NikonCode.movieWhiteBalance, le(0x8012, 2))
        readings.apply(NikonCode.movieWBKelvin, le(5600, 2))
        readings.apply(PTPPropertyCode(0xD21B), le(714, 2))
        readings.apply(NikonCode.fileType, le(0x0001_0A00, 4))
        readings.apply(NikonCode.toneH265, le(1, 1))
        readings.apply(NikonCode.screenSize, le((6048 << 48) | (3402 << 32) | (25 << 16), 8))
        readings.apply(NikonCode.movieFocusMode, le(2, 1))
        readings.apply(NikonCode.battery, le(80, 1))
        readings.apply(NikonCode.exposureIndicator, le(UInt64(UInt8(bitPattern: -2)), 1))
        #expect(readings.iso == 800)
        #expect(readings.shutter == "180°")
        #expect(readings.fNumber == "f/2.8")
        #expect(readings.whiteBalanceLabel == "5600K")
        #expect(readings.whiteBalanceTune.map { [$0.amberBlue, $0.greenMagenta] } == [1, 1])
        #expect(readings.tone == .nLog)
        #expect(readings.formatLabel == "6K 6048×3402 · 25p · H.265 10-bit")
        #expect(readings.focusMode == "AF-F" && !readings.isManualFocus)
        #expect(readings.battery == .bars(4))
        #expect(readings.exposureIndicatorSixths == -2)
    }

    @Test func catalogueLabelsAndChoices() {
        #expect(NikonSettingCatalogue.name(for: PTPPropertyCode(0xD1AA)) == "ISO sensitivity (movie)")
        #expect(NikonSettingCatalogue.name(for: PTPPropertyCode(0xD999)) == "Setting 0xD999")
        #expect(NikonSettingCatalogue.label(.unsigned(800), for: PTPPropertyCode(0xD1AA)) == "ISO 800")
        #expect(NikonSettingCatalogue.label(.signed(-2), for: PTPPropertyCode(0xD1B1)) == "−1/3 EV")
        #expect(NikonSettingCatalogue.label(.signed(9), for: PTPPropertyCode(0xD1B1)) == "+1 1/2 EV" ||
            NikonSettingCatalogue.label(.signed(9), for: PTPPropertyCode(0xD1B1)) == "+1.5 EV")
        #expect(NikonSettingCatalogue.label(.unsigned(0x8016), for: PTPPropertyCode(0xD23A)) == "Natural light auto")
        #expect(NikonSettingCatalogue.label(.unsigned(77), for: PTPPropertyCode(0xD0A2)) == "0x4D")
        let codes = NikonSettingCatalogue.all.map(\.code)
        #expect(Set(codes).count == codes.count, "every code is listed once")

        let descriptor = PTPPropertyDescriptor(
            code: PTPPropertyCode(0xD1F9), dataType: .uint8, isWritable: true, factoryDefault: .unsigned(1),
            current: .unsigned(1), form: .enumeration([.unsigned(0), .unsigned(1), .unsigned(2)]), trailingBytes: 0)
        #expect(NikonSettingCatalogue.choices(descriptor).map(\.label) == ["Off", "On", "Sport"])
        let range = PTPPropertyDescriptor(
            code: PTPPropertyCode(0xD0A8), dataType: .uint8, isWritable: true, factoryDefault: .unsigned(10),
            current: .unsigned(10), form: .range(minimum: .unsigned(0), maximum: .unsigned(20), step: .unsigned(5)),
            trailingBytes: 0)
        #expect(NikonSettingCatalogue.choices(range).map(\.label) == ["0", "5", "10", "15", "20"])

        // A camera that describes a setting without listing its values: the catalogue's own table
        // fills in, typed like the camera's value. Settings with no table stay empty.
        let unlisted = PTPPropertyDescriptor(
            code: PTPPropertyCode(0x0001_D04D), dataType: .uint8, isWritable: true, factoryDefault: .unsigned(1),
            current: .unsigned(1), form: .none, trailingBytes: 0)
        #expect(NikonSettingCatalogue.choices(unlisted).map(\.label) == ["Microphone", "Line"])
        #expect(NikonSettingCatalogue.choices(unlisted).map(\.value) == [.unsigned(1), .unsigned(2)])
        let sensitivity = PTPPropertyDescriptor(
            code: PTPPropertyCode(0x0001_D070), dataType: .uint8, isWritable: true, factoryDefault: .unsigned(0xFF),
            current: .unsigned(0xFF), form: .none, trailingBytes: 0)
        let levels = NikonSettingCatalogue.choices(sensitivity).map(\.label)
        #expect(levels.first == "Auto" && levels.dropFirst() == ArraySlice((1...20).map(String.init)))
        let unknown = PTPPropertyDescriptor(
            code: PTPPropertyCode(0xD0A8), dataType: .uint8, isWritable: true, factoryDefault: .unsigned(0),
            current: .unsigned(0), form: .none, trailingBytes: 0)
        #expect(NikonSettingCatalogue.choices(unknown).isEmpty)
        let readOnly = PTPPropertyDescriptor(
            code: PTPPropertyCode(0x0001_D04D), dataType: .uint8, isWritable: false, factoryDefault: .unsigned(1),
            current: .unsigned(1), form: .none, trailingBytes: 0)
        #expect(NikonSettingCatalogue.choices(readOnly).isEmpty)
    }
}
