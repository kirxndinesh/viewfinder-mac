// The file format of the OpenCine baselines in `OpenCineBaselines/`.
//
// ViewfinderPicture was checked against OpenCine (revision 80247e711f82520f64fb2d35420eba78ca353268,
// Apache-2.0) as the oracle while OpenCine was vendored. Before OpenCine was removed, its side of
// every parity check was recorded into these files, so the checks still run without it
// (OpenCineBaselineTests.swift). The values are OpenCine's output, not ours. See
// docs/picture-parity.md, "Frozen baselines".
//
// Arrays are stored as base64 of their little-endian bytes, so every value comes back bit for bit.
// Exact checks keep a SHA-256 of those bytes plus a few entries; tolerance checks keep the values.

import CryptoKit
import Foundation

enum Canon {
    static func data(_ values: [Double]) -> Data {
        var data = Data(capacity: values.count * 8)
        for value in values { withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
        return data
    }

    static func data(_ values: [Float]) -> Data {
        var data = Data(capacity: values.count * 4)
        for value in values { withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
        return data
    }

    static func data(_ values: [Int]) -> Data {
        var data = Data(capacity: values.count * 8)
        for value in values { withUnsafeBytes(of: Int64(value).littleEndian) { data.append(contentsOf: $0) } }
        return data
    }

    static func doubles(_ data: Data) -> [Double] {
        stride(from: 0, to: data.count - data.count % 8, by: 8).map { offset in
            var bits: UInt64 = 0
            for i in 0..<8 { bits |= UInt64(data[data.startIndex + offset + i]) << (8 * UInt64(i)) }
            return Double(bitPattern: bits)
        }
    }

    static func floats(_ data: Data) -> [Float] {
        stride(from: 0, to: data.count - data.count % 4, by: 4).map { offset in
            var bits: UInt32 = 0
            for i in 0..<4 { bits |= UInt32(data[data.startIndex + offset + i]) << (8 * UInt32(i)) }
            return Float(bitPattern: bits)
        }
    }

    static func ints(_ data: Data) -> [Int] {
        doubles(data).map { Int(Int64(bitPattern: $0.bitPattern)) }
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// An array stored as base64 of its little-endian bytes.
struct Doubles: Codable, Equatable {
    let values: [Double]
    init(_ values: [Double]) { self.values = values }
    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        values = Canon.doubles(Data(base64Encoded: text) ?? Data())
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Canon.data(values).base64EncodedString())
    }
}

struct Floats: Codable, Equatable {
    let values: [Float]
    init(_ values: [Float]) { self.values = values }
    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        values = Canon.floats(Data(base64Encoded: text) ?? Data())
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Canon.data(values).base64EncodedString())
    }
}

struct Ints: Codable, Equatable {
    let values: [Int]
    init(_ values: [Int]) { self.values = values }
    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        values = Canon.ints(Data(base64Encoded: text) ?? Data())
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Canon.data(values).base64EncodedString())
    }
}

struct Bytes: Codable, Equatable {
    let values: [UInt8]
    init(_ values: [UInt8]) { self.values = values }
    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        values = [UInt8](Data(base64Encoded: text) ?? Data())
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Data(values).base64EncodedString())
    }
}

/// How many values an exact check covered, and the SHA-256 of their bytes.
struct Digest: Codable, Equatable, CustomStringConvertible {
    let count: Int
    let sha256: String
    init(_ values: [Double]) { (count, sha256) = (values.count, Canon.sha256(Canon.data(values))) }
    init(_ values: [Float]) { (count, sha256) = (values.count, Canon.sha256(Canon.data(values))) }
    init(_ values: [Int]) { (count, sha256) = (values.count, Canon.sha256(Canon.data(values))) }
    init(_ values: [UInt8]) { (count, sha256) = (values.count, Canon.sha256(Data(values))) }
    var description: String { "\(count) values, \(sha256.prefix(12))…" }
}

// MARK: - Files

enum Baseline {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // the test target
        .deletingLastPathComponent()  // Tests
        .appendingPathComponent("ViewfinderPictureTests/OpenCineBaselines")

