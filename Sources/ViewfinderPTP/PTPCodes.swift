import Foundation

// Codes are open structs, not closed enums: the camera decides which codes exist, and any code
// it advertises can be sent, read or described without changing this module. The named
// constants are the ones Viewfinder uses by name; see docs/protocol-notes.md for their meaning.

/// A PTP operation code (UINT16).
public struct PTPOperation: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public init(_ rawValue: UInt16) { self.rawValue = rawValue }
    public var description: String { String(format: "0x%04X", rawValue) }

    // Standard PTP.
    public static let getDeviceInfo = Self(0x1001)
    public static let openSession = Self(0x1002)
    public static let closeSession = Self(0x1003)
    public static let getStorageIDs = Self(0x1004)
    public static let getStorageInfo = Self(0x1005)
    public static let getObjectHandles = Self(0x1007)
    public static let getObjectInfo = Self(0x1008)
    public static let getObject = Self(0x1009)
    public static let getThumb = Self(0x100A)
    public static let deleteObject = Self(0x100B)
    public static let initiateCapture = Self(0x100E)
    public static let formatStore = Self(0x100F)
    public static let getDevicePropDesc = Self(0x1014)
    public static let getDevicePropValue = Self(0x1015)
    public static let setDevicePropValue = Self(0x1016)
    public static let getPartialObject = Self(0x101B)
    public static let getObjectPropValue = Self(0x9803)
    public static let setObjectPropValue = Self(0x9804)

    // Nikon vendor.
    public static let afDrive = Self(0x90C1)
    public static let changeCameraMode = Self(0x90C2)
    public static let getEvent = Self(0x90C7)
    public static let deviceReady = Self(0x90C8)
    public static let getVendorPropCodes = Self(0x90CA)
    public static let startLiveView = Self(0x9201)
    public static let endLiveView = Self(0x9202)
    public static let mfDrive = Self(0x9204)
    public static let changeAfArea = Self(0x9205)
    public static let afDriveCancel = Self(0x9206)
    public static let initiateCaptureRecInMedia = Self(0x9207)
    public static let getVendorStorageIDs = Self(0x9209)
    public static let startMovieRecInCard = Self(0x920A)
    public static let endMovieRec = Self(0x920B)
    public static let terminateCapture = Self(0x920C)
    public static let getObjectSize = Self(0x9421)
    public static let getEventEx = Self(0x941C)
    public static let monitorOff = Self(0x9422)
    public static let startTracking = Self(0x9424)
    public static let endTracking = Self(0x9425)
    public static let changeAELock = Self(0x9426)
    public static let getLiveViewImageEx = Self(0x9428)
    public static let getPartialObjectEx = Self(0x9431)
    public static let pixelMapping = Self(0x9433)
    public static let changeApplicationMode = Self(0x9435)
    public static let resetMenu = Self(0x9436)
    public static let getVendorCodes = Self(0x9439)
    public static let getDevicePropDescEx = Self(0x943A)
    public static let getDevicePropValueEx = Self(0x943B)
    public static let setDevicePropValueEx = Self(0x943C)
    public static let confirmPairing = Self(0x935A)
    public static let getPairingInfo = Self(0x952B)
    public static let flickerReductionShutter = Self(0x9463)
    public static let powerZoom = Self(0x9464)
}

