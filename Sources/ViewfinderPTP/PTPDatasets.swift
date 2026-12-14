import Foundation

/// A property value decoded by its PTP data type.
public enum PTPValue: Hashable, Sendable, CustomStringConvertible {
    case signed(Int64)
    case unsigned(UInt64)
    /// INT128 / UINT128, kept as their 16 little-endian bytes.
    case wide(Data)
    case string(String)
    case array([PTPValue])

    /// Reads one value of `type` from `reader`.
    public static func read(_ type: PTPDataType, from reader: inout ByteReader) throws -> PTPValue {
        if type == .string { return .string(try reader.ptpString()) }
        if type.isArray {
            let count = Int(try reader.u32())
            guard let width = type.element.scalarWidth, count * width <= reader.remaining else {
                throw PTPDecodingError.invalid("array of \(type) with \(count) elements")
            }
            return .array(try (0..<count).map { _ in try read(type.element, from: &reader) })
        }
        switch type.rawValue {
        case 0x0001: return .signed(Int64(try reader.i8()))
        case 0x0002: return .unsigned(UInt64(try reader.u8()))
        case 0x0003: return .signed(Int64(try reader.i16()))
        case 0x0004: return .unsigned(UInt64(try reader.u16()))
        case 0x0005: return .signed(Int64(try reader.i32()))
        case 0x0006: return .unsigned(UInt64(try reader.u32()))
        case 0x0007: return .signed(try reader.i64())
        case 0x0008: return .unsigned(try reader.u64())
        case 0x0009, 0x000A: return .wide(try reader.data(16))
        default: throw PTPDecodingError.invalid("unknown data type \(type)")
        }
    }

    /// Decodes a whole GetDevicePropValue payload of `type`.
    public static func decode(_ data: Data, as type: PTPDataType) throws -> PTPValue {
        var reader = ByteReader(data)
        return try read(type, from: &reader)
    }

    /// Encodes the value as `type` for SetDevicePropValue. Integers are range-checked.
    public func encoded(as type: PTPDataType) throws -> Data {
        var writer = ByteWriter()
        try write(as: type, into: &writer)
        return writer.data
    }

    func write(as type: PTPDataType, into writer: inout ByteWriter) throws {
        if type == .string {
            guard case let .string(text) = self else { throw PTPDecodingError.invalid("\(self) is not a string") }
            return writer.ptpString(text)
        }
        if type.isArray {
            guard case let .array(items) = self else { throw PTPDecodingError.invalid("\(self) is not an array") }
            writer.u32(UInt32(items.count))
            for item in items { try item.write(as: type.element, into: &writer) }
            return
        }
        if type.rawValue == 0x0009 || type.rawValue == 0x000A {
            guard case let .wide(bytes) = self, bytes.count == 16 else {
                throw PTPDecodingError.invalid("\(self) is not a 16-byte value")
            }
            return writer.append(bytes)
        }
        func fits<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let value: T? =
                switch self {
                case let .signed(number): T(exactly: number)
                case let .unsigned(number): T(exactly: number)
                default: nil
                }
            guard let value else { throw PTPDecodingError.invalid("\(self) does not fit \(type)") }
            return value
        }
        switch type.rawValue {
        case 0x0001: writer.i8(try fits(Int8.self))
        case 0x0002: writer.u8(try fits(UInt8.self))
        case 0x0003: writer.i16(try fits(Int16.self))
        case 0x0004: writer.u16(try fits(UInt16.self))
        case 0x0005: writer.i32(try fits(Int32.self))
        case 0x0006: writer.u32(try fits(UInt32.self))
        case 0x0007: writer.i64(try fits(Int64.self))
        case 0x0008: writer.u64(try fits(UInt64.self))
        default: throw PTPDecodingError.invalid("cannot encode \(type)")
        }
    }

    /// The value as a signed integer, when it is an integer that fits.
    public var int64Value: Int64? {
        switch self {
        case let .signed(value): value
        case let .unsigned(value): Int64(exactly: value)
        default: nil
        }
    }

    /// The value as an unsigned integer, when it is a non-negative integer.
    public var uint64Value: UInt64? {
        switch self {
        case let .signed(value): UInt64(exactly: value)
        case let .unsigned(value): value
        default: nil
        }
    }

    public var description: String {
        switch self {
        case let .signed(value): "\(value)"
        case let .unsigned(value): "\(value)"
        case let .wide(bytes): "0x" + bytes.reversed().map { String(format: "%02X", $0) }.joined()
        case let .string(text): "\"\(text)\""
        case let .array(items): "[" + items.map(\.description).joined(separator: ", ") + "]"
        }
    }
}

