import Foundation

// Objects on the camera's cards: the standard ObjectInfo dataset, byte-range reads, and the
// checks a file name from the camera has to pass before it is written to disk.

/// The standard ObjectInfo dataset (PIMA 15740 section 5.5.2), as GetObjectInfo returns it.
public struct PTPObjectInfo: Hashable, Sendable {
    public let storageID: UInt32
    public let format: UInt16
    public let protectionStatus: UInt16
    /// ObjectCompressedSize. ``sizeNotFitting`` means the file is 4 GiB or larger and its real
    /// size has to be asked for separately.
    public let compressedSize: UInt32
    public let thumbFormat: UInt16
    public let thumbCompressedSize: UInt32
    public let thumbWidth: UInt32
    public let thumbHeight: UInt32
    public let imageWidth: UInt32
    public let imageHeight: UInt32
    public let imageBitDepth: UInt32
    public let parent: UInt32
    public let associationType: UInt16
    public let associationDescription: UInt32
    public let sequenceNumber: UInt32
    /// As the camera sent it. Check it with ``PTPFileName/safe(_:)`` before using it on disk.
    public let filename: String
    /// `YYYYMMDDThhmmss`, possibly with tenths and a zone; empty when the camera leaves it out.
    public let captureDate: String
    public let modificationDate: String
    public let keywords: String

    /// The ObjectCompressedSize value that means "doesn't fit in 32 bits".
    public static let sizeNotFitting: UInt32 = 0xFFFF_FFFF
    /// The association format: a folder, not a file.
    public static let folderFormat: UInt16 = 0x3001

    public var needsSizeQuery: Bool { compressedSize == Self.sizeNotFitting }
    public var isFolder: Bool { format == Self.folderFormat }
    public var isProtected: Bool { protectionStatus != 0 }

    public init(
        storageID: UInt32, format: UInt16, protectionStatus: UInt16 = 0, compressedSize: UInt32,
        thumbFormat: UInt16 = 0, thumbCompressedSize: UInt32 = 0, thumbWidth: UInt32 = 0,
        thumbHeight: UInt32 = 0, imageWidth: UInt32 = 0, imageHeight: UInt32 = 0,
        imageBitDepth: UInt32 = 0, parent: UInt32 = 0, associationType: UInt16 = 0,
        associationDescription: UInt32 = 0, sequenceNumber: UInt32 = 0, filename: String,
        captureDate: String = "", modificationDate: String = "", keywords: String = ""
    ) {
        self.storageID = storageID
        self.format = format
        self.protectionStatus = protectionStatus
        self.compressedSize = compressedSize
        self.thumbFormat = thumbFormat
        self.thumbCompressedSize = thumbCompressedSize
        self.thumbWidth = thumbWidth
        self.thumbHeight = thumbHeight
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.imageBitDepth = imageBitDepth
        self.parent = parent
        self.associationType = associationType
        self.associationDescription = associationDescription
        self.sequenceNumber = sequenceNumber
        self.filename = filename
        self.captureDate = captureDate
        self.modificationDate = modificationDate
        self.keywords = keywords
    }

    /// Parses a GetObjectInfo payload. The three strings after the file name are optional:
    /// a camera that stops after the name still parses.
    public static func parse(_ data: Data) throws -> PTPObjectInfo {
        var reader = ByteReader(data)
        let storageID = try reader.u32()
        let format = try reader.u16()
        let protection = try reader.u16()
        let size = try reader.u32()
        let thumbFormat = try reader.u16()
        let thumbSize = try reader.u32()
        let thumbWidth = try reader.u32()
        let thumbHeight = try reader.u32()
        let width = try reader.u32()
        let height = try reader.u32()
        let depth = try reader.u32()
        let parent = try reader.u32()
        let associationType = try reader.u16()
        let associationDescription = try reader.u32()
        let sequence = try reader.u32()
        let name = try reader.ptpString()
        func optionalString() -> String {
            guard !reader.isAtEnd else { return "" }
            return (try? reader.ptpString()) ?? ""
        }
        let captured = optionalString()
        let modified = optionalString()
        let keywords = optionalString()
        return PTPObjectInfo(
            storageID: storageID, format: format, protectionStatus: protection, compressedSize: size,
            thumbFormat: thumbFormat, thumbCompressedSize: thumbSize, thumbWidth: thumbWidth,
            thumbHeight: thumbHeight, imageWidth: width, imageHeight: height, imageBitDepth: depth,
            parent: parent, associationType: associationType,
            associationDescription: associationDescription, sequenceNumber: sequence, filename: name,
            captureDate: captured, modificationDate: modified, keywords: keywords)
    }

    /// The payload a camera sends for this object. Used by tests and nothing else.
    public func encoded() -> Data {
        var writer = ByteWriter()
        writer.u32(storageID)
        writer.u16(format)
        writer.u16(protectionStatus)
        writer.u32(compressedSize)
        writer.u16(thumbFormat)
        writer.u32(thumbCompressedSize)
        writer.u32(thumbWidth)
        writer.u32(thumbHeight)
        writer.u32(imageWidth)
        writer.u32(imageHeight)
        writer.u32(imageBitDepth)
        writer.u32(parent)
        writer.u16(associationType)
        writer.u32(associationDescription)
        writer.u32(sequenceNumber)
        writer.ptpString(filename)
        writer.ptpString(captureDate)
        writer.ptpString(modificationDate)
        writer.ptpString(keywords)
        return writer.data
    }
}

