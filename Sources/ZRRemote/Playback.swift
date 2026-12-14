import AVFoundation
import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers
import ViewfinderPicture

// MARK: - Model

/// Plays a clip on this Mac through the same picture pipeline as live view, so the monitor's LUT,
/// assists, flip and de-squeeze apply to playback too.
///
/// Colour: frames come out of AVFoundation as BGRA with no colour management (the YCbCr matrix is
/// applied, the codes are not converted), the same treatment the camera's live JPEG gets, so a LUT
/// sees the codes the camera wrote.
@MainActor
final class PlaybackModel: ObservableObject {
    @Published private(set) var image: CGImage?
    @Published private(set) var rate: Float = 0
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var frameRate: Double = 24
    @Published private(set) var canReverse = false
    @Published private(set) var failure: String?
    @Published var monitorLook = true { didSet { redraw() } }
    @Published var flipHorizontal = false { didSet { redraw() } }
    @Published var flipVertical = false { didSet { redraw() } }
    @Published var desqueeze: Double = 1 { didSet { redraw() } }
    @Published var savedFrame: URL?

    let url: URL
    let player: AVPlayer
    private let output: AVPlayerItemVideoOutput
    private let monitor: MonitorSettings
    private let render = PlaybackRenderer()
    private var timer: Timer?
    private var lastSource: CIImage?
    private var statusWatch: NSKeyValueObservation?

    init(url: URL, monitor: MonitorSettings) {
        self.url = url
        self.monitor = monitor
        let item = AVPlayerItem(url: url)
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        statusWatch = item.observe(\.status) { [weak self] item, _ in
            Task { @MainActor in self?.itemStatusChanged(item) }
        }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Task { await loadDetails(item.asset) }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        player.pause()
    }

    private func loadDetails(_ asset: AVAsset) async {
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite { duration = seconds }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
            let fps = try? await track.load(.nominalFrameRate), fps > 0
        {
            frameRate = Double(fps)
        }
    }

    private func itemStatusChanged(_ item: AVPlayerItem) {
        switch item.status {
        case .readyToPlay:
            canReverse = item.canPlayReverse
            // Show the first frame before anything plays.
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        case .failed:
            failure = "This clip can't be played on this Mac: \(item.error?.localizedDescription ?? "unknown error")."
        default:
            break
        }
    }

    // MARK: Transport

    func play(at speed: Float) {
        if speed < 0, !canReverse {
            failure = "This clip can't play backwards on this Mac. Step back a frame at a time instead."
            return
        }
        if speed > 0, time >= duration - 0.01 { player.seek(to: .zero) }
        player.rate = speed
        rate = speed
    }

    func togglePlay() { rate == 0 ? play(at: 1) : pause() }

    func pause() {
        player.pause()
        rate = 0
    }

    func step(_ frames: Int) {
        pause()
        player.currentItem?.step(byCount: frames)
    }

    func seek(to seconds: Double) {
        let target = CMTime(seconds: max(0, min(duration, seconds)), preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// The frame as shown, with the look applied, saved as PNG next to the clip.
    func grabFrame() {
        guard let image else { return }
        let stem = url.deletingPathExtension().lastPathComponent
        let name = "\(stem) \(Self.timecode(time, fps: frameRate).replacingOccurrences(of: ":", with: "-")).png"
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        guard let destination = CGImageDestinationCreateWithURL(target as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, nil)
        if CGImageDestinationFinalize(destination) { savedFrame = target }
    }

    // MARK: Frames

    private func tick() {
        let current = player.currentTime().seconds
        if current.isFinite, abs(current - time) > 0.0005 { time = current }
        if player.rate != rate { rate = player.rate }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
            let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
        else { return }
        let source = CIImage(cvPixelBuffer: buffer, options: PictureRenderer.imageOptions)
        lastSource = source
        draw(source)
    }

    private func redraw() {
        if let lastSource { draw(lastSource) }
    }

    var effects: PictureEffects {
        var effects = monitorLook ? (monitor.plan.effects ?? PictureEffects()) : PictureEffects()
        effects.geometry = PictureGeometry(
            flipHorizontal: flipHorizontal, flipVertical: flipVertical, desqueeze: desqueeze)
        return effects
    }

    private func draw(_ source: CIImage) {
        let effects = effects
        render.submit(source, effects: effects) { [weak self] image in
            self?.image = image
        }
    }

    static func timecode(_ seconds: Double, fps: Double) -> String {
        guard seconds.isFinite, fps > 0 else { return "00:00:00:00" }
        let rounded = Int(fps.rounded())
        let frames = Int((seconds * fps).rounded())
        let f = frames % rounded
        let total = frames / rounded
        return String(format: "%02d:%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60, f)
    }
}

/// Renders playback frames off the main thread, dropping frames when it falls behind.
private final class PlaybackRenderer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "viewfinder.playback", qos: .userInitiated)
    private let renderer: PictureRenderer
    private let lock = NSLock()
    private var busy = false
    private var waiting: (CIImage, PictureEffects, @MainActor (CGImage?) -> Void)?

    init() {
        let context =
            MTLCreateSystemDefaultDevice().map { CIContext(mtlDevice: $0, options: PictureRenderer.contextOptions) }
            ?? PictureRenderer.makeContext()
        renderer = PictureRenderer(context: context)
    }

    func submit(_ source: CIImage, effects: PictureEffects, done: @escaping @MainActor (CGImage?) -> Void) {
        lock.lock()
        if busy {
            waiting = (source, effects, done)
            lock.unlock()
            return
        }
        busy = true
        lock.unlock()
        run(source, effects, done)
    }

    private func run(_ source: CIImage, _ effects: PictureEffects, _ done: @escaping @MainActor (CGImage?) -> Void) {
        queue.async { [self] in
            let image = renderer.render(source, effects: effects)
            let box = ImageBox(image)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(box.image) } }
            lock.lock()
            if let next = waiting {
                waiting = nil
                lock.unlock()
                run(next.0, next.1, next.2)
            } else {
                busy = false
                lock.unlock()
            }
        }
    }
}

