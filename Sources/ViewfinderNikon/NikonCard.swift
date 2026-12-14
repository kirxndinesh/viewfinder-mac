import Foundation
import ViewfinderPTP

// The cards: listing, thumbnails, downloads, delete and star ratings (batch 5).
//
// Listing, thumbnails, partial reads and delete are standard PTP. The 4 GiB path (GetObjectSize
// 0x9421 and GetPartialObjectEx 0x9431) and the rating property 0xDC8A come from OpenCine's notes
// and are not checked on a ZR: the app labels them "parameters unverified".

/// What a file on the card is, from its extension first (the ZR's object-format codes are not
/// sourced), then from the standard format code.
public enum NikonMediaKind: String, Sendable, CaseIterable, Codable {
    /// A movie this Mac can play: MOV, MP4.
    case clip
    /// A movie that needs Nikon's or RED's decoder: N-RAW (NEV) or R3D. Plays from its proxy.
    case rawClip
    /// JPEG, HEIF, TIFF, PNG.
    case photo
    /// NEF, NRW, DNG.
    case rawPhoto
    case other

    public static func of(name: String, format: UInt16) -> NikonMediaKind {
        switch PTPFileName.fileExtension(of: name) {
        case "mov", "mp4", "m4v": return .clip
        case "nev", "r3d": return .rawClip
        case "jpg", "jpeg", "hif", "heif", "heic", "tif", "tiff", "png": return .photo
        case "nef", "nrw", "dng": return .rawPhoto
        default: break
        }
        switch format {
        case 0x300B, 0x300D, 0xB982: return .clip
        case 0x3801, 0x3808, 0x380B, 0x380D: return .photo
        case 0x3811: return .rawPhoto
        default: return .other
        }
    }

    public var isMovie: Bool { self == .clip || self == .rawClip }
    public var isStill: Bool { self == .photo || self == .rawPhoto }
}

/// One file on a card.
///
/// Identity is the card, name, size and capture time, not the PTP handle: handles can change
/// between sessions, so anything kept across them (ratings shown, downloads) keys on ``id``.
public struct NikonCardItem: Hashable, Sendable, Identifiable {
    public let storageID: UInt32
    /// Valid for this session only.
    public let handle: UInt32
    /// Passed ``PTPFileName/safe(_:)``.
    public let name: String
    public let format: UInt16
    /// The size from ObjectInfo. 0xFFFFFFFF means 4 GiB or larger.
    public let reportedSize: UInt32
    /// The real size, once known: the reported one, or what GetObjectSize said.
    public var size: UInt64?
    public let captured: Date?
    public let capturedText: String
    public let width: UInt32
    public let height: UInt32
    public let isProtected: Bool
    public let kind: NikonMediaKind

    public var id: String { "\(storageID)/\(name)/\(reportedSize)/\(capturedText)" }
    public var stem: String { PTPFileName.stem(of: name) }
    public var fileExtension: String { PTPFileName.fileExtension(of: name) }
    public var isLarge: Bool { reportedSize == PTPObjectInfo.sizeNotFitting }

    public init?(handle: UInt32, info: PTPObjectInfo) {
        guard !info.isFolder, let name = PTPFileName.safe(info.filename) else { return nil }
        storageID = info.storageID
        self.handle = handle
        self.name = name
        format = info.format
        reportedSize = info.compressedSize
        size = info.needsSizeQuery ? nil : UInt64(info.compressedSize)
        capturedText = info.captureDate
        captured = PTPDateTime.parse(info.captureDate)
        width = info.imageWidth
        height = info.imageHeight
        isProtected = info.isProtected
        kind = NikonMediaKind.of(name: name, format: info.format)
    }
}

/// Pairs and filters over a card listing.
public enum NikonCardIndex {
    /// The playable file with the same stem as a raw clip: the proxy that R3D or N-RAW plays from.
    public static func proxy(for item: NikonCardItem, in items: [NikonCardItem]) -> NikonCardItem? {
        guard item.kind == .rawClip else { return nil }
        return items.first { $0.kind == .clip && $0.stem == item.stem }
    }

    /// The JPEG or HEIF shot together with a RAW photo (RAW + JPEG), if any.
    public static func companion(for item: NikonCardItem, in items: [NikonCardItem]) -> NikonCardItem? {
        guard item.kind == .rawPhoto else { return nil }
        return items.first { $0.kind == .photo && $0.stem == item.stem && $0.storageID == item.storageID }
    }