    static let revision = "80247e711f82520f64fb2d35420eba78ca353268"
    static let signalFile = "signal.json"
    static let lutFile = "luts.json"
    static let pictureFile = "picture.json"

    static func load<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: directory.appendingPathComponent(name)))
    }

    static func save<T: Encodable>(_ value: T, as name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: directory.appendingPathComponent(name))
    }

    /// The clip bytes the level and zebra checks walk.
    static let clipBytes = [255, 250, 248, 240, 235, 220]
    /// Codes 0…1 in thousandths, every fifth, for the level checks.
    static let levelSteps = Array(stride(from: 0, through: 1000, by: 5))
    static let zebraHighlights: [Double] = [50, 70, 80, 90, 95, 99, 100, 101, 103, 105.5, 200]
    static let zebraMidtones: [Double] = [20, 40, 55, 70]
    static let outOfRange: [Double] = [-1, -0.01, 1.01, 2, 1e9, .infinity, -.infinity, .nan]
}

// MARK: - Records

struct SignalBaseline: Codable {
    struct Transfer: Codable {
        var transfer: String
        var label: String
        var peakLinear: Double
        var middleGrayEncoded: Double
        var middleGrayPaperIRE: Double
        var lumaWeights: Doubles
        /// At codes i / 1000 for i in 0…1000.
        var decode: Doubles
        var stopsEncoded: Doubles
        /// At linear 0, then peakLinear × 1.25 × 10^(−6 + 6i/1000) for i in 1…1000.
        var encode: Doubles
        var stopsLinear: Doubles
        /// At `Baseline.outOfRange`.
        var outOfRangeDecode: Doubles
        var outOfRangeEncode: Doubles
    }

    struct ToneMap: Codable {
        var sceneWhite: Double
        var whitePoint: Double
        /// At scene linear white × i / 1000 for i in 0…1000.
        var displayCodes: Doubles
    }

    struct Levels: Codable {
        var transfer: String
        var clipByte: Int
        var table: Floats
        var middleGrayIRE: Double
        /// `remapHistogram` of bins (i × 7919) % 101 for i in 0..<256.
        var remap: Ints
        /// black, mid, clip, midLevel.
        var anchors: Doubles
        /// At `Baseline.levelSteps`: the code i / 1000, and the monitor percent i / 10.
        var plotLevel: Doubles
        var monitorPercent: Doubles
        var ire: Doubles
        var codeForPercent: Doubles
    }

    struct Zebra: Codable {
        var transfer: String
        /// Clip byte, then highlight, then midtone, in `Baseline` order. NaN where `present` says nil.
        var highlight: Doubles
        var midtoneLower: Doubles
        var midtoneUpper: Doubles
        /// Bit 0 highlight, bit 1 midtone lower, bit 2 midtone upper.
        var present: Ints
        /// Per clip byte: both off gives no thresholds.
        var offIsNil: [Bool]
    }

    struct PeakingColour: Codable {
        var rawValue: String
        var json: String
        var rgb: Doubles
    }

    struct PeakingSensitivity: Codable {
        var rawValue: String
        var json: String
        var ratioThreshold: Double
        var noiseGate: Double
    }

    struct FalseColourScale: Codable {
        var rawValue: String
        var json: String
        var usesSceneStops: Bool
    }

    struct Peaking: Codable {
        var reblurRadius: Double
        var ratioCeiling: Double
        var ratioScale: Double
        var antialiasWidth: Double
        var underRampOffset: Double
        var underColour: Doubles
        var gateRampFloor: Double
        var edgeInset: Double
        var maskClosingRadius: Double
        var displayReferredGradientScale: Double
        /// Per transfer, in `PictureTransfer.allCases` order: OpenCine's `gateScale(for:)`.
        var gateScale: Doubles
        /// And the app's rule: Rec.709 and HLG scale the gate, the logs don't.
        var appGateScale: Doubles
    }

