import AppKit
import CoreImage
import Foundation
import Metal
import OpenCineApple
import OpenCineMedia
import OpenCineNikon
import UniformTypeIdentifiers

// Monitoring assists, as in OpenZCine: a LUT, focus peaking, zebras, false color, histogram,
// waveform, RGB parade and vectorscope. The image work is OpenCine's own (`MonitorFrameEffects`,
// `MonitorImageCompositor`, `ScopeSampler`); this file only decides what is on and runs it off
// the main thread. Everything here is display only: nothing is sent to the camera or recorded.

/// How to read the live picture's codes. Peaking, zebras, false color and the scopes depend on it.
enum MonitorSignal: String, CaseIterable, Codable, Identifiable {
    case auto, rec709, nlog, hlg

    var id: Self { self }

    var transfer: MonitorTransfer? {
        switch self {
        case .auto: nil
        case .rec709: .rec709
        case .nlog: .nlog
        case .hlg: .hdr
        }
    }

    var label: String {
        switch self {
        case .auto: "Auto"
        case .rec709: "Rec.709 (SDR)"
        case .nlog: "N-Log"
        case .hlg: "HLG"
        }
    }
}

/// A framing guide drawn over the picture, by width:height.
enum FrameGuide: String, CaseIterable, Codable, Identifiable {
    case off
    case scope = "2.39:1"
    case flat = "1.85:1"
    case widescreen = "16:9"
    case academy = "4:3"
    case square = "1:1"
    case portrait = "4:5"
    case vertical = "9:16"

    var id: Self { self }
    var label: String { self == .off ? "Off" : rawValue }

    var ratio: CGFloat? {
        switch self {
        case .off: nil
        case .scope: 2.39
        case .flat: 1.85
        case .widescreen: 16.0 / 9.0
        case .academy: 4.0 / 3.0
        case .square: 1
        case .portrait: 4.0 / 5.0
        case .vertical: 9.0 / 16.0
        }
    }
}

extension MonitorFalseColorSelection {
    var menuLabel: String {
        switch self {
        case .ire: "IRE"
        case .stops: "Stops"
        case .sceneStops: "Scene stops"
        case .limits: "Limits"
        }
    }
}

/// Everything the operator picks, saved between launches as one value.
struct MonitorOptions: Codable, Equatable {
    /// "" (none), "nlog709", "look:<name>" or "file:<file name>".
    var lut = ""
    var peaking = false
    var peakingColor = MonitorPeakingColor.red
    var peakingSensitivity = MonitorPeakingSense.medium
    var zebra = false
    var zebraLevel = 95.0
    var zebraMidtone = false
    var falseColor = false
    var falseColorScale = MonitorFalseColorSelection.ire
    var histogram = false
    var waveform = false
    var parade = false
    var vectorscope = false
    var signal = MonitorSignal.auto
    var grid = false
    var centerMark = false
    var frameGuide = FrameGuide.off

    static let zebraLevels: [Double] = [99, 95, 90, 80, 70]

    var scopeCount: Int { [histogram, waveform, parade, vectorscope].filter { $0 }.count }

    private static let key = "monitorOptions"