/// What a property accepts, from its DevicePropDesc.
public enum PTPPropertyForm: Hashable, Sendable {
    case none
    case range(minimum: PTPValue, maximum: PTPValue, step: PTPValue)
    case enumeration([PTPValue])
}

/// A parsed DevicePropDesc dataset.
public struct PTPPropertyDescriptor: Hashable, Sendable {
    public let code: PTPPropertyCode
    public let dataType: PTPDataType
    /// False when the camera reports the property as read-only right now.
    public let isWritable: Bool
    public let factoryDefault: PTPValue
    public let current: PTPValue
    public let form: PTPPropertyForm
    /// Bytes after the form that the format does not account for. Some Nikon Ex responses pad
    /// the dataset; this keeps them visible instead of failing the parse.
    public let trailingBytes: Int

    /// Parses a DevicePropDesc. Standard responses carry a 16-bit property code; Nikon's Ex
    /// responses carry a 32-bit one. Pass the width the operation used.
    public static func parse(_ data: Data, codeWidth: Int) throws -> PTPPropertyDescriptor {
        var reader = ByteReader(data)
        let code: UInt32 = codeWidth == 4 ? try reader.u32() : UInt32(try reader.u16())
        let type = PTPDataType(try reader.u16())
        let getSet = try reader.u8()
        let factory = try PTPValue.read(type, from: &reader)
        let current = try PTPValue.read(type, from: &reader)
        var form = PTPPropertyForm.none
        if !reader.isAtEnd {
            switch try reader.u8() {
            case 0x01:
                form = .range(
                    minimum: try PTPValue.read(type, from: &reader),
                    maximum: try PTPValue.read(type, from: &reader),
                    step: try PTPValue.read(type, from: &reader))
            case 0x02:
                let count = Int(try reader.u16())
                form = .enumeration(try (0..<count).map { _ in try PTPValue.read(type, from: &reader) })
            default:
                break
            }
        }
        return PTPPropertyDescriptor(
            code: PTPPropertyCode(code), dataType: type, isWritable: getSet != 0,
            factoryDefault: factory, current: current, form: form, trailingBytes: reader.remaining)
    }
}

/// The DeviceInfo dataset (GetDeviceInfo).
public struct PTPDeviceInfo: Hashable, Sendable {
    public let standardVersion: UInt16
    public let vendorExtensionID: UInt32
    public let vendorExtensionVersion: UInt16
    public let vendorExtensionDescription: String
    public let functionalMode: UInt16
    public let operations: [PTPOperation]
    public let events: [PTPEventCode]
    public let properties: [PTPPropertyCode]
    public let captureFormats: [UInt16]
    public let imageFormats: [UInt16]
    public let manufacturer: String
    public let model: String
    public let deviceVersion: String
    public let serialNumber: String

    public init(_ data: Data) throws {
        var reader = ByteReader(data)
        standardVersion = try reader.u16()
        vendorExtensionID = try reader.u32()
        vendorExtensionVersion = try reader.u16()
        vendorExtensionDescription = try reader.ptpString()
        functionalMode = try reader.u16()
        operations = try reader.array16().map(PTPOperation.init(rawValue:))
        events = try reader.array16().map(PTPEventCode.init(rawValue:))
        properties = try reader.array16().map { PTPPropertyCode(UInt32($0)) }
        captureFormats = try reader.array16()
        imageFormats = try reader.array16()
        manufacturer = try reader.ptpString()
        model = try reader.ptpString()
        deviceVersion = try reader.ptpString()
        serialNumber = try reader.ptpString()
    }
}

/// A StorageInfo dataset (GetStorageInfo).
public struct PTPStorageInfo: Hashable, Sendable {
    public let storageType: UInt16
    public let filesystemType: UInt16
    public let accessCapability: UInt16
    public let maxCapacity: UInt64
    public let freeSpaceInBytes: UInt64
    public let freeSpaceInImages: UInt32
    public let storageDescription: String
    public let volumeLabel: String

    public init(_ data: Data) throws {
        var reader = ByteReader(data)
        storageType = try reader.u16()
        filesystemType = try reader.u16()
        accessCapability = try reader.u16()
        maxCapacity = try reader.u64()
        freeSpaceInBytes = try reader.u64()
        freeSpaceInImages = try reader.u32()
        storageDescription = try reader.ptpString()
        volumeLabel = try reader.ptpString()
    }
}
