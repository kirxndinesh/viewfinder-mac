import Foundation

// `.cube` 3D LUTs: parse, the import trust gate, resampling for Core Image and packing. Adapted
// from OpenCine's `CubeLUT.swift` and `CubeLUT+Import.swift` (Apache-2.0) at revision
// 80247e711f82520f64fb2d35420eba78ca353268. See docs/picture-parity.md §5.

/// A 3D LUT. `rgb` holds `size³` RGB triplets, red fastest: `index = (r + g·size + b·size²) · 3`.
public struct LUTCube: Equatable, Sendable {
    /// 2 is the minimum for trilinear interpolation; 65 is Resolve's default.
    public static let supportedSizes = 2...65
    /// `CIColorCube` takes at most this many points per side. Larger cubes are resampled.
    public static let colorCubeMaxSize = 64
    /// Largest `.cube` file an import reads.
    public static let maximumImportBytes = 16 * 1024 * 1024
    /// Float exports write points like `1.000001`, so the import gate is a little wider than 0…1.
    public static let importableSampleRange: ClosedRange<Float> = -0.05...1.05

    public let size: Int
    public let rgb: [Float]

    public init(size: Int, rgb: [Float]) {
        self.size = size
        self.rgb = rgb
    }
}

public enum LUTCubeError: Error, Equatable, Sendable {
    case missingSize
    case unsupportedSize(Int)
    case unsupportedDomain
    case sampleCountMismatch(expected: Int, found: Int)
}

extension LUTCube {
    /// Parses a 3D `.cube`. Lines split on any newline, so CRLF files read.
    public static func parse(_ text: String) throws(LUTCubeError) -> LUTCube {
        var size: Int?
        var values: [Float] = []

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.hasPrefix("LUT_3D_SIZE") {
                let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                if fields.count >= 2, let parsed = Int(fields[1]) {
                    guard supportedSizes.contains(parsed) else { throw .unsupportedSize(parsed) }
                    size = parsed
                }
                continue
            }

            if line.hasPrefix("DOMAIN_MIN") || line.hasPrefix("DOMAIN_MAX") {
                let expected: Float = line.hasPrefix("DOMAIN_MIN") ? 0 : 1
                let components = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                    .dropFirst().compactMap { Float($0) }
                guard components.count >= 3, components.prefix(3).allSatisfy({ $0 == expected })
                else { throw .unsupportedDomain }
                continue
            }

            guard let first = line.first, startsSample(first) else { continue }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 3,
                let r = Float(fields[0]), let g = Float(fields[1]), let b = Float(fields[2])
            else { continue }
            values.append(r)
            values.append(g)
            values.append(b)
        }

        guard let size else { throw .missingSize }
        let expected = size * size * size * 3
        guard values.count == expected else {
            throw .sampleCountMismatch(expected: expected, found: values.count)
        }
        return LUTCube(size: size, rgb: values)
    }

    /// A `.cube` arriving from outside: at most ``maximumImportBytes``, strict UTF-8, a single
    /// `LUT_3D_SIZE`, every sample finite inside ``importableSampleRange``, then ``parse(_:)``.
    /// Nil means the bytes must not be stored or used.
    public static func validatedImport(_ bytes: [UInt8]) -> LUTCube? {
        guard bytes.count <= maximumImportBytes, let text = String(bytes: bytes, encoding: .utf8),
            hasStrictImportBody(text)
        else { return nil }
        return try? parse(text)
    }

    public static func validatedImport(_ data: Data) -> LUTCube? {
        guard data.count <= maximumImportBytes else { return nil }
        return validatedImport([UInt8](data))
    }

    private static func startsSample(_ character: Character) -> Bool {
        ("0"..."9").contains(character) || character == "+" || character == "-" || character == "."
    }

    private static func hasStrictImportBody(_ text: String) -> Bool {
        var foundSize = false
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("LUT_3D_SIZE") {
                guard !foundSize else { return false }
                foundSize = true
                continue
            }
            guard let first = line.first, startsSample(first) else { continue }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 3, let red = Float(fields[0]), let green = Float(fields[1]),
                let blue = Float(fields[2])
            else { continue }
            guard [red, green, blue].allSatisfy({ $0.isFinite && importableSampleRange.contains($0) })
            else { return false }
        }
        return true
    }
}

