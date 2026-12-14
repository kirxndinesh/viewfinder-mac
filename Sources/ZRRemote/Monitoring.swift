import AppKit
import CoreImage
import ImageIO
import Foundation
import Metal
import UniformTypeIdentifiers
import ViewfinderPicture

// Monitoring assists: a LUT, focus peaking, zebras, false color, histogram, waveform, RGB parade
// and vectorscope. The image work is Viewfinder's own picture module (`PictureEffects`,
// `PictureRenderer`, `ScopeTap`; see docs/picture-parity.md); this file only decides what is on
// and runs it off the main thread. Everything here is display only: nothing is sent to the camera
// or recorded.

/// How to read the live picture's codes. Peaking, zebras, false color and the scopes depend on it.
enum MonitorSignal: String, CaseIterable, Codable, Identifiable {
    case auto, rec709, nlog, hlg, log3G10

    var id: Self { self }

    var transfer: PictureTransfer? {
        switch self {
        case .auto: nil
        case .rec709: .rec709
        case .nlog: .nlog
        case .hlg: .hlg
        case .log3G10: .log3G10
        }
    }

    var label: String {
        switch self {
        case .auto: "Auto"
        case .rec709: "Rec.709 (SDR)"
        case .nlog: "N-Log"
        case .hlg: "HLG"
        case .log3G10: "Log3G10 (R3D NE)"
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
    /// Width:height typed in by the operator (`FrameGuideSpec.customRatio`).
    case custom

    var id: Self { self }
    var label: String {
        switch self {
        case .off: "Off"
        case .custom: "Custom"
        default: rawValue
        }
    }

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
        case .custom: nil
        }
    }
}

/// A frame guide's line colour.
enum GuideColour: String, CaseIterable, Codable, Identifiable {
    case white = "White", yellow = "Yellow", cyan = "Cyan", green = "Green", red = "Red", blue = "Blue"
    var id: Self { self }
}

/// One frame guide: its ratio and how it is drawn. Up to three are shown at once.
struct FrameGuideSpec: Codable, Equatable {
    var ratio = FrameGuide.off
    /// Width:height when `ratio` is custom, 0.2…5.
    var customRatio = 2.0
    var colour = GuideColour.white
    /// Line opacity, 0.1…1.
    var opacity = 0.75
    /// How dark the picture is outside the guide: 0 clear, 1 black.
    var shade = 0.5
    /// Where the guide sits within the room it has to move in: −1 left (or top), 0 centred, 1 right
    /// (or bottom). The guide never leaves the picture.
    var offsetX = 0.0
    var offsetY = 0.0

    static let customRange = 0.2...5.0

    /// Width:height, or nil when off.
    var widthToHeight: CGFloat? {
        if ratio == .custom {
            return customRatio.isFinite ? CGFloat(min(max(customRatio, Self.customRange.lowerBound), Self.customRange.upperBound)) : nil
        }
        return ratio.ratio
    }

    init(ratio: FrameGuide = .off, colour: GuideColour = .white, shade: Double = 0.5) {
        self.ratio = ratio
        self.colour = colour
        self.shade = shade
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FrameGuideSpec()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        ratio = value(.ratio, d.ratio)
        customRatio = value(.customRatio, d.customRatio)
        colour = value(.colour, d.colour)
        opacity = value(.opacity, d.opacity)
        shade = value(.shade, d.shade)
        offsetX = value(.offsetX, d.offsetX)
        offsetY = value(.offsetY, d.offsetY)
    }

    /// The guide's rectangle inside `picture`, or nil when off.
    func area(in picture: CGRect) -> CGRect? {
        guard let ratio = widthToHeight, ratio > 0, picture.width > 0, picture.height > 0 else { return nil }
        var size = picture.size
        if picture.width / picture.height > ratio {
            size.width = picture.height * ratio
        } else {
            size.height = picture.width / ratio
        }
        let ox = CGFloat(min(max(offsetX.isFinite ? offsetX : 0, -1), 1))
        let oy = CGFloat(min(max(offsetY.isFinite ? offsetY : 0, -1), 1))
        return CGRect(
            x: picture.minX + (picture.width - size.width) / 2 * (1 + ox),
            y: picture.minY + (picture.height - size.height) / 2 * (1 + oy),
            width: size.width, height: size.height)
    }
}

