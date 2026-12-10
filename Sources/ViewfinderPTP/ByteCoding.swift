import Foundation

/// Errors from decoding bytes the camera sent.
public enum PTPDecodingError: Error, Equatable, Sendable {
    /// The data ended before a field could be read: `needed` bytes at `offset`, `available` left.
    case truncated(offset: Int, needed: Int, available: Int)
    /// A field held a value the format does not allow.
    case invalid(String)
}

/// Reads little-endian PTP fields (and the big-endian ones Nikon uses in live-view headers) from
/// a byte buffer, front to back.
public struct ByteReader: Sendable {
    public let bytes: [UInt8]
    public private(set) var offset: Int

    public init(_ data: Data, offset: Int = 0) {
        self.bytes = [UInt8](data)
        self.offset = offset
    }

    public init(_ bytes: [UInt8], offset: Int = 0) {
        self.bytes = bytes
        self.offset = offset
    }

    public var remaining: Int { bytes.count - offset }
    public var isAtEnd: Bool { offset >= bytes.count }

    private mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, remaining >= count else {
            throw PTPDecodingError.truncated(offset: offset, needed: count, available: remaining)
        }
        defer { offset += count }
        return bytes[offset..<(offset + count)]
    }

    private mutating func littleEndian(_ count: Int) throws -> UInt64 {
        var value: UInt64 = 0
        for (shift, byte) in try take(count).enumerated() {
            value |= UInt64(byte) << (8 * UInt64(shift))
        }
        return value
    }

    private mutating func bigEndian(_ count: Int) throws -> UInt64 {
        try take(count).reduce(0) { ($0 << 8) | UInt64($1) }
    }

    public mutating func u8() throws -> UInt8 { UInt8(try littleEndian(1)) }
    public mutating func u16() throws -> UInt16 { UInt16(try littleEndian(2)) }
    public mutating func u32() throws -> UInt32 { UInt32(try littleEndian(4)) }
    public mutating func u64() throws -> UInt64 { try littleEndian(8) }
    public mutating func i8() throws -> Int8 { Int8(bitPattern: try u8()) }
    public mutating func i16() throws -> Int16 { Int16(bitPattern: try u16()) }
    public mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }
    public mutating func i64() throws -> Int64 { Int64(bitPattern: try u64()) }

    public mutating func u16BE() throws -> UInt16 { UInt16(try bigEndian(2)) }
    public mutating func u32BE() throws -> UInt32 { UInt32(try bigEndian(4)) }

    public mutating func data(_ count: Int) throws -> Data { Data(try take(count)) }
    public mutating func rest() -> Data {
        defer { offset = bytes.count }
        return Data(bytes[min(offset, bytes.count)...])
    }

    public mutating func skip(_ count: Int) throws { _ = try take(count) }

    /// A PTP string: a one-byte count of UTF-16 code units including the terminator, then the
    /// UTF-16LE units. A count of 0 is the empty string.
    public mutating func ptpString() throws -> String {
        let count = Int(try u8())
        guard count > 0 else { return "" }
        var units: [UInt16] = []
        units.reserveCapacity(count)
        for _ in 0..<count { units.append(try u16()) }
        if units.last == 0 { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }

    /// A PTP array of 16-bit values: a UINT32 count, then the elements.
    public mutating func array16() throws -> [UInt16] {
        let count = Int(try u32())
        guard count * 2 <= remaining else {
            throw PTPDecodingError.truncated(offset: offset, needed: count * 2, available: remaining)
        }
        return try (0..<count).map { _ in try u16() }
    }

    /// A PTP array of 32-bit values: a UINT32 count, then the elements.
    public mutating func array32() throws -> [UInt32] {
        let count = Int(try u32())
        guard count * 4 <= remaining else {
            throw PTPDecodingError.truncated(offset: offset, needed: count * 4, available: remaining)
        }
        return try (0..<count).map { _ in try u32() }
    }

    /// Reads a big-endian UINT16 at an absolute offset without moving the cursor.
    public func u16BE(at position: Int) -> UInt16? {
        guard position >= 0, position + 2 <= bytes.count else { return nil }
        return UInt16(bytes[position]) << 8 | UInt16(bytes[position + 1])
    }

    /// Reads a big-endian UINT32 at an absolute offset without moving the cursor.
    public func u32BE(at position: Int) -> UInt32? {
        guard position >= 0, position + 4 <= bytes.count else { return nil }
        return bytes[position..<(position + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
    }
}

/// Builds little-endian PTP fields into a byte buffer.
public struct ByteWriter: Sendable {
    public private(set) var data = Data()

    public init() {}

    private mutating func littleEndian(_ value: UInt64, _ count: Int) {
        for shift in 0..<count {
            data.append(UInt8(truncatingIfNeeded: value >> (8 * UInt64(shift))))
        }
    }

    public mutating func u8(_ value: UInt8) { data.append(value) }
    public mutating func u16(_ value: UInt16) { littleEndian(UInt64(value), 2) }
    public mutating func u32(_ value: UInt32) { littleEndian(UInt64(value), 4) }
    public mutating func u64(_ value: UInt64) { littleEndian(value, 8) }
    public mutating func i8(_ value: Int8) { u8(UInt8(bitPattern: value)) }
    public mutating func i16(_ value: Int16) { u16(UInt16(bitPattern: value)) }
    public mutating func i32(_ value: Int32) { u32(UInt32(bitPattern: value)) }
    public mutating func i64(_ value: Int64) { u64(UInt64(bitPattern: value)) }
    public mutating func append(_ bytes: Data) { data.append(bytes) }

    /// A PTP string (see ``ByteReader/ptpString()``). Strings longer than 254 units are cut.
    public mutating func ptpString(_ text: String) {
        guard !text.isEmpty else { return u8(0) }
        let units = Array(text.utf16.prefix(254)) + [0]
        u8(UInt8(units.count))
        units.forEach { u16($0) }
    }

    /// UTF-16LE text followed by a two-byte terminator, as PTP-IP's Init packets carry names.
    public mutating func nullTerminatedUTF16(_ text: String) {
        text.utf16.forEach { u16($0) }
        u16(0)
    }
}