    /// Newest first, then by name.
    public static func sorted(_ items: [NikonCardItem]) -> [NikonCardItem] {
        items.sorted { a, b in
            switch (a.captured, b.captured) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }
}

/// Star ratings on card files: object property 0xDC8A, a UINT16 with 0, 1, 25, 50, 75, 100 for
/// no stars to five. From OpenCine's notes; not checked on a ZR (parameters unverified).
public enum NikonRating {
    public static let objectProperty: UInt32 = 0xDC8A
    public static let steps: [UInt16] = [0, 1, 25, 50, 75, 100]

    public static func value(stars: Int) -> UInt16 { steps[max(0, min(5, stars))] }

    /// Values between steps round down.
    public static func stars(value: UInt16) -> Int {
        steps.lastIndex { value >= $0 } ?? 0
    }
}

public enum NikonCardError: Error, Equatable, Sendable {
    /// The camera doesn't list the operation.
    case notOffered(PTPOperation)
    /// Not while the camera is recording: the card is busy with the clip.
    case whileRecording
    case refused(PTPOperation, PTPResponse)
    /// The card's copy changed or vanished since it was listed.
    case gone(String)
    /// The camera has the file write-protected.
    case protected(String)
    case cancelled
}

extension NikonCamera {
    private func require(_ operation: PTPOperation) throws {
        guard info?.supports(operation) ?? false else { throw NikonCardError.notOffered(operation) }
    }

    /// The cards in use: vendor and standard storage IDs, without duplicates and without the
    /// "no card" values 0 and 0xFFFFFFFF.
    public func cardStorageIDs() async throws -> [UInt32] {
        var ids: [UInt32] = []
        for operation in [PTPOperation.getVendorStorageIDs, .getStorageIDs]
        where info?.supports(operation) ?? false {
            let result = try await session.send(PTPRequest(operation))
            guard result.isOK else { continue }
            var reader = ByteReader(result.data)
            for id in (try? reader.array32()) ?? [] where id != 0 && id != 0xFFFF_FFFF && !ids.contains(id) {
                ids.append(id)
            }
        }
        return ids
    }

    /// Every file handle on one card.
    public func objectHandles(onCard storageID: UInt32) async throws -> [UInt32] {
        try require(.getObjectHandles)
        let result = try await session.send(PTPRequest(.getObjectHandles, [storageID, 0, 0]))
        guard result.isOK else { throw NikonCardError.refused(.getObjectHandles, result.response) }
        var reader = ByteReader(result.data)
        return try reader.array32()
    }

    public func objectInfo(_ handle: UInt32) async throws -> PTPObjectInfo {
        try require(.getObjectInfo)
        let result = try await session.send(PTPRequest(.getObjectInfo, [handle]))
        guard result.isOK else { throw NikonCardError.refused(.getObjectInfo, result.response) }
        return try PTPObjectInfo.parse(result.data)
    }

    /// One file's entry, or nil for a folder or a name that fails the safety check.
    public func cardItem(_ handle: UInt32) async throws -> NikonCardItem? {
        NikonCardItem(handle: handle, info: try await objectInfo(handle))
    }

    /// Lists every card. ObjectInfo is read a few files at a time, each batch in its own
    /// exclusive section, so live view keeps running between batches. `found` gets each batch.
    public func listCards(
        batch: Int = 6, found: @escaping @Sendable ([NikonCardItem]) async -> Void = { _ in }
    ) async throws -> [NikonCardItem] {
        var all: [NikonCardItem] = []
        for storageID in try await cardStorageIDs() {
            let handles = try await exclusive { try await objectHandles(onCard: storageID) }
            var start = 0
            while start < handles.count {
                try Task.checkCancellation()
                let slice = Array(handles[start..<min(handles.count, start + max(1, batch))])
                let items: [NikonCardItem] = try await exclusive {
                    var items: [NikonCardItem] = []
                    for handle in slice {
                        if let item = try? await cardItem(handle) { items.append(item) }
                    }
                    return items
                }
                all += items
                await found(items)
                start += slice.count
            }
        }
        return all
    }

    /// The camera's thumbnail (a small JPEG), or nil when it has none.
    public func thumbnail(_ handle: UInt32) async throws -> Data? {
        try require(.getThumb)
        let result = try await exclusive { try await session.send(PTPRequest(.getThumb, [handle])) }
        guard result.isOK, !result.data.isEmpty else { return nil }
        return result.data
    }

    /// The file's full size. A file of 4 GiB or more reports 0xFFFFFFFF in ObjectInfo, and its
    /// real size comes from Nikon's GetObjectSize (0x9421, a UINT64; not checked on a ZR).
    public func fileSize(of item: NikonCardItem) async throws -> UInt64 {
        if let size = item.size { return size }
        guard info?.supports(.getObjectSize) ?? false else {
            throw PTPTransferError.largeFileNotSupported(UInt64(item.reportedSize))
        }
        let result = try await exclusive { try await session.send(PTPRequest(.getObjectSize, [item.handle])) }
        guard result.isOK else { throw NikonCardError.refused(.getObjectSize, result.response) }
        var reader = ByteReader(result.data)
        let size = try reader.u64()
        guard size > 0, size != UInt64(UInt32.max) else { throw PTPTransferError.sizeUnknown }
        return size
    }

