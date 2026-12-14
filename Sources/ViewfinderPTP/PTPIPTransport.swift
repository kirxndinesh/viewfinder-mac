import Foundation
import Network

/// PTP-IP packet types (CIPA DC-005).
enum PTPIPPacketType: UInt32 {
    case initCommandRequest = 1
    case initCommandAck = 2
    case initEventRequest = 3
    case initEventAck = 4
    case initFail = 5
    case operationRequest = 6
    case operationResponse = 7
    case event = 8
    case startData = 9
    case data = 10
    case cancel = 11
    case endData = 12
    case probeRequest = 13
    case probeResponse = 14
}

/// One TCP connection carrying PTP-IP packets.
final class PTPIPSocket: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        connection = NWConnection(
            host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 15_740,
            using: parameters)
        queue = DispatchQueue(label: "viewfinder.ptpip.\(host).\(port)")
    }

    /// Opens the connection, failing on refusal instead of waiting for the network to change.
    func open() async throws {
        let once = Once()
        try await withTaskCancellationHandler {
            try await waitUntilReady(once)
        } onCancel: { [connection] in
            connection.cancel()
        }
    }

    private func waitUntilReady(_ once: Once) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { [connection] state in
                switch state {
                case .ready:
                    once.run { continuation.resume() }
                case let .failed(error), let .waiting(error):
                    once.run {
                        connection.cancel()
                        continuation.resume(throwing: PTPTransportError.connectionFailed("\(error)"))
                    }
                case .cancelled:
                    once.run { continuation.resume(throwing: PTPTransportError.closed) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    // Cancelling a send or receive cancels the connection: a transaction cut off midway leaves
    // the stream unreadable anyway, and it is the only way to wake a read that is still waiting.
    // Without it a timeout could never finish, because a task group waits for all its children.

    func send(_ data: Data) async throws {
        try await withTaskCancellationHandler {
            try await sendNow(data)
        } onCancel: { [connection] in
            connection.cancel()
        }
    }

    private func sendNow(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(
                content: data,
                completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: PTPTransportError.connectionFailed("\(error)"))
                    } else {
                        continuation.resume()
                    }
                })
        }
    }

    func receive(exactly count: Int) async throws -> Data {
        try await withTaskCancellationHandler {
            try await receiveNow(exactly: count)
        } onCancel: { [connection] in
            connection.cancel()
        }
    }

    private func receiveNow(exactly count: Int) async throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: count - buffer.count) {
                    data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: PTPTransportError.connectionFailed("\(error)"))
                    } else if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if isComplete {
                        continuation.resume(throwing: PTPTransportError.closed)
                    } else {
                        continuation.resume(returning: Data())
                    }
                }
            }
            buffer.append(chunk)
        }
        return buffer
    }

    /// Writes one packet: UINT32 length (header included), UINT32 type, payload.
    func sendPacket(_ type: PTPIPPacketType, _ payload: Data = Data()) async throws {
        var writer = ByteWriter()
        writer.u32(UInt32(8 + payload.count))
        writer.u32(type.rawValue)
        writer.append(payload)
        try await send(writer.data)
    }

    /// Reads one packet. Packets larger than `limit` are treated as a broken stream.
    func readPacket(limit: Int = 256 << 20) async throws -> (type: UInt32, payload: Data) {
        var header = ByteReader(try await receive(exactly: 8))
        let length = Int(try header.u32())
        let type = try header.u32()
        guard length >= 8, length <= limit else {
            throw PTPTransportError.unexpectedPacket(type: type, while: "reading a \(length)-byte packet")
        }
        let payload = length > 8 ? try await receive(exactly: length - 8) : Data()
        return (type, payload)
    }

    func cancel() { connection.cancel() }
}

/// Runs a closure once, however many callbacks race to run it.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}