    var transfers: [Transfer] = []
    var toneMaps: [ToneMap] = []
    var levels: [Levels] = []
    var clipShelfBytes = Ints([])
    var clipShelfCodes = 0
    var zebra: [Zebra] = []
    var midtoneHalfWidthIRE = 0.0
    /// 1000 colours: i & 0xFF, (i >> 8) & 0xFF, i >> 16 for i in sampleIndices(1000, below: 1 << 24).
    var chromaFromBytes: Doubles = Doubles([])
    var chromaFromUnit: Doubles = Doubles([])
    /// Seconds between scope samples for 0…6 active scopes.
    var sampleIntervals = Doubles([])
    var scopeMaxWidth = 0
    var scopePointStride = 0
    var scopeDenseThreshold = 0
    var peakingColours: [PeakingColour] = []
    var peakingSensitivities: [PeakingSensitivity] = []
    var falseColourScales: [FalseColourScale] = []
    var creativeLooks: [String] = []
    /// Our raw value → OpenCine's, for every transfer but HLG (OpenCine "hdr", a documented rename).
    var transferRawValues: [String: String] = [:]
    var zebraHighlightPaint = Doubles([])
    var zebraMidtonePaint = Doubles([])
    var peaking: Peaking? = nil
}

struct LUTBaseline: Codable {
    struct Generated: Codable {
        var look: String
        var size: Int
        var rgb: Digest
        /// The entries at sampleIndices(64, below: count).
        var sample: Floats
    }

    struct Mapped: Codable {
        var look: String
        /// red, green, blue at the 1000 off-lattice points of the parity test.
        var values: Digest
        var first: Floats
    }

    struct Creative: Codable {
        var look: String
        var size: Int
        var cubeSize: Int
        var rgb: Digest
    }

    struct Parsed: Codable {
        var name: String
        var accepted: Bool
        var size: Int?
        var rgb: Digest?
        var colorCubeSize: Int?
        var colorCubeRGBA: Digest?
        var mapped: Digest?
    }

    struct ParseError: Codable {
        var name: String
        var error: String
    }

    var generated: [Generated] = []
    var mapped: [Mapped] = []
    var creative: [Creative] = []
    var parsed: [Parsed] = []
    var errors: [ParseError] = []
}

struct PictureBaseline: Codable {
    struct FalseColour: Codable {
        var scale: String
        var transfer: String
        var clipByte: Int
        var paintSize: Int
        var weightSize: Int
        /// The packed RGBA cubes Core Image is given.
        var paint: Digest
        var weight: Digest
        /// Whether ours matched these bit for bit when recorded.
        var packedMatched: Bool
        /// Lattice indices: sampleIndices(256, below: n³) and the grey diagonal.
        var indices: Ints
        var paintRGBA: Floats
        var weightRGBA: Floats
        var paintRGB: Floats
        var weightR: Floats
    }

    struct Tap: Codable {
        var width: Int
        var height: Int
        /// BGRA of OpenCine's tap at sampleIndices(512, below: width × height).
        var sample: Bytes
    }

    struct Look: Codable {
        var transfer: String
        var rgb: Digest?
    }

    struct Tick: Codable {
        var revision: Int
        var clipByte: Int
        var histograms: Digest
        var points: Digest
        var vectorscopePoints: Digest
        var curves: Digest
        var pointCount: Int
        var vectorscopePointCount: Int
    }

    struct Sampling: Codable {
        var transfer: String
        var clipByte: Int
        var ticks: [Tick]
    }

    struct Render: Codable {
        var graph: String
        var frame: Int
        var width: Int
        var height: Int
        /// "applyProduct", or for peaking graphs OpenCine's filter chain.
        var oracle: String
        /// RGB at sampleIndices(2048, below: width × height).
        var sample: Bytes
        /// Peaking graphs: up to 512 pixels the strokes changed, and their RGB.
        var strokes: Ints
        var strokeRGB: Bytes
    }

    var frameCount = 0
    var falseColour: [FalseColour] = []
    var taps: [Tap] = []
    /// Our taps, the input both samplers were given. A same-machine golden: Core Image decodes and
    /// scales the frames, and another Mac may round differently.
    var tapInputs: [Digest] = []
    var looks: [Look] = []
    var sampling: [Sampling] = []
    var renders: [Render] = []
}