    /// One planned byte range, in its own exclusive section.
    public func read(_ plan: PTPPartialRead) async throws -> Data {
        try require(plan.operation)
        let result = try await exclusive { try await session.send(PTPRequest(plan.operation, plan.parameters)) }
        guard result.isOK else { throw NikonCardError.refused(plan.operation, result.response) }
        _ = try plan.accept(result.data.count)
        return result.data
    }

    /// Downloads a file into `folder`, `chunk` bytes per request, writing to `name.part` and
    /// renaming it when complete. An existing `.part` is resumed from its length. Returns the
    /// finished file. Stops with ``NikonCardError/whileRecording`` if recording starts (the
    /// `.part` stays for a resume) and with ``NikonCardError/cancelled`` when the task is.
    public func download(
        _ item: NikonCardItem, into folder: URL, chunk: UInt64 = 4 << 20,
        progress: @escaping @Sendable (UInt64, UInt64) async -> Void = { _, _ in }
    ) async throws -> URL {
        if isRecording == true { throw NikonCardError.whileRecording }
        let total = try await fileSize(of: item)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appendingPathComponent(item.name + ".part")
        if !fileManager.fileExists(atPath: partial.path) {
            fileManager.createFile(atPath: partial.path, contents: nil)
        }
        let handle = try FileHandle(forUpdating: partial)
        defer { try? handle.close() }
        var offset = try handle.seekToEnd()
        if offset > total {
            try handle.truncate(atOffset: 0)
            offset = 0
        }
        let extended = info?.supports(.getPartialObjectEx) ?? false
        await progress(offset, total)
        while let plan = try PTPPartialRead.plan(
            handle: item.handle, offset: offset, maximum: chunk, fileSize: total, extendedReadOffered: extended)
        {
            if Task.isCancelled { throw NikonCardError.cancelled }
            if isRecording == true { throw NikonCardError.whileRecording }
            let data = try await read(plan)
            try handle.write(contentsOf: data)
            offset += UInt64(data.count)
            await progress(offset, total)
        }
        try handle.synchronize()
        try handle.close()
        let finished = Self.freeName(item.name, in: folder)
        try fileManager.moveItem(at: partial, to: finished)
        return finished
    }

    /// `name`, or `name 2.ext`, `name 3.ext`, … when the folder already has one.
    nonisolated static func freeName(_ name: String, in folder: URL) -> URL {
        let fileManager = FileManager.default
        var candidate = folder.appendingPathComponent(name)
        var number = 2
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }

    /// Deletes a file from the card (standard DeleteObject). Not while recording. The app asks
    /// first, every time.
    public func delete(_ item: NikonCardItem) async throws {
        try require(.deleteObject)
        if isRecording == true { throw NikonCardError.whileRecording }
        if item.isProtected { throw NikonCardError.protected(item.name) }
        let result = try await exclusive { try await session.send(PTPRequest(.deleteObject, [item.handle])) }
        switch result.response {
        case .ok: return
        case .accessDenied: throw NikonCardError.protected(item.name)
        default: throw NikonCardError.refused(.deleteObject, result.response)
        }
    }

    /// The file's star rating, 0 to 5 (parameters unverified).
    public func rating(of item: NikonCardItem) async throws -> Int {
        try require(.getObjectPropValue)
        let result = try await exclusive {
            try await session.send(PTPRequest(.getObjectPropValue, [item.handle, NikonRating.objectProperty]))
        }
        guard result.isOK else { throw NikonCardError.refused(.getObjectPropValue, result.response) }
        var reader = ByteReader(result.data)
        return NikonRating.stars(value: try reader.u16())
    }

    /// Sets the file's star rating, 0 to 5 (parameters unverified), and returns what the camera
    /// then reports.
    @discardableResult
    public func setRating(_ stars: Int, for item: NikonCardItem) async throws -> Int {
        try require(.setObjectPropValue)
        var writer = ByteWriter()
        writer.u16(NikonRating.value(stars: stars))
        let payload = writer.data
        let result = try await exclusive {
            try await session.send(
                PTPRequest(.setObjectPropValue, [item.handle, NikonRating.objectProperty], sending: payload))
        }
        guard result.isOK else { throw NikonCardError.refused(.setObjectPropValue, result.response) }
        return (try? await rating(of: item)) ?? stars
    }
}