/// PTP over TCP/IP: a command connection for transactions and an event connection for events.
///
/// Transactions run strictly one at a time in call order: a second `perform` waits for the first
/// to finish, even across suspension points.
public actor PTPIPTransport: PTPTransport {
    /// Who this initiator says it is. The camera keys its pairing to these 16 bytes and name, so
    /// they must stay the same from one session to the next.
    public struct Identity: Sendable, Equatable {
        public var guid: Data
        public var name: String

        public init(guid: Data, name: String) {
            precondition(guid.count == 16, "a PTP-IP GUID is 16 bytes")
            self.guid = guid
            self.name = name
        }
    }

    /// What the camera said about itself in Init Command Ack.
    public struct Responder: Sendable, Equatable {
        public let connectionNumber: UInt32
        public let guid: Data
        public let name: String
        public let protocolVersion: UInt32?
    }

    public static let defaultPort: UInt16 = 15_740
    public static let protocolVersion: UInt32 = 0x0001_0000

    public nonisolated let events: AsyncStream<PTPEvent>
    private let eventSink: AsyncStream<PTPEvent>.Continuation
    private var command: PTPIPSocket?
    private var eventSocket: PTPIPSocket?
    private var eventReader: Task<Void, Never>?
    private var nextTransactionID: UInt32 = 1
    private var queueTail: Task<Void, Never>?
    public private(set) var responder: Responder?
    /// The address this link was opened to, once connected.
    public private(set) var host: String?
    /// Seconds a single transaction may take before the link is considered broken.
    public var transactionTimeout: Double = 15
    /// Largest data packet sent when writing to the camera.
    public var outgoingChunkSize = 32 * 1024

    public init() {
        (events, eventSink) = AsyncStream.makeStream(of: PTPEvent.self, bufferingPolicy: .bufferingNewest(512))
    }

    /// Opens both connections and performs the Init handshakes.
    @discardableResult
    public func connect(
        host: String, port: UInt16 = PTPIPTransport.defaultPort, identity: Identity, timeout: Double = 8
    ) async throws -> Responder {
        guard command == nil else { throw PTPTransportError.connectionFailed("already connected") }
        let command = PTPIPSocket(host: host, port: port)
        do {
            let responder = try await withTimeout(timeout, "connecting to \(host)") {
                try await command.open()
                var request = ByteWriter()
                request.append(identity.guid)
                request.nullTerminatedUTF16(identity.name)
                request.u32(PTPIPTransport.protocolVersion)
                try await command.sendPacket(.initCommandRequest, request.data)
                let (type, payload) = try await command.readPacket()
                if type == PTPIPPacketType.initFail.rawValue {
                    var reader = ByteReader(payload)
                    throw PTPTransportError.initRefused(reason: (try? reader.u32()) ?? 0)
                }
                guard type == PTPIPPacketType.initCommandAck.rawValue else {
                    throw PTPTransportError.unexpectedPacket(type: type, while: "waiting for Init Command Ack")
                }
                return try Self.parseAck(payload)
            }
            self.command = command
            self.responder = responder
            self.host = host

            let events = PTPIPSocket(host: host, port: port)
            try await withTimeout(timeout, "opening the event channel") {
                try await events.open()
                var request = ByteWriter()
                request.u32(responder.connectionNumber)
                try await events.sendPacket(.initEventRequest, request.data)
                let (type, payload) = try await events.readPacket()
                if type == PTPIPPacketType.initFail.rawValue {
                    var reader = ByteReader(payload)
                    throw PTPTransportError.initRefused(reason: (try? reader.u32()) ?? 0)
                }
                guard type == PTPIPPacketType.initEventAck.rawValue else {
                    throw PTPTransportError.unexpectedPacket(type: type, while: "waiting for Init Event Ack")
                }
            }
            eventSocket = events
            eventReader = Task { [eventSink] in await Self.readEvents(from: events, into: eventSink) }
            return responder
        } catch {
            command.cancel()
            await close()
            throw error
        }
    }

    static func parseAck(_ payload: Data) throws -> Responder {
        var reader = ByteReader(payload)
        let number = try reader.u32()
        let guid = try reader.data(16)
        var units: [UInt16] = []
        while reader.remaining >= 2 {
            let unit = try reader.u16()
            if unit == 0 { break }
            units.append(unit)
        }
        let version = reader.remaining >= 4 ? try reader.u32() : nil
        return Responder(
            connectionNumber: number, guid: guid, name: String(decoding: units, as: UTF16.self),
            protocolVersion: version)
    }

    private static func readEvents(from socket: PTPIPSocket, into sink: AsyncStream<PTPEvent>.Continuation) async {
        defer { sink.finish() }
        while !Task.isCancelled {
            guard let (type, payload) = try? await socket.readPacket() else { return }
            switch type {
            case PTPIPPacketType.event.rawValue:
                var reader = ByteReader(payload)
                guard let code = try? reader.u16(), let transaction = try? reader.u32() else { continue }
                var parameters: [UInt32] = []
                while reader.remaining >= 4, let parameter = try? reader.u32() { parameters.append(parameter) }
                sink.yield(PTPEvent(code: PTPEventCode(code), transactionID: transaction, parameters: parameters))
            case PTPIPPacketType.probeRequest.rawValue:
                try? await socket.sendPacket(.probeResponse)
            default:
                continue
            }
        }
    }

    public func perform(_ request: PTPRequest) async throws -> PTPResult {
        let previous = queueTail
        let job = Task { () async throws -> PTPResult in
            await previous?.value
            return try await self.run(request)
        }
        queueTail = Task { _ = try? await job.value }
        return try await job.value
    }

    private func run(_ request: PTPRequest) async throws -> PTPResult {
        guard let command else { throw PTPTransportError.notConnected }
        let transaction: UInt32
        if request.operation == .openSession {
            transaction = 0
            nextTransactionID = 1
        } else {
            transaction = nextTransactionID
            nextTransactionID = nextTransactionID >= 0xFFFF_FFFE ? 1 : nextTransactionID + 1
        }
        let chunkSize = outgoingChunkSize
        do {
            return try await withTimeout(transactionTimeout, "\(request.operation)") {
                try await Self.exchange(request, transaction: transaction, chunkSize: chunkSize, on: command)
            }
        } catch {
            // A transaction cut off midway leaves the stream unreadable: drop the link.
            await close()
            throw error
        }
    }

    private static func exchange(
        _ request: PTPRequest, transaction: UInt32, chunkSize: Int, on socket: PTPIPSocket
    ) async throws -> PTPResult {
        var operation = ByteWriter()
        if case .send = request.dataPhase { operation.u32(2) } else { operation.u32(1) }
        operation.u16(request.operation.rawValue)
        operation.u32(transaction)
        request.parameters.prefix(5).forEach { operation.u32($0) }
        try await socket.sendPacket(.operationRequest, operation.data)

        if case let .send(data) = request.dataPhase {
            var start = ByteWriter()
            start.u32(transaction)
            start.u64(UInt64(data.count))
            try await socket.sendPacket(.startData, start.data)
            var offset = 0
            repeat {
                let end = min(offset + chunkSize, data.count)
                var packet = ByteWriter()
                packet.u32(transaction)
                packet.append(data.subdata(in: offset..<end))
                try await socket.sendPacket(end == data.count ? .endData : .data, packet.data)
                offset = end
            } while offset < data.count
        }

        var incoming = Data()
        while true {
            let (type, payload) = try await socket.readPacket()
            var reader = ByteReader(payload)
            switch type {
            case PTPIPPacketType.startData.rawValue:
                let id = try reader.u32()
                guard id == transaction else { throw PTPTransportError.transactionMismatch(expected: transaction, received: id) }
                let total = try reader.u64()
                incoming.reserveCapacity(Int(min(total, 64 << 20)))
            case PTPIPPacketType.data.rawValue, PTPIPPacketType.endData.rawValue:
                let id = try reader.u32()
                guard id == transaction else { throw PTPTransportError.transactionMismatch(expected: transaction, received: id) }
                incoming.append(reader.rest())
            case PTPIPPacketType.operationResponse.rawValue:
                let code = try reader.u16()
                let id = try reader.u32()
                guard id == transaction else { throw PTPTransportError.transactionMismatch(expected: transaction, received: id) }
                var parameters: [UInt32] = []
                while reader.remaining >= 4 { parameters.append(try reader.u32()) }
                return PTPResult(response: PTPResponse(code), parameters: parameters, data: incoming)
            case PTPIPPacketType.probeRequest.rawValue:
                try await socket.sendPacket(.probeResponse)
            case PTPIPPacketType.event.rawValue:
                continue
            default:
                throw PTPTransportError.unexpectedPacket(type: type, while: "\(request.operation)")
            }
        }
    }

    public func close() async {
        eventReader?.cancel()
        eventReader = nil
        command?.cancel()
        eventSocket?.cancel()
        command = nil
        eventSocket = nil
        eventSink.finish()
    }
}
