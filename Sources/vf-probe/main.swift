// vf-probe: a read-only first look at a camera over Wi-Fi.
//
// It opens a session, reads DeviceInfo, the vendor property list, every advertised property's
// descriptor and value, and the card slots, then closes. Every request goes through
// PTPReadOnlyTransport, so nothing that changes the camera can be sent, even by mistake.
//
//   swift run vf-probe --host 192.168.1.1 [--port 15740] [--json report.json] [--app-mode]
//
// --app-mode also sends ChangeApplicationMode(1), the step the app uses to take remote control.
// It changes the camera's mode, so it is off unless asked for.
//
// Text settings (owner name, copyright, network names and the like) are shown only as their
// length unless --show-text is given, so a report can be shared without personal details.

import Foundation
import ViewfinderPTP

struct Options {
    var host = ""
    var port = PTPIPTransport.defaultPort
    var jsonPath: String?
    var appMode = false
    var showText = false
}

func usage() -> Never {
    print("usage: vf-probe --host <address> [--port <n>] [--json <file>] [--app-mode] [--show-text]")
    exit(2)
}

func parseOptions() -> Options {
    var options = Options()
    var arguments = CommandLine.arguments.dropFirst().makeIterator()
    func required<T>(_ value: T?) -> T {
        guard let value else { usage() }
        return value
    }
    while let argument = arguments.next() {
        switch argument {
        case "--host": options.host = required(arguments.next())
        case "--port": options.port = required(arguments.next().flatMap(UInt16.init))
        case "--json": options.jsonPath = required(arguments.next())
        case "--app-mode": options.appMode = true
        case "--show-text": options.showText = true
        case "-h", "--help": usage()
        default: usage()
        }
    }
    if options.host.isEmpty { usage() }
    return options
}

/// Viewfinder's PTP-IP identity. The camera keys pairing to it, so the probe uses the same one
/// and the camera sees the app it already knows rather than a stranger asking to pair.
let viewfinderIdentity = PTPIPTransport.Identity(
    guid: Data([0x4F, 0x70, 0x65, 0x6E, 0x5A, 0x43, 0x69, 0x6E, 0x65, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66]),
    name: "WTU-iPhone")

struct Report: Encodable {
    struct Responder: Encodable {
        var connectionNumber: UInt32
        var name: String
        var protocolVersion: String?
    }
    struct Device: Encodable {
        var manufacturer: String
        var model: String
        var firmware: String
        var serialEnding: String
        var standardVersion: UInt16
        var vendorExtensionID: String
    }
    struct Property: Encodable {
        var code: String
        var source: String
        var type: String?
        var writable: Bool?
        var current: String?
        var factoryDefault: String?
        var form: String?
        var values: [String]?
        var trailingBytes: Int?
        var valueBytes: String?
        var error: String?
    }
    struct Storage: Encodable {
        var id: String
        var description: String
        var capacityBytes: UInt64
        var freeBytes: UInt64
    }
    struct Step: Encodable {
        var operation: String
        var parameters: [String]
        var outcome: String
        var milliseconds: Int
    }

    var tool = "vf-probe"
    var date = ISO8601DateFormatter().string(from: Date())
    var host: String
    var responder: Responder?
    var device: Device?
    var operations: [String] = []
    var events: [String] = []
    var properties: [Property] = []
    var storage: [Storage] = []
    var steps: [Step] = []
    var problems: [String] = []
}

func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

/// Records every transaction's outcome and time for the report.
final class RecordingTransport: PTPTransport, @unchecked Sendable {
    let base: any PTPTransport
    private let lock = NSLock()
    private var recorded: [Report.Step] = []

    init(_ base: any PTPTransport) { self.base = base }

    var events: AsyncStream<PTPEvent> { base.events }
    var steps: [Report.Step] { lock.withLock { recorded } }

    func perform(_ request: PTPRequest) async throws -> PTPResult {
        let start = Date()
        let parameters = request.parameters.map { String(format: "0x%X", $0) }
        func record(_ outcome: String) {
            let step = Report.Step(
                operation: request.operation.description, parameters: parameters, outcome: outcome,
                milliseconds: Int(Date().timeIntervalSince(start) * 1000))
            lock.withLock { recorded.append(step) }
        }
        do {
            let result = try await base.perform(request)
            record(result.response.description + (result.data.isEmpty ? "" : " (\(result.data.count) bytes)"))
            return result
        } catch {
            record("error: \(error)")
            throw error
        }
    }

    func close() async { await base.close() }
}

func formSummary(_ form: PTPPropertyForm) -> (String, [String]?) {
    switch form {
    case .none: ("none", nil)
    case let .range(minimum, maximum, step): ("range \(shown(minimum))…\(shown(maximum)) step \(shown(step))", nil)
    case let .enumeration(values): ("\(values.count) values", values.map(shown))
    }
}

/// Hides text values unless asked: a string becomes its length.
func shown(_ value: PTPValue) -> String {
    guard !options.showText else { return value.description }
    switch value {
    case let .string(text): return text.isEmpty ? "\"\"" : "<text, \(text.count) characters>"
    case let .array(items): return "[" + items.map(shown).joined(separator: ", ") + "]"
    default: return value.description
    }
}