/// PTP date-time strings: `YYYYMMDDThhmmss`, optionally followed by `.s` tenths and a `Z` or
/// `±hhmm` zone. Without a zone the time is the camera's local time, read as this Mac's.
public enum PTPDateTime {
    public static func parse(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let scalars = Array(text.utf8)
        guard scalars.count >= 15, scalars[8] == UInt8(ascii: "T") else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for index in range {
                let digit = Int(scalars[index]) - 48
                guard (0...9).contains(digit) else { return nil }
                value = value * 10 + digit
            }
            return value
        }
        guard let year = number(0..<4), let month = number(4..<6), let day = number(6..<8),
            let hour = number(9..<11), let minute = number(11..<13), let second = number(13..<15),
            (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61
        else { return nil }
        var zone = timeZone
        var rest = scalars[15...]
        if rest.first == UInt8(ascii: ".") {
            rest = rest.dropFirst().drop { (48...57).contains($0) }
        }
        if rest.first == UInt8(ascii: "Z") {
            zone = TimeZone(secondsFromGMT: 0) ?? zone
        } else if let sign = rest.first, sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-"),
            rest.count >= 5
        {
            let digits = Array(rest.dropFirst().prefix(4)).map { Int($0) - 48 }
            if digits.allSatisfy({ (0...9).contains($0) }) {
                let offset = (digits[0] * 10 + digits[1]) * 3600 + (digits[2] * 10 + digits[3]) * 60
                zone = TimeZone(secondsFromGMT: sign == UInt8(ascii: "+") ? offset : -offset) ?? zone
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))
    }
}

public enum PTPTransferError: Error, Equatable, Sendable {
    /// The file is 4 GiB or larger and the camera doesn't list the operation that reads past it.
    case largeFileNotSupported(UInt64)
    /// The camera didn't say how large the file is.
    case sizeUnknown
    /// A chunk came back empty before the end of the file.
    case emptyChunk(at: UInt64)
    /// A chunk came back longer than asked for.
    case chunkTooLong(UInt64, asked: UInt64)
    case zeroChunkSize
}

/// One byte-range read of a file on the card.
///
/// Standard GetPartialObject (0x101B) takes a 32-bit offset and count. A read that starts, ends
/// or reaches past 4 GiB uses Nikon's GetPartialObjectEx (0x9431), which splits the 64-bit
/// offset and count into low and high words. The 0x9431 layout is not checked on a ZR yet.
public struct PTPPartialRead: Hashable, Sendable {
    public let handle: UInt32
    public let offset: UInt64
    /// What this read asks for, already trimmed to the end of the file.
    public let count: UInt64
    public let operation: PTPOperation
    public let parameters: [UInt32]

    public var end: UInt64 { offset + count }

    /// Plans the read at `offset` of at most `maximum` bytes. Nil once `offset` is at the end.
    public static func plan(
        handle: UInt32, offset: UInt64, maximum: UInt64, fileSize: UInt64, extendedReadOffered: Bool
    ) throws -> PTPPartialRead? {
        guard maximum > 0 else { throw PTPTransferError.zeroChunkSize }
        guard offset < fileSize else { return nil }
        let count = min(maximum, fileSize - offset)
        let limit = UInt64(UInt32.max)
        let needsExtended = offset > limit || count > limit || offset + count > limit
        if needsExtended {
            guard extendedReadOffered else { throw PTPTransferError.largeFileNotSupported(fileSize) }
            return PTPPartialRead(
                handle: handle, offset: offset, count: count, operation: .getPartialObjectEx,
                parameters: [handle, low(offset), high(offset), low(count), high(count)])
        }
        return PTPPartialRead(
            handle: handle, offset: offset, count: count, operation: .getPartialObject,
            parameters: [handle, UInt32(offset), UInt32(count)])
    }

    /// Checks a returned chunk against the plan. A short chunk is fine (the next read continues
    /// after it); an empty or overlong one is not.
    public func accept(_ received: Int) throws -> UInt64 {
        let got = UInt64(received)
        guard got > 0 else { throw PTPTransferError.emptyChunk(at: offset) }
        guard got <= count else { throw PTPTransferError.chunkTooLong(got, asked: count) }
        return got
    }

    static func low(_ value: UInt64) -> UInt32 { UInt32(truncatingIfNeeded: value) }
    static func high(_ value: UInt64) -> UInt32 { UInt32(truncatingIfNeeded: value >> 32) }
}

/// File names from the camera are network input. Before one becomes part of a path on this Mac
/// it has to be a plain file name: no folders, no way out of the download folder, nothing hidden
/// and no control characters. Names that fail are refused, not repaired.
public enum PTPFileName {
    public static let maximumBytes = 255

    public static func safe(_ name: String) -> String? {
        guard !name.isEmpty, name.utf8.count <= maximumBytes else { return nil }
        guard !name.hasPrefix("."), name != "..", !name.hasSuffix(" ") else { return nil }
        for scalar in name.unicodeScalars {
            switch scalar.value {
            case 0x00...0x1F, 0x7F, 0x2028, 0x2029: return nil
            default: break
            }
            if scalar == "/" || scalar == "\\" || scalar == ":" { return nil }
        }
        return name
    }

    /// The name without its extension, upper-cased: `A002_C046_0630SB.R3D` and
    /// `a002_c046_0630sb.mp4` share a stem.
    public static func stem(of name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name.uppercased() }
        return String(name[..<dot]).uppercased()
    }

    /// The extension, lower-cased, without the dot. Empty when there is none.
    public static func fileExtension(of name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }
}
