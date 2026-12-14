import Foundation

/// Which way data moves in a transaction.
public enum PTPDataPhase: Sendable, Equatable {
    /// No data, or data from the camera to the host.
    case none
    /// Data from the host to the camera.
    case send(Data)
}

/// One PTP operation to perform.
public struct PTPRequest: Sendable, Equatable {
    public var operation: PTPOperation
    public var parameters: [UInt32]
    public var dataPhase: PTPDataPhase

    public init(_ operation: PTPOperation, _ parameters: [UInt32] = [], sending data: Data? = nil) {
        self.operation = operation
        self.parameters = parameters
        self.dataPhase = data.map(PTPDataPhase.send) ?? .none
    }
}

/// What the camera answered.
public struct PTPResult: Sendable, Equatable {
    public let response: PTPResponse
    public let parameters: [UInt32]
    /// Data the camera sent in the data phase; empty when there was none.
    public let data: Data

    public init(response: PTPResponse, parameters: [UInt32] = [], data: Data = Data()) {
        self.response = response
        self.parameters = parameters
        self.data = data
    }

    public var isOK: Bool { response == .ok }
}

/// An event the camera raised.
public struct PTPEvent: Sendable, Equatable {
    public let code: PTPEventCode
    public let transactionID: UInt32
    public let parameters: [UInt32]

    public init(code: PTPEventCode, transactionID: UInt32 = 0, parameters: [UInt32] = []) {
        self.code = code
        self.transactionID = transactionID
        self.parameters = parameters
    }
}

/// Errors from the link to the camera, as opposed to the camera refusing an operation.
public enum PTPTransportError: Error, Equatable, Sendable {
    case notConnected
    case connectionFailed(String)
    case closed
    /// The camera refused the initiator. Reason codes are in docs/protocol-notes.md.
    case initRefused(reason: UInt32)
    case unexpectedPacket(type: UInt32, while: String)
    case transactionMismatch(expected: UInt32, received: UInt32)
    case timedOut(String)
    /// A read-only transport stopped an operation that could change the camera.
    case blockedByReadOnly(PTPOperation)
}

/// A way to send PTP operations to a camera: PTP-IP over Wi-Fi, or PTP over USB.
///
/// Transactions are performed one at a time, in call order. Session bookkeeping (OpenSession,
/// transaction IDs) belongs to the transport because USB and PTP-IP handle it differently.
public protocol PTPTransport: AnyObject, Sendable {
    /// Performs one transaction. Throws only for link failures; a camera refusal comes back as a
    /// result whose `response` is not `.ok`.
    func perform(_ request: PTPRequest) async throws -> PTPResult
    /// Events from the camera, for as long as the link is up.
    var events: AsyncStream<PTPEvent> { get }
    /// Closes the link. Safe to call more than once.
    func close() async
}

/// Runs `body`, throwing ``PTPTransportError/timedOut(_:)`` if it takes longer than `seconds`.
func withTimeout<T: Sendable>(
    _ seconds: Double, _ what: String, _ body: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw PTPTransportError.timedOut(what)
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw PTPTransportError.timedOut(what) }
        return first
    }
}