/// Raw value bytes for the report; bytes that look like a PTP string are hidden unless asked.
func shownBytes(_ data: Data) -> String {
    let looksLikeText = data.count >= 3 && data.count == 1 + 2 * Int(data[data.startIndex])
    return looksLikeText && !options.showText ? "<text, \(data.count) bytes>" : hex(data)
}

func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

let options = parseOptions()
var report = Report(host: options.host)
let link = PTPIPTransport()
let recorder = RecordingTransport(link)
let gate = PTPReadOnlyTransport(recorder, alsoAllow: options.appMode ? [.changeApplicationMode] : [])
let session = PTPSession(transport: gate)

print("vf-probe: read-only look at \(options.host):\(options.port)")
do {
    let responder = try await link.connect(host: options.host, port: options.port, identity: viewfinderIdentity)
    report.responder = .init(
        connectionNumber: responder.connectionNumber, name: responder.name,
        protocolVersion: responder.protocolVersion.map { String(format: "0x%08X", $0) })
    print("connected: \(responder.name) (connection \(responder.connectionNumber))")
} catch {
    print("could not connect: \(error)")
    exit(1)
}

do {
    try await session.open()
    print("session open")
} catch {
    report.problems.append("OpenSession: \(error)")
    print("OpenSession refused: \(error)")
}

if options.appMode {
    let result = try? await session.send(PTPRequest(.changeApplicationMode, [1]))
    let outcome = result.map { $0.response.description } ?? "failed"
    print("ChangeApplicationMode(1): \(outcome)")
}

do {
    let info = try await session.readDeviceInfo()
    report.device = .init(
        manufacturer: info.manufacturer, model: info.model, firmware: info.deviceVersion,
        serialEnding: String(info.serialNumber.suffix(4)), standardVersion: info.standardVersion,
        vendorExtensionID: String(format: "0x%08X", info.vendorExtensionID))
    report.operations = info.operations.map(\.description)
    report.events = info.events.map(\.description)
    print("\(info.manufacturer) \(info.model), firmware \(info.deviceVersion)")
    print("advertises \(info.operations.count) operations, \(info.events.count) events, \(info.properties.count) standard properties")
} catch {
    report.problems.append("GetDeviceInfo: \(error)")
    print("GetDeviceInfo failed: \(error)")
}

if await session.supports(.getVendorCodes) {
    do {
        let codes = try await session.readVendorPropertyCodes()
        print("vendor property list: \(codes.count) codes")
    } catch {
        report.problems.append("GetVendorCodes: \(error)")
        print("GetVendorCodes failed: \(error)")
    }
}

let standard = Set(await session.deviceInfo?.properties ?? [])
let codes = await session.advertisedProperties
print("\ndescribing \(codes.count) properties")
for code in codes {
    var entry = Report.Property(code: code.description, source: standard.contains(code) ? "DeviceInfo" : "GetVendorCodes")
    do {
        let descriptor = try await session.describe(code)
        let (form, values) = formSummary(descriptor.form)
        entry.type = descriptor.dataType.description
        entry.writable = descriptor.isWritable
        entry.current = shown(descriptor.current)
        entry.factoryDefault = shown(descriptor.factoryDefault)
        entry.form = form
        entry.values = values
        entry.trailingBytes = descriptor.trailingBytes == 0 ? nil : descriptor.trailingBytes
        if let raw = try? await session.rawValue(of: code) { entry.valueBytes = shownBytes(raw) }
        print(
            "  \(pad(code.description, 8))  \(pad(descriptor.dataType.description, 14))  "
                + "\(descriptor.isWritable ? "rw" : "r ")  \(pad(shown(descriptor.current), 22))  \(form)")
    } catch {
        // No descriptor: the raw value still says something, and costs nothing to read.
        entry.error = "\(error)"
        let raw = try? await session.rawValue(of: code)
        entry.valueBytes = raw.map(shownBytes)
        print("  \(pad(code.description, 8))  \(error)" + (raw.map { "  value bytes \(shownBytes($0))" } ?? ""))
    }
    report.properties.append(entry)
}

do {
    let candidates = try await session.storageIDs()
    print("storage IDs offered: " + candidates.map { String(format: "0x%08X", $0) }.joined(separator: ", "))
    for (id, info) in try await session.cards() {
        report.storage.append(
            .init(
                id: String(format: "0x%08X", id), description: info.storageDescription,
                capacityBytes: info.maxCapacity, freeBytes: info.freeSpaceInBytes))
        let gigabytes = { (bytes: UInt64) in String(format: "%.1f GB", Double(bytes) / 1e9) }
        print("card \(String(format: "0x%08X", id)): \(gigabytes(info.freeSpaceInBytes)) free of \(gigabytes(info.maxCapacity))")
    }
} catch {
    report.problems.append("storage: \(error)")
    print("storage: \(error)")
}

await session.close()
report.steps = recorder.steps
let refused = report.properties.filter { $0.error != nil }.count
print("\ndone: \(report.steps.count) transactions, \(report.properties.count - refused) properties described, \(refused) refused")

if let path = options.jsonPath {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
        try encoder.encode(report).write(to: URL(fileURLWithPath: path))
        print("report written to \(path)")
    } catch {
        print("could not write the report: \(error)")
        exit(1)
    }
}
