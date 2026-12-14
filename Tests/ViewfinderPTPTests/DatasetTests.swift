import Foundation
import Testing

@testable import ViewfinderPTP

/// Builds DevicePropDesc datasets the way cameras send them.
private func descriptor(
    code: UInt32, codeWidth: Int, type: PTPDataType, writable: Bool = true,
    factory: PTPValue, current: PTPValue, form: (inout ByteWriter) throws -> Void
) throws -> Data {
    var writer = ByteWriter()
    if codeWidth == 4 { writer.u32(code) } else { writer.u16(UInt16(code)) }
    writer.u16(type.rawValue)
    writer.u8(writable ? 1 : 0)
    writer.append(try factory.encoded(as: type))
    writer.append(try current.encoded(as: type))
    try form(&writer)
    return writer.data
}

@Suite("Datasets")
struct DatasetTests {
    @Test func extendedEnumerationOf64BitScreenSizes() throws {
        let sizes: [UInt64] = [0x17A0_0D4A_0019_0000, 0x0F00_0870_0019_0000]
        let data = try descriptor(
            code: 0x0001_D0A0, codeWidth: 4, type: .uint64, factory: .unsigned(sizes[0]),
            current: .unsigned(sizes[1])
        ) { writer in
            writer.u8(0x02)
            writer.u16(UInt16(sizes.count))
            sizes.forEach { writer.u64($0) }
        }
        let parsed = try #require(PTPSession.parseDescriptor(data, for: PTPPropertyCode(0x0001_D0A0)))
        #expect(parsed.dataType == .uint64)
        #expect(parsed.current == .unsigned(sizes[1]))
        #expect(parsed.form == .enumeration(sizes.map(PTPValue.unsigned)))
        #expect(parsed.trailingBytes == 0)
    }

    @Test func standardRangeOfSignedEightBit() throws {
        let data = try descriptor(
            code: 0xD1B1, codeWidth: 2, type: .int8, writable: false, factory: .signed(0), current: .signed(-2)
        ) { writer in
            writer.u8(0x01)
            writer.i8(-9)
            writer.i8(9)
            writer.i8(1)
        }
        let parsed = try #require(PTPSession.parseDescriptor(data, for: PTPPropertyCode(0xD1B1)))
        #expect(parsed.code == PTPPropertyCode(0xD1B1))
        #expect(!parsed.isWritable)
        #expect(parsed.current == .signed(-2))
        #expect(parsed.form == .range(minimum: .signed(-9), maximum: .signed(9), step: .signed(1)))
    }

    @Test func sixteenBitCodeAnsweredWithAThirtyTwoBitField() throws {
        // Some bodies answer the standard operation with the Ex layout. Both must parse.
        let data = try descriptor(
            code: 0xD1AA, codeWidth: 4, type: .uint32, factory: .unsigned(800), current: .unsigned(800)
        ) { writer in
            writer.u8(0x02)
            writer.u16(2)
            writer.u32(800)
            writer.u32(1600)
        }
        let parsed = try #require(PTPSession.parseDescriptor(data, for: PTPPropertyCode(0xD1AA)))
        #expect(parsed.dataType == .uint32)
        #expect(parsed.form == .enumeration([.unsigned(800), .unsigned(1600)]))
    }

    @Test func stringEnumerationAndPadding() throws {
        var data = try descriptor(
            code: 0x5003, codeWidth: 2, type: .string, factory: .string("6048x3400"),
            current: .string("3024x1700")
        ) { writer in
            writer.u8(0x02)
            writer.u16(2)
            writer.ptpString("6048x3400")
            writer.ptpString("3024x1700")
        }
        data.append(contentsOf: [0, 0])
        let parsed = try #require(PTPSession.parseDescriptor(data, for: PTPPropertyCode(0x5003)))
        #expect(parsed.current == .string("3024x1700"))
        #expect(parsed.trailingBytes == 2)
    }

    @Test func formsDecideWhatMayBeWritten() throws {
        let list = PTPPropertyDescriptor(
            code: PTPPropertyCode(0xD1AA), dataType: .uint32, isWritable: true, factoryDefault: .unsigned(800),
            current: .unsigned(800), form: .enumeration([.unsigned(800), .unsigned(1600)]), trailingBytes: 0)
        #expect(list.allows(.unsigned(1600)))
        #expect(list.allows(.signed(800)))
        #expect(!list.allows(.unsigned(1000)))

        let range = PTPPropertyDescriptor(
            code: PTPPropertyCode(0xD21A), dataType: .uint16, isWritable: true, factoryDefault: .unsigned(5000),
            current: .unsigned(5600), form: .range(minimum: .unsigned(2500), maximum: .unsigned(10000), step: .unsigned(10)),
            trailingBytes: 0)
        #expect(range.allows(.unsigned(5610)))
        #expect(!range.allows(.unsigned(5615)))
        #expect(!range.allows(.unsigned(10010)))
        #expect(!range.allows(.signed(-10)))

        let open = PTPPropertyDescriptor(
            code: PTPPropertyCode(0xD1B1), dataType: .int8, isWritable: true, factoryDefault: .signed(0),
            current: .signed(0), form: .none, trailingBytes: 0)
        #expect(open.allows(.signed(-100)))
        #expect(!open.allows(.signed(200)))
    }