    static func load() -> MonitorOptions {
        guard let data = UserDefaults.standard.data(forKey: key),
            let options = try? JSONDecoder().decode(MonitorOptions.self, from: data)
        else { return MonitorOptions() }
        return options
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

/// What the scope sampler is asked for on a frame.
struct ScopeRequest {
    var transfer: MonitorTransfer
    var clipByte: Int
    /// Waveform or parade needs the sampled points.
    var points: Bool
    var vectorscope: Bool
    /// The source's fixed display transform for the vectorscope (N-Log to Rec.709), never the
    /// operator's LUT: scopes measure the camera signal.
    var look: CubeLUT?
    var interval: TimeInterval
}

/// The settings turned into work, rebuilt only when a setting changes.
struct MonitorPlan {
    /// Nil leaves the picture untouched and on the plain decode path.
    var effects: MonitorFrameEffects?
    var scopes: ScopeRequest?
}

@MainActor
final class MonitorSettings: ObservableObject {
    @Published var options = MonitorOptions.load() {
        didSet {
            guard options != oldValue else { return }
            options.save()
            rebuildPlan()
        }
    }
    /// What the camera says it records in (its movie tone), for Signal Auto. Nil while unknown.
    @Published private(set) var cameraTransfer: MonitorTransfer?
    /// Imported `.cube` files, by file name.
    @Published private(set) var importedLUTs: [String] = []
    @Published var lutMessage: String?
    private(set) var plan = MonitorPlan()

    /// The last LUT turned on, so the menu shortcut can turn it back on.
    private var lastLUT: String = UserDefaults.standard.string(forKey: "lastLUT") ?? "nlog709"
    private var packed: (id: String, dimension: Int, rgba: Data)?

    static let lutFolder: URL = {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let folder = base.appendingPathComponent("\(AppInfo.name)/LUTs", isDirectory: true)
        // Before the rename the folder was "ZR Remote/LUTs". Move it once, so imported LUTs stay.
        let previous = base.appendingPathComponent("ZR Remote/LUTs", isDirectory: true)
        let files = FileManager.default
        if !files.fileExists(atPath: folder.path), files.fileExists(atPath: previous.path) {
            try? files.createDirectory(
                at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? files.moveItem(at: previous, to: folder)
        }
        return folder
    }()

    /// Nikon's N-Log to Rec.709, generated from Nikon's published N-Log specification by OpenCine.
    nonisolated static let nLogDisplayCube = CubeLUT(
        size: 33, rgb: NikonMonitorColorProfile.nLogRec709.rgb(size: 33))

    init() {
        refreshImportedLUTs()
        rebuildPlan()
        // Files dropped into the LUT folder (Show LUT Folder) appear when the app comes back.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshImportedLUTs() }
        }
    }

    var transfer: MonitorTransfer { options.signal.transfer ?? cameraTransfer ?? .rec709 }

    var signalSummary: String {
        options.signal == .auto
            ? "Auto · \(transfer.label)\(cameraTransfer == nil ? " (camera tone not reported)" : "")"
            : options.signal.label
    }

    func setCameraTransfer(_ transfer: MonitorTransfer?) {
        guard transfer != cameraTransfer else { return }
        cameraTransfer = transfer
        rebuildPlan()
    }

    // MARK: LUTs

    var lutName: String { Self.name(forLUT: options.lut) }

    static func name(forLUT id: String) -> String {
        if id.isEmpty { return "None" }
        if id == "nlog709" { return "N-Log → Rec.709" }
        if id.hasPrefix("look:") { return String(id.dropFirst(5)) }
        if id.hasPrefix("file:") { return (String(id.dropFirst(5)) as NSString).deletingPathExtension }
        return id
    }

    func selectLUT(_ id: String) {
        lutMessage = nil
        options.lut = id
        if !id.isEmpty {
            lastLUT = id
            UserDefaults.standard.set(id, forKey: "lastLUT")
        }
    }

    /// Turns the LUT off, or back on to the last one used.
    func toggleLUT() {
        selectLUT(options.lut.isEmpty ? lastLUT : "")
    }

    func refreshImportedLUTs() {
        let files =
            (try? FileManager.default.contentsOfDirectory(atPath: Self.lutFolder.path)) ?? []
        importedLUTs =
            files
            .filter { $0.lowercased().hasSuffix(".cube") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Asks for `.cube` files, checks each one the way OpenCine's importer does, keeps a copy in
    /// the LUT folder and turns on the last good one.
    func importLUTs() {
        let panel = NSOpenPanel()
        panel.title = "Load LUT"
        panel.message = "Choose 3D LUTs in .cube format, such as Nikon's N-Log LUTs."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        guard panel.runModal() == .OK else { return }
        var rejected: [String] = []
        var lastGood: String?
        for url in panel.urls {
            guard let data = try? Data(contentsOf: url), data.count <= CubeLUT.maximumImportBytes,
                CubeLUT.validatedImport([UInt8](data)) != nil
            else {
                rejected.append(url.lastPathComponent)
                continue
            }
            do {
                try FileManager.default.createDirectory(
                    at: Self.lutFolder, withIntermediateDirectories: true)
                let destination = Self.lutFolder.appendingPathComponent(url.lastPathComponent)
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try data.write(to: destination, options: .atomic)
                lastGood = url.lastPathComponent
            } catch {
                rejected.append(url.lastPathComponent)
            }
        }
        refreshImportedLUTs()
        if let lastGood {
            packed = nil  // a file of the same name may have been replaced
            selectLUT("file:" + lastGood)
            rebuildPlan()
        }
        if !rejected.isEmpty {
            lutMessage =
                "Couldn't load \(rejected.joined(separator: ", ")). Only 3D .cube LUTs up to 16 MB work."
        }
    }

    /// Moves the selected imported LUT to the Trash and turns the LUT off.
    func removeSelectedLUT() {
        guard options.lut.hasPrefix("file:") else { return }
        let url = Self.lutFolder.appendingPathComponent(String(options.lut.dropFirst(5)))
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        if lastLUT == options.lut { lastLUT = "nlog709" }
        selectLUT("")
        refreshImportedLUTs()
    }

    func revealLUTFolder() {
        try? FileManager.default.createDirectory(at: Self.lutFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([Self.lutFolder])
    }

    private func cube(forLUT id: String) -> CubeLUT? {
        if id == "nlog709" { return Self.nLogDisplayCube }
        if id.hasPrefix("look:") { return BuiltInLook(rawValue: String(id.dropFirst(5)))?.cube(size: 33) }
        if id.hasPrefix("file:") {
            let url = Self.lutFolder.appendingPathComponent(String(id.dropFirst(5)))
            guard let data = try? Data(contentsOf: url) else { return nil }
            return CubeLUT.validatedImport([UInt8](data))
        }
        return nil
    }

    /// The LUT as `CIColorCube` wants it: Float32 RGBA, red fastest, 64³ at most. Packed the same
    /// way OpenCine packs its own cubes.
    private func packedLUT() -> (dimension: Int, rgba: Data)? {
        let id = options.lut
        guard !id.isEmpty else { return nil }
        if let packed, packed.id == id { return (packed.dimension, packed.rgba) }
        guard let cube = cube(forLUT: id)?.colorCube else {
            lutMessage = "\(Self.name(forLUT: id)) couldn't be read. The LUT is off."
            options.lut = ""
            return nil
        }
        let rgba = cube.rgbaComponents.withUnsafeBytes { Data($0) }
        guard rgba.count == cube.size * cube.size * cube.size * 16 else { return nil }
        packed = (id, cube.size, rgba)
        return (cube.size, rgba)
    }

    // MARK: Plan

    private func rebuildPlan() {
        let transfer = self.transfer
        var plan = MonitorPlan()

        let lut = packedLUT()
        if lut != nil || options.peaking || options.zebra || options.falseColor {
            var fx = MonitorFrameEffects()
            fx.transfer = transfer
            fx.clipByte = 255
            if let lut {
                fx.lutDimension = lut.dimension
                fx.lutRGBA = lut.rgba
            }
            fx.peaking = options.peaking
            fx.peakingColor = options.peakingColor
            fx.peakingSensitivity = options.peakingSensitivity
            fx.zebra = options.zebra
            fx.zebraHighlight = true
            fx.zebraHighlightIRE = options.zebraLevel
            fx.zebraMidtone = options.zebraMidtone
            fx.falseColor = options.falseColor
            fx.falseColorScale = options.falseColorScale
            plan.effects = fx
        }

        if options.scopeCount > 0 {
            plan.scopes = ScopeRequest(
                transfer: transfer, clipByte: 255,
                points: options.waveform || options.parade,
                vectorscope: options.vectorscope,
                look: transfer == .nlog ? Self.nLogDisplayCube : nil,
                interval: ScopeSampler.sampleInterval(activeScopeCount: options.scopeCount))
        }
        self.plan = plan
    }
}

// MARK: - Renderer

/// Runs the assists for live frames on its own queue. Only the newest frame waits: if frames
/// arrive faster than they render, older ones are dropped rather than queued.
final class AssistRenderer: @unchecked Sendable {
    enum Source {
        /// The camera's JPEG, decoded here (the picture needs processing).
        case jpeg(Data)
        /// A frame already decoded for display (only the scopes need it).
        case image(CGImage)
    }

    struct Job {
        var sequence: UInt64
        var source: Source
        var effects: MonitorFrameEffects?
        var scopes: ScopeRequest?
    }

    struct Output: @unchecked Sendable {
        var sequence: UInt64
        var image: CGImage?
        var scopes: ScopeAssistBundle?
    }

    /// Wider pictures are scaled down to this before the assists run.
    static let maxWorkingWidth: CGFloat = 1920

    private let queue = DispatchQueue(label: "zrremote.assists", qos: .userInitiated)
    private let lock = NSLock()
    private var pending: Job?
    private var running = false
    private let deliver: @MainActor (Output) -> Void

    // Touched only on `queue`.
    private let context: CIContext
    private let mapper = MonitorFalseColorMapper(lookCurves: NikonMonitorColorProfile.rec709LookCurves)
    private var previousScopes = ScopeAssistBundle.empty
    /// The colour space the plain decode path shows (the JPEG's own), so switching an assist on
    /// doesn't shift colours. The codes themselves pass through unmanaged.
    private let outputSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    init(deliver: @escaping @MainActor (Output) -> Void) {
        self.deliver = deliver
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: MonitorWorkingSpace.contextOptions)
        } else {
            context = CIContext(options: MonitorWorkingSpace.contextOptions)
        }
    }

    func submit(_ job: Job) {
        lock.lock()
        if running {
            var job = job
            // A scope sample that was due rides on the frame that replaces it.
            if job.scopes == nil, let carried = pending?.scopes { job.scopes = carried }
            pending = job
            lock.unlock()
            return
        }
        running = true
        lock.unlock()
        queue.async { self.run(job) }
    }

    /// Forgets the scope history, so a new trace doesn't blend with an old one.
    func resetScopes() {
        queue.async { self.previousScopes = .empty }
    }

    private func run(_ job: Job) {
        let output = autoreleasepool { process(job) }
        let deliver = self.deliver
        DispatchQueue.main.async { MainActor.assumeIsolated { deliver(output) } }
        lock.lock()
        if let next = pending {
            pending = nil
            lock.unlock()
            queue.async { self.run(next) }
        } else {
            running = false
            lock.unlock()
        }
    }

    private func process(_ job: Job) -> Output {
        var output = Output(sequence: job.sequence)
        let source: CIImage?
        switch job.source {
        case .jpeg(let data):
            source = CIImage(data: data, options: MonitorWorkingSpace.imageOptions)
        case .image(let image):
            source = CIImage(cgImage: image, options: MonitorWorkingSpace.imageOptions)
        }
        guard let source, source.extent.width >= 1, source.extent.height >= 1 else { return output }
        let extent = source.extent

        if let fx = job.effects {
            // Resolved per frame: false color's tables are built in the background on first use.
            let effects = fx.nativeImageEffects(using: mapper)
            let width = min(extent.width, Self.maxWorkingWidth)
            let scale = width / extent.width
            let product = MonitorImageCompositor.applyProduct(
                to: source, effects: effects, display: nil, workingWidth: width)
            // Peaking and zebra kernels can grow the extent, so cut back to the picture.
            let bounds = CGRect(
                x: extent.minX * scale, y: extent.minY * scale,
                width: (extent.width * scale).rounded(.down),
                height: (extent.height * scale).rounded(.down))
            output.image = context.createCGImage(
                product.image.cropped(to: bounds), from: bounds, format: .RGBA8,
                colorSpace: outputSpace)
        }

        if let request = job.scopes {
            output.scopes = sampleScopes(source, request)
        }
        return output
    }

    /// The camera signal (never the LUT) at no more than 200 pixels wide, as BGRA, which is what
    /// `ScopeSampler` reads.
    private func sampleScopes(_ source: CIImage, _ request: ScopeRequest) -> ScopeAssistBundle {
        let extent = source.extent
        let width = max(1, min(ScopeSampler.maxWidth, Int(extent.width)))
        let height = max(1, Int((Double(width) * extent.height / extent.width).rounded()))
        let tap =
            source
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(
                by: CGAffineTransform(
                    scaleX: CGFloat(width) / extent.width, y: CGFloat(height) / extent.height))
        let rowBytes = width * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * height)
        bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(
                tap, toBitmap: base, rowBytes: rowBytes,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .BGRA8, colorSpace: nil)
        }
        let bundle = ScopeSampler.sample(
            bytes: bytes, width: width, height: height, bytesPerRow: rowBytes,
            transfer: request.transfer, clipByte: request.clipByte,
            includePoints: request.points, includeVectorPoints: request.vectorscope,
            look: request.look, previous: previousScopes)
        previousScopes = bundle
        return bundle
    }
}