extension FalseColourScale {
    var menuLabel: String {
        switch self {
        case .ire: "IRE"
        case .stops: "Stops"
        case .sceneStops: "Scene stops"
        case .limits: "Limits"
        }
    }
}

/// Everything the operator picks, saved between launches as one value. Property names are what
/// the saved JSON uses: keep them. Every field decodes on its own with a fallback, so a value
/// saved by an older (or newer) build never resets the others.
struct MonitorOptions: Codable, Equatable {
    /// "" (none), "nlog709", "log3g10709", "look:<name>" or "file:<file name>".
    var lut = ""
    var peaking = false
    var peakingColor = PeakingColour.red
    var peakingSensitivity = PeakingSensitivity.medium
    var zebra = false
    var zebraLevel = 95.0
    var zebraMidtone = false
    var falseColor = false
    var falseColorScale = FalseColourScale.ire
    var histogram = false
    var waveform = false
    var parade = false
    var vectorscope = false
    var signal = MonitorSignal.auto
    var grid = false
    var centerMark = false
    /// Three guide slots; the first is the one older builds saved as `frameGuide`.
    var guides: [FrameGuideSpec] = MonitorOptions.defaultGuides
    var flipHorizontal = false
    var flipVertical = false
    /// Anamorphic de-squeeze factor; 1 is off.
    var desqueeze = 1.0
    var broadcastSafe = false
    var broadcastSafeRule = BroadcastSafeRule.composite120
    /// Burn the scopes into snapshots.
    var snapshotScopes = true

    static let zebraLevels: [Double] = [99, 95, 90, 80, 70]
    static let desqueezeFactors: [Double] = [1, 1.25, 1.33, 1.5, 1.8, 2]
    static let guideCount = 3
    static let defaultGuides = [
        FrameGuideSpec(),
        FrameGuideSpec(colour: .yellow, shade: 0),
        FrameGuideSpec(colour: .cyan, shade: 0),
    ]

    /// The first guide's ratio: the menu bar's Frame Guide.
    var frameGuide: FrameGuide {
        get { guides.first?.ratio ?? .off }
        set {
            if guides.isEmpty { guides = Self.defaultGuides }
            guides[0].ratio = newValue
        }
    }

    var activeGuides: [FrameGuideSpec] { guides.filter { $0.ratio != .off } }

