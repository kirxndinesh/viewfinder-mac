import Foundation
import Testing

@testable import ViewfinderPTP

@Suite("Byte coding")
struct ByteCodingTests {
    @Test func littleEndianIntegersRoundTrip() throws {
        var writer = ByteWriter()
        writer.u8(0xAB)
        writer.u16(0x1234)
        writer.u32(0xDEAD_BEEF)
        writer.u64(0x0102_0304_0506_0708)
        writer.i8(-2)
        writer.i16(-300)
        writer.i32(-70_000)
        writer.i64(-5_000_000_000)
        #expect(writer.data.prefix(3) == Data([0xAB, 0x34, 0x12]))

        var reader = ByteReader(writer.data)
        #expect(try reader.u8() == 0xAB)
        #expect(try reader.u16() == 0x1234)
        #expect(try reader.u32() == 0xDEAD_BEEF)
        #expect(try reader.u64() == 0x0102_0304_0506_0708)
        #expect(try reader.i8() == -2)
        #expect(try reader.i16() == -300)
        #expect(try reader.i32() == -70_000)
        #expect(try reader.i64() == -5_000_000_000)
        #expect(reader.isAtEnd)
    }

    @Test func bigEndianFieldsForLiveViewHeaders() throws {
        var reader = ByteReader([0x00, 0x00, 0x17, 0x70, 0x0D, 0x48])
        #expect(try reader.u32BE() == 6000)
        #expect(try reader.u16BE() == 3400)
        #expect(reader.u32BE(at: 0) == 6000)
        #expect(reader.u16BE(at: 4) == 3400)
        #expect(reader.u16BE(at: 5) == nil)
    }

    @Test func truncationSaysWhereAndHowMuch() {
        var reader = ByteReader([0x01, 0x02, 0x03])
        _ = try? reader.u8()
        #expect(throws: PTPDecodingError.truncated(offset: 1, needed: 4, available: 2)) {
            try reader.u32()
        }
    }

    @Test(arguments: ["", "ZR", "Nikon ZR – 6K ✓"])
    func ptpStringsRoundTrip(_ text: String) throws {
        var writer = ByteWriter()
        writer.ptpString(text)
        if text.isEmpty { #expect(writer.data == Data([0])) }
        var reader = ByteReader(writer.data)
        #expect(try reader.ptpString() == text)
        #expect(reader.isAtEnd)
    }

    @Test func arraysRejectImpossibleCounts() {
        var writer = ByteWriter()
        writer.u32(1_000_000)
        writer.u16(1)
        var reader = ByteReader(writer.data)
        #expect(throws: PTPDecodingError.self) { try reader.array16() }
    }
}

@Suite("Values")
struct ValueTests {
    @Test func everyScalarTypeDecodesAndEncodes() throws {
        let cases: [(PTPDataType, PTPValue)] = [
            (.int8, .signed(-2)), (.uint8, .unsigned(200)), (.int16, .signed(-300)),
            (.uint16, .unsigned(0x8011)), (.int32, .signed(18000)), (.uint32, .unsigned(0x0001_0A00)),
            (.int64, .signed(-1)), (.uint64, .unsigned(0x17A0_0D4A_0019_0000)),
        ]
        for (type, value) in cases {
            let data = try value.encoded(as: type)
            #expect(data.count == type.scalarWidth)
            #expect(try PTPValue.decode(data, as: type) == value)
        }
    }

    @Test func outOfRangeValuesAreRefusedBeforeSending() {
        #expect(throws: PTPDecodingError.self) { try PTPValue.unsigned(300).encoded(as: .uint8) }
        #expect(throws: PTPDecodingError.self) { try PTPValue.signed(-1).encoded(as: .uint16) }
        #expect(throws: PTPDecodingError.self) { try PTPValue.signed(200).encoded(as: .int8) }
        #expect(throws: PTPDecodingError.self) { try PTPValue.string("x").encoded(as: .uint32) }
    }

    @Test func arraysAndStrings() throws {
        let array = PTPValue.array([.unsigned(1), .unsigned(2), .unsigned(3)])
        let type = PTPDataType(0x4004)
        #expect(type.isArray && type.element == .uint16)
        #expect(type.description == "ARRAY<UINT16>")
        #expect(try PTPValue.decode(try array.encoded(as: type), as: type) == array)

        let clock = PTPValue.string("20261209T101500")
        #expect(try PTPValue.decode(try clock.encoded(as: .string), as: .string) == clock)
    }

    @Test func signedAndUnsignedCompareByNumber() {
        #expect(PTPValue.signed(5).sameNumber(as: .unsigned(5)))
        #expect(!PTPValue.signed(-1).sameNumber(as: .unsigned(UInt64.max)))
    }
}
