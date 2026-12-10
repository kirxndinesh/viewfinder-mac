import Foundation

/// PTP over USB wraps every phase in a container: length u32, type u16, code u16, transaction ID
/// u32, then the payload (ISO 15740 / USB Still Image class). Transports that hand whole
/// containers to the system, such as ImageCaptureCore's `requestSendPTPCommand`, build and read
/// them with this. Untested on a cable: see docs/protocol-notes.md section 3.
public enum PTPUSBContainer {
    public enum Kind: UInt16, Sendable {
        case command = 1
        case data = 2
        case response = 3
        case event = 4
    }

    public enum DecodeError: Error, Equatable, Sendable {
        case tooShort(Int)
        case badLength(declared: Int, actual: Int)
        case wrongKind(UInt16)
    }

    public static let headerLength = 12

    /// The command container for a request. The data phase is not part of it: the transport
    /// sends that separately.
    public static func command(_ request: PTPRequest, transactionID: UInt32) -> Data {
        var writer = ByteWriter()
        writer.u32(UInt32(headerLength + 4 * request.parameters.count))
        writer.u16(Kind.command.rawValue)
        writer.u16(request.operation.rawValue)
        writer.u32(transactionID)
        request.parameters.forEach { writer.u32($0) }
        return writer.data
    }

    /// One container's header and payload.
    public struct Parsed: Sendable, Equatable {
        public let kind: UInt16
        public let code: UInt16
        public let transactionID: UInt32
        public let payload: Data
    }

    public static func parse(_ bytes: Data) throws -> Parsed {
        guard bytes.count >= headerLength else { throw DecodeError.tooShort(bytes.count) }
        var reader = ByteReader(bytes)
        let declared = Int(try reader.u32())
        guard declared >= headerLength, declared <= bytes.count else {
            throw DecodeError.badLength(declared: declared, actual: bytes.count)
        }
        let kind = try reader.u16()
        let code = try reader.u16()
        let transactionID = try reader.u32()
        let payload = try reader.data(declared - headerLength)
        return Parsed(kind: kind, code: code, transactionID: transactionID, payload: payload)
    }

    /// A transaction's result from the two blobs the system returns. Their order is documented
    /// inconsistently, so the response is found by its shape: whichever blob parses as a response
    /// container. The other blob is the data phase, either the raw dataset or a whole data
    /// container; a header is stripped only when all four of its fields agree with the
    /// transaction, so a dataset that merely starts with plausible bytes is never cut.
    public static func result(for operation: PTPOperation, _ first: Data, _ second: Data) throws -> PTPResult {
        for (response, data) in [(second, first), (first, second)] {
            guard let parsed = try? parse(response), parsed.kind == Kind.response.rawValue else { continue }
            var parameters: [UInt32] = []
            var reader = ByteReader(parsed.payload)
            while let value = try? reader.u32() { parameters.append(value) }
            return PTPResult(
                response: PTPResponse(parsed.code), parameters: parameters,
                data: strippingDataHeader(data, operation: operation, transactionID: parsed.transactionID))
        }
        let firstKind = (try? parse(first))?.kind ?? 0
        throw DecodeError.wrongKind(firstKind)
    }

    public static func event(_ bytes: Data) throws -> PTPEvent {
        let parsed = try parse(bytes)
        guard parsed.kind == Kind.event.rawValue else { throw DecodeError.wrongKind(parsed.kind) }
        var parameters: [UInt32] = []
        var reader = ByteReader(parsed.payload)
        while let value = try? reader.u32() { parameters.append(value) }
        return PTPEvent(code: PTPEventCode(parsed.code), transactionID: parsed.transactionID, parameters: parameters)
    }

    static func strippingDataHeader(_ bytes: Data, operation: PTPOperation, transactionID: UInt32) -> Data {
        guard bytes.count >= headerLength, let parsed = try? parse(bytes) else { return bytes }
        let declared = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).littleEndian) }
        guard declared == bytes.count, parsed.kind == Kind.data.rawValue, parsed.code == operation.rawValue,
            parsed.transactionID == transactionID
        else { return bytes }
        return parsed.payload
    }
}