    var scopeCount: Int { [histogram, waveform, parade, vectorscope].filter { $0 }.count }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case lut, peaking, peakingColor, peakingSensitivity, zebra, zebraLevel, zebraMidtone
        case falseColor, falseColorScale, histogram, waveform, parade, vectorscope, signal
        case grid, centerMark, frameGuide, guides, flipHorizontal, flipVertical, desqueeze
        case broadcastSafe, broadcastSafeRule, snapshotScopes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MonitorOptions()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        lut = value(.lut, d.lut)
        peaking = value(.peaking, d.peaking)
        peakingColor = value(.peakingColor, d.peakingColor)
        peakingSensitivity = value(.peakingSensitivity, d.peakingSensitivity)
        zebra = value(.zebra, d.zebra)
        zebraLevel = value(.zebraLevel, d.zebraLevel)
        zebraMidtone = value(.zebraMidtone, d.zebraMidtone)
        falseColor = value(.falseColor, d.falseColor)
        falseColorScale = value(.falseColorScale, d.falseColorScale)
        histogram = value(.histogram, d.histogram)
        waveform = value(.waveform, d.waveform)
        parade = value(.parade, d.parade)
        vectorscope = value(.vectorscope, d.vectorscope)
        signal = value(.signal, d.signal)
        grid = value(.grid, d.grid)
        centerMark = value(.centerMark, d.centerMark)
        var guides = value(.guides, [FrameGuideSpec]())
        if guides.isEmpty {
            // Saved before there were three guides: the one guide becomes the first slot.
            guides = Self.defaultGuides
            guides[0].ratio = value(.frameGuide, FrameGuide.off)
        }
        while guides.count < Self.guideCount { guides.append(Self.defaultGuides[guides.count]) }
        self.guides = Array(guides.prefix(Self.guideCount))
        flipHorizontal = value(.flipHorizontal, d.flipHorizontal)
        flipVertical = value(.flipVertical, d.flipVertical)
        let factor = value(.desqueeze, d.desqueeze)
        desqueeze = factor.isFinite && factor >= 1 && factor <= 4 ? factor : 1
        broadcastSafe = value(.broadcastSafe, d.broadcastSafe)
        broadcastSafeRule = value(.broadcastSafeRule, d.broadcastSafeRule)
        snapshotScopes = value(.snapshotScopes, d.snapshotScopes)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lut, forKey: .lut)
        try c.encode(peaking, forKey: .peaking)
        try c.encode(peakingColor, forKey: .peakingColor)
        try c.encode(peakingSensitivity, forKey: .peakingSensitivity)
        try c.encode(zebra, forKey: .zebra)
        try c.encode(zebraLevel, forKey: .zebraLevel)
        try c.encode(zebraMidtone, forKey: .zebraMidtone)
        try c.encode(falseColor, forKey: .falseColor)
        try c.encode(falseColorScale, forKey: .falseColorScale)
        try c.encode(histogram, forKey: .histogram)
        try c.encode(waveform, forKey: .waveform)
        try c.encode(parade, forKey: .parade)
        try c.encode(vectorscope, forKey: .vectorscope)
        try c.encode(signal, forKey: .signal)
        try c.encode(grid, forKey: .grid)
        try c.encode(centerMark, forKey: .centerMark)
        // Older builds read only this key, and only the named ratios.
        try c.encode(frameGuide == .custom ? FrameGuide.off : frameGuide, forKey: .frameGuide)
        try c.encode(guides, forKey: .guides)
        try c.encode(flipHorizontal, forKey: .flipHorizontal)
        try c.encode(flipVertical, forKey: .flipVertical)
        try c.encode(desqueeze, forKey: .desqueeze)
        try c.encode(broadcastSafe, forKey: .broadcastSafe)
        try c.encode(broadcastSafeRule, forKey: .broadcastSafeRule)
        try c.encode(snapshotScopes, forKey: .snapshotScopes)
    }

    private static let key = "monitorOptions"

    static func load() -> MonitorOptions {
        guard let data = UserDefaults.standard.data(forKey: key) else { return MonitorOptions() }
        return decode(data)
    }

    static func decode(_ data: Data) -> MonitorOptions {
        (try? JSONDecoder().decode(MonitorOptions.self, from: data)) ?? MonitorOptions()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

/// What the scope sampler is asked for on a frame.
struct ScopeRequest {
    var transfer: PictureTransfer
    var clipByte: Int
    /// Waveform or parade needs the sampled points.
    var points: Bool
    var vectorscope: Bool
    /// The source's fixed display transform for the vectorscope (N-Log or Log3G10 to Rec.709),
    /// never the operator's LUT: scopes measure the camera signal.
    var look: LUTCube?
    var interval: TimeInterval
}

/// The settings turned into work, rebuilt only when a setting changes.
struct MonitorPlan {
    /// Nil leaves the picture untouched and on the plain decode path.
    var effects: PictureEffects?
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
    @Published private(set) var cameraTransfer: PictureTransfer?
    /// Imported `.cube` files, by file name.
    @Published private(set) var importedLUTs: [String] = []
    @Published var lutMessage: String?
    /// The camera's own horizon and audio meters, drawn over the picture. Kept apart from
    /// `options` so settings saved before they existed still load.
    @Published var showHorizon = UserDefaults.standard.bool(forKey: "showHorizon") {
        didSet { UserDefaults.standard.set(showHorizon, forKey: "showHorizon") }
    }
    /// The tile pages show a histogram and a waveform of their own, so the scopes are worked out
    /// while a page with them is on screen even when none is drawn over the picture.
    @Published var tileScopes = false {
        didSet { if tileScopes != oldValue { rebuildPlan() } }
    }
    @Published var showAudioMeters = UserDefaults.standard.bool(forKey: "showAudioMeters") {
        didSet { UserDefaults.standard.set(showAudioMeters, forKey: "showAudioMeters") }
    }
    private(set) var plan = MonitorPlan()

    /// Magnify, as a multiple of the picture as it fits the window; 1 is off. Not saved, so a
    /// relaunch never opens zoomed in. The camera's own display zoom is in Camera Tools.
    @Published private(set) var magnify: Double = 1
    /// The camera point magnify centres on (normalised, top left): the focus point.
    @Published private(set) var magnifyCentre = CGPoint(x: 0.5, y: 0.5)
    private var lastMagnify: Double = 2
    static let magnifyLevels: [Double] = [1.5, 2, 3, 4]

    /// The geometry the live picture is drawn with. Everything drawn on it or clicked on it is
    /// mapped through this.
    var geometry: PictureGeometry { plan.effects?.geometry ?? .identity }

    /// Turns magnify on at `level` (or off at 1), centred on `centre` when given.
    func setMagnify(_ level: Double, centre: CGPoint? = nil) {
        let level = level.isFinite ? min(max(level, 1), 8) : 1
        if let centre { magnifyCentre = Self.clampUnit(centre) }
        if level > 1 { lastMagnify = level }
        guard level != magnify || centre != nil else { return }
        magnify = level
        rebuildPlan()
    }

    func toggleMagnify(centre: CGPoint?) {
        setMagnify(magnify > 1 ? 1 : lastMagnify, centre: centre)
    }

    /// Moves the magnified area to a new focus point.
    func moveMagnify(to centre: CGPoint) {
        guard magnify > 1 else { return }
        magnifyCentre = Self.clampUnit(centre)
        rebuildPlan()
    }

    static func clampUnit(_ p: CGPoint) -> CGPoint {
        CGPoint(
            x: p.x.isFinite ? min(max(p.x, 0), 1) : 0.5, y: p.y.isFinite ? min(max(p.y, 0), 1) : 0.5)
    }

    /// The last LUT turned on, so the menu shortcut can turn it back on.
    private var lastLUT: String = UserDefaults.standard.string(forKey: "lastLUT") ?? "nlog709"
    private var packed: (id: String, lut: PackedLUT)?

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

    /// Nikon's N-Log to Rec.709, generated from Nikon's published N-Log specification (never a
    /// bundled Nikon file).
    nonisolated static let nLogDisplayCube = DisplayLook.nLogToRec709.cube(size: 33)
    /// Log3G10 (R3D NE) to Rec.709, generated from the published Log3G10 curve and gamut.
    nonisolated static let log3G10DisplayCube = DisplayLook.log3G10ToRec709.cube(size: 33)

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

    var transfer: PictureTransfer { options.signal.transfer ?? cameraTransfer ?? .rec709 }

    var signalSummary: String {
        options.signal == .auto
            ? "Auto · \(transfer.label)\(cameraTransfer == nil ? " (camera tone not reported)" : "")"
            : options.signal.label
    }

    func setCameraTransfer(_ transfer: PictureTransfer?) {
        guard transfer != cameraTransfer else { return }
        cameraTransfer = transfer
        rebuildPlan()
    }

    // MARK: LUTs

    var lutName: String { Self.name(forLUT: options.lut) }

    static func name(forLUT id: String) -> String {
        if id.isEmpty { return "None" }
        if id == "nlog709" { return "N-Log → Rec.709" }
        if id == "log3g10709" { return "Log3G10 → Rec.709" }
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

    /// Asks for `.cube` files, checks each one (3D, 2…65 points, values in range), keeps a copy in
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
            guard let data = try? Data(contentsOf: url), data.count <= LUTCube.maximumImportBytes,
                LUTCube.validatedImport(data) != nil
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

    private func cube(forLUT id: String) -> LUTCube? {
        if id == "nlog709" { return Self.nLogDisplayCube }
        if id == "log3g10709" { return Self.log3G10DisplayCube }
        if id.hasPrefix("look:") { return CreativeLook(rawValue: String(id.dropFirst(5)))?.cube(size: 33) }
        if id.hasPrefix("file:") {
            let url = Self.lutFolder.appendingPathComponent(String(id.dropFirst(5)))
            guard let data = try? Data(contentsOf: url) else { return nil }
            return LUTCube.validatedImport(data)
        }
        return nil
    }

    /// The LUT as `CIColorCube` wants it: Float32 RGBA, red fastest, 64³ at most.
    private func packedLUT() -> PackedLUT? {
        let id = options.lut
        guard !id.isEmpty else { return nil }
        if let packed, packed.id == id { return packed.lut }
        guard let lut = cube(forLUT: id)?.packed else {
            lutMessage = "\(Self.name(forLUT: id)) couldn't be read. The LUT is off."
            options.lut = ""
            return nil
        }
        packed = (id, lut)
        return lut
    }

    // MARK: Plan

    private func rebuildPlan() {
        let transfer = self.transfer
        var plan = MonitorPlan()

        var fx = PictureEffects()
        fx.transfer = transfer
        fx.clipByte = 255
        fx.lut = packedLUT()
        fx.peaking = options.peaking
        fx.peakingColour = options.peakingColor
        fx.peakingSensitivity = options.peakingSensitivity
        fx.zebra = options.zebra
        fx.zebraHighlight = true
        fx.zebraHighlightIRE = options.zebraLevel
        fx.zebraMidtone = options.zebraMidtone
        fx.falseColour = options.falseColor
        fx.falseColourScale = options.falseColorScale
        fx.broadcastSafe = options.broadcastSafe
        fx.broadcastSafeRule = options.broadcastSafeRule
        fx.geometry = PictureGeometry(
            flipHorizontal: options.flipHorizontal, flipVertical: options.flipVertical,
            desqueeze: options.desqueeze,
            magnify: PictureGeometry.magnifyRect(
                zoom: magnify, centredOn: magnifyCentre, flipHorizontal: options.flipHorizontal,
                flipVertical: options.flipVertical))
        // Nothing on: the picture stays on the plain decode path.
        if fx.isActive { plan.effects = fx }

        if options.scopeCount > 0 || tileScopes {
            plan.scopes = ScopeRequest(
                transfer: transfer, clipByte: 255,
                points: options.waveform || options.parade || tileScopes,
                vectorscope: options.vectorscope,
                look: ScopeTap.vectorscopeLook(for: transfer),
                interval: ScopeTap.sampleInterval(activeScopeCount: max(options.scopeCount, tileScopes ? 2 : 0)))
        }
        self.plan = plan
        // Build false-colour tables before the next frame needs them.
        if let effects = plan.effects { onPlanChange?(effects) }
    }

    /// Called with new effects, so the renderer can prepare what they need off the main thread.
    var onPlanChange: ((PictureEffects) -> Void)?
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
        var effects: PictureEffects?
        var scopes: ScopeRequest?
    }

    struct Output: @unchecked Sendable {
        var sequence: UInt64
        var image: CGImage?
        var scopes: ScopeBundle?
    }

    private let queue = DispatchQueue(label: "zrremote.assists", qos: .userInitiated)
    private let lock = NSLock()
    private var pending: Job?
    private var running = false
    private let deliver: @MainActor (Output) -> Void

    // Touched only on `queue`. Pictures come out tagged sRGB, the colour space the plain decode
    // path shows, so switching an assist on doesn't shift colours; the codes pass through unmanaged.
    private let renderer: PictureRenderer
    private var previousScopes = ScopeBundle.empty

    init(deliver: @escaping @MainActor (Output) -> Void) {
        self.deliver = deliver
        let context =
            MTLCreateSystemDefaultDevice().map { CIContext(mtlDevice: $0, options: PictureRenderer.contextOptions) }
            ?? PictureRenderer.makeContext()
        renderer = PictureRenderer(context: context)
    }

    /// Builds the tables `effects` needs (false colour) in the background, ahead of the next frame.
    func prepare(for effects: PictureEffects) {
        renderer.maps.warm(for: effects)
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
        case .jpeg(let data): source = PictureRenderer.sourceImage(jpeg: data)
        case .image(let image): source = PictureRenderer.sourceImage(image)
        }
        guard let source, source.extent.width >= 1, source.extent.height >= 1 else { return output }

        if let effects = job.effects {
            // The working picture (at most 1920 wide). A de-squeeze widens it, so the size is the
            // returned image's own.
            output.image = renderer.render(source, effects: effects)
        }

        if let request = job.scopes, let tap = renderer.scopeTap(source) {
            // The camera signal (never the LUT) at no more than 200 pixels wide.
            let bundle = ScopeTap.sample(
                tap, transfer: request.transfer, clipByte: request.clipByte,
                includePoints: request.points, includeVectorPoints: request.vectorscope,
                look: request.look, previous: previousScopes)
            previousScopes = bundle
            output.scopes = bundle
        }
        return output
    }
}