    @Test func deviceInfo() throws {
        var writer = ByteWriter()
        writer.u16(100)
        writer.u32(0x0A)
        writer.u16(100)
        writer.ptpString("")
        writer.u16(0)
        for list: [UInt16] in [[0x1001, 0x943A], [0x4006], [0x5001, 0xD1AA], [0x3801], [0x3801, 0x300D]] {
            writer.u32(UInt32(list.count))
            list.forEach { writer.u16($0) }
        }
        ["Nikon Corporation", "ZR", "V2.00", "1234567"].forEach { writer.ptpString($0) }

        let info = try PTPDeviceInfo(writer.data)
        #expect(info.model == "ZR")
        #expect(info.deviceVersion == "V2.00")
        #expect(info.operations == [.getDeviceInfo, .getDevicePropDescEx])
        #expect(info.properties == [PTPPropertyCode(0x5001), PTPPropertyCode(0xD1AA)])
        #expect(info.imageFormats == [0x3801, 0x300D])
    }

    @Test func initAckWithAndWithoutVersion() throws {
        var writer = ByteWriter()
        writer.u32(7)
        writer.append(Data(repeating: 0x5A, count: 16))
        writer.nullTerminatedUTF16("ZR_1234")
        let short = try PTPIPTransport.parseAck(writer.data)
        #expect(short.connectionNumber == 7)
        #expect(short.name == "ZR_1234")
        #expect(short.protocolVersion == nil)

        writer.u32(0x0001_0000)
        #expect(try PTPIPTransport.parseAck(writer.data).protocolVersion == 0x0001_0000)
    }
}

/// A transport that answers from a script, for checking what the session sends.
final class ScriptedTransport: PTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [PTPRequest] = []
    let answer: @Sendable (PTPRequest) -> PTPResult

    init(answer: @escaping @Sendable (PTPRequest) -> PTPResult = { _ in PTPResult(response: .ok) }) {
        self.answer = answer
    }

    var requests: [PTPRequest] { lock.withLock { sent } }
    let events = AsyncStream<PTPEvent> { $0.finish() }

    func perform(_ request: PTPRequest) async throws -> PTPResult {
        lock.withLock { sent.append(request) }
        return answer(request)
    }

    func close() async {}
}

@Suite("Read-only transport")
struct ReadOnlyTests {
    @Test func writesAndCommandsNeverLeaveTheMac() async throws {
        let wire = ScriptedTransport()
        let gate = PTPReadOnlyTransport(wire)
        for operation: PTPOperation in [.setDevicePropValueEx, .startMovieRecInCard, .formatStore, .mfDrive, .changeApplicationMode] {
            await #expect(throws: PTPTransportError.blockedByReadOnly(operation)) {
                try await gate.perform(PTPRequest(operation, [1]))
            }
        }
        // A read operation carrying data out is still a write.
        await #expect(throws: PTPTransportError.self) {
            try await gate.perform(PTPRequest(.getDevicePropValue, [0xD1AA], sending: Data([1])))
        }
        _ = try await gate.perform(PTPRequest(.getDeviceInfo))
        #expect(wire.requests.map(\.operation) == [.getDeviceInfo])

        let appMode = PTPReadOnlyTransport(wire, alsoAllow: [.changeApplicationMode])
        _ = try await appMode.perform(PTPRequest(.changeApplicationMode, [1]))
        #expect(wire.requests.last?.operation == .changeApplicationMode)
    }

    @Test func refusedValuesAreNotSent() async throws {
        var writer = ByteWriter()
        writer.u16(0xD1AA)
        writer.u16(PTPDataType.uint32.rawValue)
        writer.u8(1)
        writer.u32(800)
        writer.u32(800)
        writer.u8(0x02)
        writer.u16(1)
        writer.u32(800)
        let description = writer.data
        let wire = ScriptedTransport { request in
            request.operation == .getDevicePropDesc
                ? PTPResult(response: .ok, data: description) : PTPResult(response: .ok)
        }
        let session = PTPSession(transport: wire)
        await #expect(throws: PTPSessionError.valueNotAllowed(PTPPropertyCode(0xD1AA), .unsigned(1600))) {
            try await session.set(PTPPropertyCode(0xD1AA), to: .unsigned(1600))
        }
        #expect(!wire.requests.contains { $0.operation == .setDevicePropValue })

        try await session.set(PTPPropertyCode(0xD1AA), to: .unsigned(800))
        let write = try #require(wire.requests.last)
        #expect(write.operation == .setDevicePropValue)
        #expect(write.dataPhase == .send(Data([0x20, 0x03, 0, 0])))
    }

    @Test func readOnlyPropertiesAreNotWritten() async throws {
        var writer = ByteWriter()
        writer.u16(0x5001)
        writer.u16(PTPDataType.uint8.rawValue)
        writer.u8(0)
        writer.u8(80)
        writer.u8(80)
        writer.u8(0x00)
        let description = writer.data
        let wire = ScriptedTransport { request in
            request.operation == .getDevicePropDesc
                ? PTPResult(response: .ok, data: description) : PTPResult(response: .ok)
        }
        let session = PTPSession(transport: wire)
        await #expect(throws: PTPSessionError.notWritable(PTPPropertyCode(0x5001))) {
            try await session.set(PTPPropertyCode(0x5001), to: .unsigned(80))
        }
        #expect(wire.requests.map(\.operation) == [.getDevicePropDesc])
    }
}
