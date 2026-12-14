import Foundation
import ViewfinderPTP

/// One autofocus box from the live-view header, in the header's whole-image coordinate space.
public struct NikonAFBox: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let centerX: Int
    public let centerY: Int
}

/// How the body is held, from header byte 839.
public enum NikonBodyRotation: UInt8, Sendable {
    case landscape = 0
    /// Rotated counter-clockwise: the grip is up.
    case gripUp = 1
    /// Rotated clockwise: the grip is down.
    case gripDown = 2
    case upsideDown = 3
}

/// A timecode from the live-view header.
public struct NikonTimecode: Sendable, Equatable, CustomStringConvertible {
    public let running: Bool
    public let hours: Int
    public let minutes: Int
    public let seconds: Int
    public let frames: Int
    public var description: String {
        String(format: "%02d:%02d:%02d:%02d", hours, minutes, seconds, frames)
    }
}

/// Audio meter readings from the header: 0 (silence) to 14 (full scale). How the steps map to dB
/// is not known.
public struct NikonAudioLevels: Sendable, Equatable {
    public let peakLeft: Int
    public let peakRight: Int
    public let left: Int
    public let right: Int
    public static let fullScale = 14
}

/// The display-information header Nikon puts in front of each live-view JPEG.
///
/// Its fields are big-endian, unlike the PTP containers around them. Layout and evidence:
/// docs/protocol-notes.md §11.
public struct NikonLiveViewHeader: Sendable, Equatable {
    /// 1024 on the ZR and other recent bodies, 512 on the first Z bodies.
    public let length: Int
    /// The whole image size that AF coordinates refer to, such as 6048 × 3400.
    public let wholeWidth: Int
    public let wholeHeight: Int
    /// True when the body reports focus achieved (byte 42 = 2).
    public let inFocus: Bool
    public let subjectDetectionActive: Bool
    public let trackingActive: Bool
    /// Box 0 is the AF area, box 1 a face, box 2 an eye.
    public let boxes: [NikonAFBox]
    public let selectedBox: Int
    /// The authoritative record state (byte 828). Nil on 512-byte headers.
    public let isRecording: Bool?
    public let timecode: NikonTimecode?
    public let rotation: NikonBodyRotation?
    public let audio: NikonAudioLevels?
    /// Degrees. Roll runs 0–360, positive counter-clockwise. Nil when the body marks it unreliable.
    public let roll: Double?
    public let pitch: Double?
    public let yaw: Double?

    public init(_ bytes: [UInt8], length: Int) {
        let reader = ByteReader(bytes)
        func u8(_ at: Int) -> UInt8? { at < bytes.count ? bytes[at] : nil }
        func u16(_ at: Int) -> Int { Int(reader.u16BE(at: at) ?? 0) }
        func angle(_ at: Int) -> Double? {
            guard length >= 1024, let raw = reader.u32BE(at: at), raw != 0xFFFF_FFFF else { return nil }
            return Double(Int32(bitPattern: raw)) / 65536
        }
        self.length = length
        wholeWidth = u16(16)
        wholeHeight = u16(18)
        inFocus = u8(42) == 2
        subjectDetectionActive = u8(43) == 1
        trackingActive = (u8(46) ?? 0) != 0
        selectedBox = Int(u8(45) ?? 0)
        let count = min(Int(u8(44) ?? 0), 96)
        boxes = (0..<count).compactMap { index in
            let at = 48 + 8 * index
            guard at + 8 <= min(length, bytes.count) else { return nil }
            return NikonAFBox(width: u16(at), height: u16(at + 2), centerX: u16(at + 4), centerY: u16(at + 6))
        }
        if length >= 1024, bytes.count >= 852 {
            func level(_ at: Int) -> Int { min(Int(bytes[at]), NikonAudioLevels.fullScale) }
            audio = NikonAudioLevels(peakLeft: level(824), peakRight: level(825), left: level(826), right: level(827))
            isRecording = bytes[828] == 1
            timecode = NikonTimecode(
                running: bytes[831] == 1, hours: Int(bytes[832]), minutes: Int(bytes[833]),
                seconds: Int(bytes[834]), frames: Int(bytes[835]))
            rotation = NikonBodyRotation(rawValue: bytes[839])
        } else {
            audio = nil
            isRecording = nil
            timecode = nil
            rotation = nil
        }
        roll = angle(840)
        pitch = angle(844)
        yaw = angle(848)
    }
}

/// A live-view object: the header and the JPEG after it.
public struct NikonLiveViewFrame: Sendable {
    public let header: NikonLiveViewHeader
    public let jpeg: Data

    /// Splits a GetLiveViewImageEx payload. The JPEG is found by its start marker (at 1024, then
    /// 512, then anywhere in the first 2 KB) and runs to its last end marker. The length field at
    /// offset 12 is not used: its byte order is disputed.
    public init(_ data: Data) throws {
        let bytes = [UInt8](data)
        func isStart(_ at: Int) -> Bool {
            at >= 0 && at + 3 <= bytes.count && bytes[at] == 0xFF && bytes[at + 1] == 0xD8 && bytes[at + 2] == 0xFF
        }
        let start: Int
        if isStart(1024) {
            start = 1024
        } else if isStart(512) {
            start = 512
        } else if let found = (0..<min(2048, bytes.count)).first(where: isStart) {
            start = found
        } else {
            throw PTPDecodingError.invalid("no JPEG in a \(bytes.count)-byte live-view object")
        }
        var end = bytes.count
        var index = bytes.count - 2
        while index > start {
            if bytes[index] == 0xFF && bytes[index + 1] == 0xD9 {
                end = index + 2
                break
            }
            index -= 1
        }
        let headerLength = start >= 1024 ? 1024 : (start >= 512 ? 512 : start)
        header = NikonLiveViewHeader(Array(bytes[0..<headerLength]), length: headerLength)
        jpeg = data.subdata(in: (data.startIndex + start)..<(data.startIndex + end))
    }
}
