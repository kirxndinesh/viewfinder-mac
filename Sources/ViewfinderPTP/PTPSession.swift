import Foundation

/// Errors from a session: the camera refused an operation, sent something unreadable, or the
/// app tried to write a value the camera's own descriptor does not allow.
public enum PTPSessionError: Error, Equatable, Sendable {
    case refused(PTPOperation, PTPResponse)
    case malformed(PTPOperation, String)
    /// The value is outside what the property's descriptor accepts. Nothing was sent.
    case valueNotAllowed(PTPPropertyCode, PTPValue)
    /// The camera reports the property as read-only right now. Nothing was sent.
    case notWritable(PTPPropertyCode)
}

/// A PTP session on any transport: opening and closing it, discovering what the camera
/// supports, and reading, describing and writing properties.
///
/// The camera is the source of truth. Codes are not hard-wired: whatever the camera advertises
/// can be described and read, and writes are checked against the camera's own descriptor before
/// they are sent.
public actor PTPSession {
    public nonisolated let transport: any PTPTransport
    public private(set) var isOpen = false
    public private(set) var deviceInfo: PTPDeviceInfo?
    /// Vendor property codes from GetVendorCodes. Nikon's newer properties appear only here.
    public private(set) var vendorProperties: [PTPPropertyCode] = []
    private var descriptors: [PTPPropertyCode: PTPPropertyDescriptor] = [:]

    /// GetVendorCodes parameter that selects the vendor property list.
    public static let vendorPropertyListSelector: UInt32 = 0x0D

    public init(transport: any PTPTransport) {
        self.transport = transport
    }

    public nonisolated var events: AsyncStream<PTPEvent> { transport.events }

    // MARK: Session

    /// Opens session 1. A camera that says the session is already open counts as open.
    public func open(sessionID: UInt32 = 1) async throws {
        let result = try await transport.perform(PTPRequest(.openSession, [sessionID]))
        guard result.isOK || result.response == .sessionAlreadyOpen else {
            throw PTPSessionError.refused(.openSession, result.response)
        }
        isOpen = true
    }

    /// Closes the session if it is open, then the link. Never throws: this is the way out.
    ///
    /// Over Wi-Fi, CloseSession frees the camera's one initiator slot at once; without it a ZR
    /// can hold the slot for 30 s or more. Over USB the system owns the session, so pass false.
    public func close(sendCloseSession: Bool = true) async {
        if isOpen, sendCloseSession {
            _ = try? await transport.perform(PTPRequest(.closeSession))
        }
        isOpen = false
        await transport.close()
    }

    // MARK: Generic operations

    /// Performs any operation and returns the camera's answer, whatever it is.
    public func send(_ request: PTPRequest) async throws -> PTPResult {
        try await transport.perform(request)
    }

    /// Performs an operation that must succeed and returns its data.
    @discardableResult
    public func require(_ request: PTPRequest) async throws -> Data {
        let result = try await transport.perform(request)
        guard result.isOK else { throw PTPSessionError.refused(request.operation, result.response) }
        return result.data
    }

    // MARK: Discovery

    @discardableResult
    public func readDeviceInfo() async throws -> PTPDeviceInfo {
        let data = try await require(PTPRequest(.getDeviceInfo))
        do {
            let info = try PTPDeviceInfo(data)
            deviceInfo = info
            return info
        } catch {
            throw PTPSessionError.malformed(.getDeviceInfo, "\(error)")
        }
    }

    /// Whether the camera advertises `operation`. Unknown (no DeviceInfo yet) counts as yes, so
    /// a failed DeviceInfo read never locks features out; the camera still refuses what it lacks.
    public func supports(_ operation: PTPOperation) -> Bool {
        deviceInfo.map { $0.operations.contains(operation) } ?? true
    }

    /// Reads the vendor property list (GetVendorCodes): a UINT32 count, then 32-bit codes.
    @discardableResult
    public func readVendorPropertyCodes() async throws -> [PTPPropertyCode] {
        let data = try await require(PTPRequest(.getVendorCodes, [Self.vendorPropertyListSelector]))
        do {
            var reader = ByteReader(data)
            vendorProperties = try reader.array32().map(PTPPropertyCode.init(rawValue:))
            return vendorProperties
        } catch {
            throw PTPSessionError.malformed(.getVendorCodes, "\(error)")
        }
    }

    /// Every property the camera advertises: DeviceInfo's standard list plus the vendor list.
    public var advertisedProperties: [PTPPropertyCode] {
        Array(Set((deviceInfo?.properties ?? []) + vendorProperties)).sorted()
    }

    // MARK: Properties

    /// Reads a property's descriptor. 16-bit codes use GetDevicePropDesc and 32-bit codes the
    /// Ex operation. The code width inside the answer is checked rather than assumed, because
    /// cameras have been seen answering either way.
    ///
    /// A 16-bit code the standard operation refuses is tried once more with the Ex operation, as
    /// some bodies only describe certain properties that way. Values never take that detour:
    /// Ex value operations on 16-bit codes have dropped the connection on a ZR.
    @discardableResult
    public func describe(_ code: PTPPropertyCode) async throws -> PTPPropertyDescriptor {
        let operation: PTPOperation = code.isExtended ? .getDevicePropDescEx : .getDevicePropDesc
        var result = try await transport.perform(PTPRequest(operation, [code.rawValue]))
        var used = operation
        if !result.isOK, !code.isExtended, supports(.getDevicePropDescEx) {
            let retry = try await transport.perform(PTPRequest(.getDevicePropDescEx, [code.rawValue]))
            if retry.isOK {
                result = retry
                used = .getDevicePropDescEx
            }
        }
        guard result.isOK else { throw PTPSessionError.refused(operation, result.response) }
        guard let descriptor = Self.parseDescriptor(result.data, for: code) else {
            throw PTPSessionError.malformed(used, "descriptor for \(code) did not parse")
        }
        descriptors[code] = descriptor
        return descriptor
    }

    /// The last descriptor read for `code`, if any.
    public func cachedDescriptor(_ code: PTPPropertyCode) -> PTPPropertyDescriptor? {
        descriptors[code]
    }

    /// Parses a descriptor whose code field may be 16 or 32 bits wide, keeping the reading whose
    /// code matches the one asked for.
    public static func parseDescriptor(_ data: Data, for code: PTPPropertyCode) -> PTPPropertyDescriptor? {
        let widths = code.isExtended ? [4] : [4, 2]
        var fallback: PTPPropertyDescriptor?
        for width in widths {
            guard let descriptor = try? PTPPropertyDescriptor.parse(data, codeWidth: width),
                descriptor.code == code
            else { continue }
            if descriptor.trailingBytes == 0 { return descriptor }
            fallback = fallback ?? descriptor
        }
        return fallback
    }

    /// Reads a property's raw value bytes.
    public func rawValue(of code: PTPPropertyCode) async throws -> Data {
        let operation: PTPOperation = code.isExtended ? .getDevicePropValueEx : .getDevicePropValue
        return try await require(PTPRequest(operation, [code.rawValue]))
    }

    /// Reads a property's value, decoded by the type its descriptor reports (described first if
    /// this session has not described it yet).
    public func value(of code: PTPPropertyCode) async throws -> PTPValue {
        let type = try await dataType(of: code)
        let operation: PTPOperation = code.isExtended ? .getDevicePropValueEx : .getDevicePropValue
        let data = try await rawValue(of: code)
        do {
            return try PTPValue.decode(data, as: type)
        } catch {
            throw PTPSessionError.malformed(operation, "value of \(code) as \(type): \(error)")
        }
    }

    /// Writes a property. The camera must report it writable and the value must be one its
    /// descriptor allows; the descriptor is read fresh so a mode change on the body cannot leave a
    /// stale list in charge.
    public func set(_ code: PTPPropertyCode, to value: PTPValue) async throws {
        let descriptor = try await describe(code)
        guard descriptor.isWritable else { throw PTPSessionError.notWritable(code) }
        guard descriptor.allows(value) else { throw PTPSessionError.valueNotAllowed(code, value) }
        let data: Data
        do {
            data = try value.encoded(as: descriptor.dataType)
        } catch {
            throw PTPSessionError.valueNotAllowed(code, value)
        }
        try await setRaw(code, data)
    }

    /// Writes raw bytes to a property without checking them. For values the descriptor cannot
    /// express; prefer ``set(_:to:)``.
    public func setRaw(_ code: PTPPropertyCode, _ data: Data) async throws {
        let operation: PTPOperation = code.isExtended ? .setDevicePropValueEx : .setDevicePropValue
        try await require(PTPRequest(operation, [code.rawValue], sending: data))
    }

    private func dataType(of code: PTPPropertyCode) async throws -> PTPDataType {
        if let known = descriptors[code] { return known.dataType }
        return try await describe(code).dataType
    }

    // MARK: Storage

    /// Candidate storage IDs: the vendor list (when the camera has it) merged with the standard
    /// one, without 0 and 0xFFFFFFFF. A ZR's standard list holds placeholder IDs even with a card
    /// in, so a candidate is only a card once GetStorageInfo accepts it; see ``cards()``.
    public func storageIDs() async throws -> [UInt32] {
        var ids: [UInt32] = []
        for operation: PTPOperation in [.getVendorStorageIDs, .getStorageIDs] {
            guard operation == .getStorageIDs || supports(operation) else { continue }
            guard let result = try? await transport.perform(PTPRequest(operation)), result.isOK else { continue }
            var reader = ByteReader(result.data)
            guard let list = try? reader.array32() else { continue }
            for id in list where id != 0 && id != 0xFFFF_FFFF && !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    /// The card slots that hold a card, with their StorageInfo, in slot order.
    public func cards() async throws -> [(id: UInt32, info: PTPStorageInfo)] {
        var found: [(id: UInt32, info: PTPStorageInfo)] = []
        for id in try await storageIDs() {
            guard let info = try? await storageInfo(id) else { continue }
            found.append((id, info))
        }
        return found.sorted { $0.id < $1.id }
    }

    public func storageInfo(_ storageID: UInt32) async throws -> PTPStorageInfo {
        let data = try await require(PTPRequest(.getStorageInfo, [storageID]))
        do {
            return try PTPStorageInfo(data)
        } catch {
            throw PTPSessionError.malformed(.getStorageInfo, "\(error)")
        }
    }
}

extension PTPPropertyDescriptor {
    /// Whether the descriptor's form accepts `value`. Properties with no form accept any value
    /// of their type.
    public func allows(_ value: PTPValue) -> Bool {
        switch form {
        case .none:
            return (try? value.encoded(as: dataType)) != nil
        case let .enumeration(values):
            return values.contains { $0.sameNumber(as: value) }
        case let .range(minimum, maximum, step):
            if let number = value.int64Value, let low = minimum.int64Value, let high = maximum.int64Value {
                guard number >= low, number <= high else { return false }
                guard let stride = step.int64Value, stride > 0 else { return true }
                return (number - low) % stride == 0
            }
            if let number = value.uint64Value, let low = minimum.uint64Value, let high = maximum.uint64Value {
                guard number >= low, number <= high else { return false }
                guard let stride = step.uint64Value, stride > 0 else { return true }
                return (number - low) % stride == 0
            }
            return false
        }
    }
}

extension PTPValue {
    /// Equality that ignores whether an integer was decoded as signed or unsigned.
    public func sameNumber(as other: PTPValue) -> Bool {
        if self == other { return true }
        if let left = int64Value, let right = other.int64Value { return left == right }
        if let left = uint64Value, let right = other.uint64Value { return left == right }
        return false
    }
}

/// Wraps a transport so only operations that read are sent. Anything else is stopped before it
/// leaves the Mac. Used by the probe tool for a first look at a camera.
public final class PTPReadOnlyTransport: PTPTransport {
    /// Operations that only read state (plus opening and closing the session).
    public static let readOperations: Set<PTPOperation> = [
        .getDeviceInfo, .openSession, .closeSession, .getStorageIDs, .getStorageInfo,
        .getDevicePropDesc, .getDevicePropValue, .getVendorCodes, .getDevicePropDescEx,
        .getDevicePropValueEx, .getVendorStorageIDs,
    ]

    public let base: any PTPTransport
    public let allowed: Set<PTPOperation>

    /// `alsoAllow` adds named operations, such as ChangeApplicationMode, on purpose.
    public init(_ base: any PTPTransport, alsoAllow: Set<PTPOperation> = []) {
        self.base = base
        self.allowed = Self.readOperations.union(alsoAllow)
    }

    public var events: AsyncStream<PTPEvent> { base.events }

    public func perform(_ request: PTPRequest) async throws -> PTPResult {
        guard allowed.contains(request.operation), request.dataPhase == .none else {
            throw PTPTransportError.blockedByReadOnly(request.operation)
        }
        return try await base.perform(request)
    }

    public func close() async { await base.close() }
}