// MARK: - Bridge to the controller

extension MonitorSettings {
    /// The tone the camera records in, which Auto reads the picture as.
    func setCameraTone(_ tone: CameraTone?) {
        let transfer: PictureTransfer? =
            switch tone {
            case .sdr?: .rec709
            case .nLog?: .nlog
            case .hlg?: .hlg
            case .log3G10?: .log3G10
            case nil: nil
            }
        setCameraTransfer(transfer)
    }
}

/// The latest scope sample, published apart from the picture so only the scopes redraw.
@MainActor
final class ScopeFeed: ObservableObject {
    @Published var bundle: ScopeBundle?
}

/// Runs the monitoring assists on each live-view frame for the controller.
@MainActor
final class PictureProcessor {
    enum Submission {
        /// No assist changes the picture: here it is, decoded.
        case shown(CGImage)
        /// The assists run off the main thread; the picture arrives through `onImage`.
        case processing
        case unreadable
    }

    let scopes = ScopeFeed()
    /// A processed picture, with the sequence number it was submitted under.
    var onImage: ((UInt64, CGImage) -> Void)?
    private let monitor: MonitorSettings
    private lazy var renderer = AssistRenderer { [weak self] output in self?.receive(output) }
    private var lastScopeSample = Date.distantPast

    init(monitor: MonitorSettings) {
        self.monitor = monitor
        monitor.onPlanChange = { [weak self] effects in self?.renderer.prepare(for: effects) }
        if let effects = monitor.plan.effects { renderer.prepare(for: effects) }
    }

    func submit(jpeg: Data, sequence: UInt64) -> Submission {
        let plan = monitor.plan
        let now = Date()
        var request: ScopeRequest?
        if let wanted = plan.scopes, now.timeIntervalSince(lastScopeSample) >= wanted.interval {
            request = wanted
            lastScopeSample = now
        } else if plan.scopes == nil, scopes.bundle != nil {
            scopes.bundle = nil
            renderer.resetScopes()
        }
        if let effects = plan.effects {
            renderer.submit(.init(sequence: sequence, source: .jpeg(jpeg), effects: effects, scopes: request))
            return .processing
        }
        guard let image = Self.decodeJPEG(jpeg) else { return .unreadable }
        if let request {
            renderer.submit(.init(sequence: sequence, source: .image(image), effects: nil, scopes: request))
        }
        return .shown(image)
    }

    func reset() {
        scopes.bundle = nil
        renderer.resetScopes()
    }

    private func receive(_ output: AssistRenderer.Output) {
        if let image = output.image, monitor.plan.effects != nil {
            onImage?(output.sequence, image)
        }
        if let bundle = output.scopes, monitor.plan.scopes != nil {
            scopes.bundle = bundle
        }
    }

    static func decodeJPEG(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