/// A PTP response code (UINT16).
public struct PTPResponse: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public init(_ rawValue: UInt16) { self.rawValue = rawValue }
    public var description: String { String(format: "0x%04X", rawValue) }

    public static let ok = Self(0x2001)
    public static let generalError = Self(0x2002)
    public static let sessionNotOpen = Self(0x2003)
    public static let invalidTransactionID = Self(0x2004)
    public static let operationNotSupported = Self(0x2005)
    public static let parameterNotSupported = Self(0x2006)
    public static let invalidStorageID = Self(0x2008)
    public static let storeNotAvailable = Self(0x2013)
    public static let devicePropNotSupported = Self(0x200A)
    public static let accessDenied = Self(0x200F)
    public static let deviceBusy = Self(0x2019)
    public static let invalidDevicePropFormat = Self(0x201B)
    public static let invalidDevicePropValue = Self(0x201C)
    public static let sessionAlreadyOpen = Self(0x201E)

    // Nikon vendor. Match by value: some sources label these differently (docs/protocol-notes.md §6).
    public static let hardwareError = Self(0xA001)
    public static let outOfFocus = Self(0xA002)
    public static let invalidStatus = Self(0xA004)
    public static let notInLiveView = Self(0xA00B)
    public static let mfDriveStepEnd = Self(0xA00C)
    public static let mfDriveStepInsufficiency = Self(0xA00E)
    public static let storeError = Self(0xA021)
    public static let storeUnformatted = Self(0xA022)
    public static let bulbReleaseBusy = Self(0xA200)
    public static let silentReleaseBusy = Self(0xA201)
    public static let movieFrameReleaseBusy = Self(0xA202)
}

/// A PTP event code (UINT16).
public struct PTPEventCode: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public init(_ rawValue: UInt16) { self.rawValue = rawValue }
    public var description: String { String(format: "0x%04X", rawValue) }

    public static let objectAdded = Self(0x4002)
    public static let devicePropChanged = Self(0x4006)
    public static let storeFull = Self(0x400A)
    public static let captureComplete = Self(0x400D)
    public static let movieRecordInterrupted = Self(0xC105)
    public static let movieRecordComplete = Self(0xC108)
    public static let movieRecordStarted = Self(0xC10A)
}

/// A device property code. Standard and Nikon codes fit in 16 bits; the ZR's newer properties
/// use 32-bit codes (0x0001_Dxxx) that only the "Ex" operations can address.
public struct PTPPropertyCode: RawRepresentable, Hashable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public init(_ rawValue: UInt32) { self.rawValue = rawValue }
    public var description: String {
        rawValue > 0xFFFF ? String(format: "0x%05X", rawValue) : String(format: "0x%04X", rawValue)
    }
    /// Whether the code needs the 32-bit "Ex" operations.
    public var isExtended: Bool { rawValue > 0xFFFF }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A PTP data type code, as DevicePropDesc reports it.
public struct PTPDataType: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public init(_ rawValue: UInt16) { self.rawValue = rawValue }

    public static let undefined = Self(0x0000)
    public static let int8 = Self(0x0001)
    public static let uint8 = Self(0x0002)
    public static let int16 = Self(0x0003)
    public static let uint16 = Self(0x0004)
    public static let int32 = Self(0x0005)
    public static let uint32 = Self(0x0006)
    public static let int64 = Self(0x0007)
    public static let uint64 = Self(0x0008)
    public static let int128 = Self(0x0009)
    public static let uint128 = Self(0x000A)
    public static let string = Self(0xFFFF)

    /// Array types are the element type with bit 14 set (0x4001 = array of INT8, and so on).
    public var isArray: Bool { rawValue & 0x4000 != 0 && rawValue != 0xFFFF }
    public var element: PTPDataType { isArray ? Self(rawValue & ~0x4000) : self }

    /// Byte width of one scalar of this type; nil for strings and unknown types.
    public var scalarWidth: Int? {
        switch element.rawValue {
        case 0x0001, 0x0002: 1
        case 0x0003, 0x0004: 2
        case 0x0005, 0x0006: 4
        case 0x0007, 0x0008: 8
        case 0x0009, 0x000A: 16
        default: nil
        }
    }

    public var isSigned: Bool { [0x0001, 0x0003, 0x0005, 0x0007, 0x0009].contains(element.rawValue) }

    public var description: String {
        let names: [UInt16: String] = [
            0x0001: "INT8", 0x0002: "UINT8", 0x0003: "INT16", 0x0004: "UINT16", 0x0005: "INT32",
            0x0006: "UINT32", 0x0007: "INT64", 0x0008: "UINT64", 0x0009: "INT128",
            0x000A: "UINT128", 0xFFFF: "STR",
        ]
        if isArray { return "ARRAY<" + (names[element.rawValue] ?? String(format: "0x%04X", rawValue)) + ">" }
        return names[rawValue] ?? String(format: "0x%04X", rawValue)
    }
}