extension LUTCube {
    /// The cube Core Image can load: itself up to 64³, otherwise resampled to 64³.
    public var colorCube: LUTCube {
        size <= Self.colorCubeMaxSize ? self : resampled(to: Self.colorCubeMaxSize)
    }

    /// Trilinear resample onto an `n³` lattice, through ``map(red:green:blue:)``.
    public func resampled(to target: Int) -> LUTCube {
        let n = max(2, target)
        if n == size { return self }
        let denominator = Float(n - 1)
        var out = [Float]()
        out.reserveCapacity(n * n * n * 3)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let mapped = map(
                        red: Float(r) / denominator, green: Float(g) / denominator,
                        blue: Float(b) / denominator)
                    out.append(mapped.red)
                    out.append(mapped.green)
                    out.append(mapped.blue)
                }
            }
        }
        return LUTCube(size: n, rgb: out)
    }

    /// Float RGBA (`size³ × 4`, red fastest, alpha 1) as `CIColorCube` reads it. Samples are not
    /// clamped; Core Image's 8-bit working format clamps the output.
    public var rgbaComponents: [Float] {
        var out = [Float]()
        out.reserveCapacity(size * size * size * 4)
        var index = 0
        while index + 2 < rgb.count {
            out.append(rgb[index])
            out.append(rgb[index + 1])
            out.append(rgb[index + 2])
            out.append(1)
            index += 3
        }
        return out
    }

    /// Ready for `CIColorCube`: resampled to at most 64³ and packed. Nil for a malformed table.
    public var packed: PackedLUT? {
        let cube = colorCube
        return PackedLUT(
            dimension: cube.size, rgba: cube.rgbaComponents.withUnsafeBytes { Data($0) })
    }

    /// Trilinear lookup in Float. Inputs are clamped to 0…1.
    public func map(red: Float, green: Float, blue: Float) -> (
        red: Float, green: Float, blue: Float
    ) {
        let n = size
        guard n >= 2, rgb.count == n * n * n * 3 else { return (red, green, blue) }
        let scale = Float(n - 1)
        let fr = min(max(red, 0), 1) * scale
        let fg = min(max(green, 0), 1) * scale
        let fb = min(max(blue, 0), 1) * scale
        let r0 = Int(fr)
        let g0 = Int(fg)
        let b0 = Int(fb)
        let r1 = min(r0 + 1, n - 1)
        let g1 = min(g0 + 1, n - 1)
        let b1 = min(b0 + 1, n - 1)
        let tr = fr - Float(r0)
        let tg = fg - Float(g0)
        let tb = fb - Float(b0)

        func lattice(_ r: Int, _ g: Int, _ b: Int, _ channel: Int) -> Float {
            rgb[(r + g * n + b * n * n) * 3 + channel]
        }
        func sample(_ channel: Int) -> Float {
            let c00 = lattice(r0, g0, b0, channel) * (1 - tr) + lattice(r1, g0, b0, channel) * tr
            let c10 = lattice(r0, g1, b0, channel) * (1 - tr) + lattice(r1, g1, b0, channel) * tr
            let c01 = lattice(r0, g0, b1, channel) * (1 - tr) + lattice(r1, g0, b1, channel) * tr
            let c11 = lattice(r0, g1, b1, channel) * (1 - tr) + lattice(r1, g1, b1, channel) * tr
            let c0 = c00 * (1 - tg) + c10 * tg
            let c1 = c01 * (1 - tg) + c11 * tg
            return c0 * (1 - tb) + c1 * tb
        }
        return (sample(0), sample(1), sample(2))
    }
}

/// A cube as `CIColorCube` takes it: `dimension³` Float32 RGBA values, red fastest.
public struct PackedLUT: Equatable, Sendable {
    public let dimension: Int
    public let rgba: Data

    /// Nil unless `rgba` holds exactly `dimension³ × 16` bytes and `dimension` is 2…64.
    public init?(dimension: Int, rgba: Data) {
        guard (2...LUTCube.colorCubeMaxSize).contains(dimension),
            rgba.count == dimension * dimension * dimension * 16
        else { return nil }
        self.dimension = dimension
        self.rgba = rgba
    }
}
