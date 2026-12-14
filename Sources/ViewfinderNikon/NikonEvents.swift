import Foundation
import ViewfinderPTP

public enum NikonEventList {
    /// Entries beyond this are treated as a garbled payload.
    public static let maximumEntries = 2048

    /// Parses a GetEventEx payload: a UINT32 count, then per event a UINT16 code, a UINT16
    /// parameter count and that many UINT32 parameters. There is no transaction ID per entry.
    public static func parse(_ data: Data) throws -> [PTPEvent] {
        var reader = ByteReader(data)
        guard !reader.isAtEnd else { return [] }
        let count = Int(try reader.u32())
        guard count <= maximumEntries else {
            throw PTPDecodingError.invalid("GetEventEx claims \(count) events")
        }
        return try (0..<count).map { _ in
            let code = try reader.u16()
            let parameterCount = Int(try reader.u16())
            guard parameterCount <= 16 else {
                throw PTPDecodingError.invalid("event 0x\(String(code, radix: 16)) claims \(parameterCount) parameters")
            }
            let parameters = try (0..<parameterCount).map { _ in try reader.u32() }
            return PTPEvent(code: PTPEventCode(code), parameters: parameters)
        }
    }
}

/// Drops the second copy of an event that arrived on both channels.
///
/// The ZR may report an event on the event socket, in the GetEventEx queue, or both; which one is
/// unknown (docs/protocol-notes.md §7.2). Events carry no IDs, so the same code and parameters
/// seen again within the window count as one. Repeats of property changes are harmless to merge.
public struct NikonEventDeduplicator: Sendable {
    public var window: TimeInterval
    private var seen: [Key: Date] = [:]

    private struct Key: Hashable, Sendable {
        let code: UInt16
        let parameters: [UInt32]
    }

    public init(window: TimeInterval = 2) {
        self.window = window
    }

    /// True if the event is new and should be handled.
    public mutating func admit(_ event: PTPEvent, at now: Date = Date()) -> Bool {
        if seen.count > 256 { seen = seen.filter { now.timeIntervalSince($0.value) < window } }
        let key = Key(code: event.code.rawValue, parameters: event.parameters)
        if let last = seen[key], now.timeIntervalSince(last) < window { return false }
        seen[key] = now
        return true
    }
}

/// Reads the pairing code a camera returns from GetPairingInfo. Its encoding is not documented;
/// these are the forms tried, most likely first.
public enum NikonPairingCode {
    public static func decode(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        // ASCII digits, optionally NUL-padded. Anything but NULs after the first NUL means another
        // encoding: UTF-16 "4821" would otherwise read as "4".
        func digits(_ values: [UInt8]) -> String? {
            let trimmed = Array(values.prefix { $0 != 0 })
            guard !trimmed.isEmpty, trimmed.allSatisfy({ (0x30...0x39).contains($0) }),
                values.dropFirst(trimmed.count).allSatisfy({ $0 == 0 })
            else { return nil }
            return String(decoding: trimmed, as: UTF8.self)
        }
        if let text = digits(bytes) { return text }
        // UTF-16 little-endian digits.
        if bytes.count >= 2, bytes.count % 2 == 0 {
            let units = stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
            let trimmed = units.prefix { $0 != 0 }
            if !trimmed.isEmpty, trimmed.allSatisfy({ (0x30...0x39).contains($0) }) {
                return String(decoding: Array(trimmed), as: UTF16.self)
            }
        }
        // A length byte followed by ASCII digits.
        if bytes.count > 1, bytes[0] >= 1, Int(bytes[0]) <= bytes.count - 1, let text = digits(Array(bytes[1...(Int(bytes[0]))])) {
            return text
        }
        // A little-endian number.
        if bytes.count == 4 {
            let value = bytes.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
            return String(value)
        }
        return bytes.map { String(format: "%02X", $0) }.joined()
    }
}