private final class ImageBox: @unchecked Sendable {
    let image: CGImage?
    init(_ image: CGImage?) { self.image = image }
}

// MARK: - Window

struct PlaybackWindow: View {
    @StateObject private var model: PlaybackModel
    @State private var scrubbing: Double?

    init(url: URL, monitor: MonitorSettings) {
        _model = StateObject(wrappedValue: PlaybackModel(url: url, monitor: monitor))
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Theme.picture
                if let image = model.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .accessibilityLabel("Clip picture")
                } else if let failure = model.failure {
                    Text(failure).font(DS.Typography.bodyMd).foregroundStyle(Theme.inkSecondary).padding()
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Seam()
            transport
            Seam()
            lookBar
        }
        .background(Theme.panel)
        .navigationTitle(model.url.lastPathComponent)
        .onDisappear { model.close() }
    }

    private var transport: some View {
        HStack(spacing: DS.Space.space12) {
            Text(PlaybackModel.timecode(scrubbing ?? model.time, fps: model.frameRate))
                .font(.timecode)
                .foregroundStyle(Theme.ink)
                .frame(minWidth: 120, alignment: .leading)
            Button { model.play(at: -1) } label: { Image(systemName: "backward.fill") }
                .help(model.canReverse ? "Play backwards" : "This clip can't play backwards on this Mac")
                .accessibilityLabel("Play backwards")
            Button { model.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .help("Back one frame (←)")
                .accessibilityLabel("Back one frame")
            Button { model.togglePlay() } label: {
                Image(systemName: model.rate == 0 ? "play.fill" : "pause.fill").frame(width: DS.Space.space20)
            }
            .keyboardShortcut(.space, modifiers: [])
            .help("Play or pause (Space)")
            .accessibilityLabel(model.rate == 0 ? "Play" : "Pause")
            Button { model.step(1) } label: { Image(systemName: "forward.frame.fill") }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .help("Forward one frame (→)")
                .accessibilityLabel("Forward one frame")
            Menu {
                ForEach([0.25, 0.5, 1, 2, 4] as [Float], id: \.self) { speed in
                    Button("\(speed.formatted())×") { model.play(at: speed) }
                }
            } label: {
                Text(model.rate == 0 ? "Speed" : "\(abs(model.rate).formatted())×")
            }
            .fixedSize()
            Slider(
                value: Binding(get: { scrubbing ?? model.time }, set: { scrubbing = $0 }),
                in: 0...max(model.duration, 0.01)
            ) { editing in
                if !editing, let target = scrubbing {
                    model.seek(to: target)
                    scrubbing = nil
                }
            }
            Text(PlaybackModel.timecode(model.duration, fps: model.frameRate))
                .font(DS.Typography.labelSm.monospacedDigit())
                .foregroundStyle(Theme.inkSecondary)
        }
        .controlSize(.small)
        .padding(.horizontal, DS.Space.space12)
        .frame(height: DS.Space.space48)
        .background(Theme.strip)
    }

    private var lookBar: some View {
        HStack(spacing: DS.Space.space16) {
            Toggle("Monitor look", isOn: $model.monitorLook)
                .help("The LUT and assists set for live view")
            Toggle("Flip H", isOn: $model.flipHorizontal)
            Toggle("Flip V", isOn: $model.flipVertical)
            Picker("De-squeeze", selection: $model.desqueeze) {
                ForEach([1, 1.25, 1.33, 1.5, 1.8, 2], id: \.self) { factor in
                    Text(factor == 1 ? "Off" : "\(factor.formatted())×").tag(factor)
                }
            }
            .fixedSize()
            Spacer()
            if let saved = model.savedFrame {
                Button("Show Saved Frame") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
            }
            Button {
                model.grabFrame()
            } label: {
                Label("Grab Frame", systemImage: "camera.viewfinder")
            }
            .disabled(model.image == nil)
            .help("Saves the frame as shown, as PNG, next to the clip")
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .padding(.horizontal, DS.Space.space12)
        .frame(height: DS.Space.space40)
        .background(Theme.strip)
    }
}
