import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import ViewfinderPicture

// Snapshot: the picture exactly as shown (LUT, assists, flips, magnify), with the frame guides,
// a strip of settings and timecode, and optionally the scopes, burned into one PNG. It is composed
// from the frame already on screen, so nothing is rendered a second time.

@MainActor
enum Snapshot {
    static let folderKey = "snapshotFolder"

    static var folder: URL {
        if let path = UserDefaults.standard.string(forKey: folderKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let pictures =
            FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures")
        return pictures.appendingPathComponent("Viewfinder", isDirectory: true)
    }

    /// Saves the current frame and says where in the notice banner.
    static func save(controller: CameraController) {
        guard let image = controller.feed.image, !controller.pictureHidden else {
            controller.notice = "No picture to save yet."
            return
        }
        let monitor = controller.monitor
        let scopes = controller.pictures.scopes
        let withScopes = monitor.options.snapshotScopes && monitor.options.scopeCount > 0 && scopes.bundle != nil
        let card = SnapshotCard(
            image: image, timecode: controller.feed.timecode, lines: settingLines(controller),
            options: monitor.options, magnified: monitor.magnify > 1, withScopes: withScopes
        )
        .environmentObject(monitor)
        .environmentObject(scopes)
        .environment(\.colorScheme, .dark)

        let renderer = ImageRenderer(content: card)
        renderer.scale = 1
        guard let composed = renderer.cgImage else {
            controller.notice = "The snapshot couldn't be composed."
            return
        }
        do {
            let url = try write(composed, timecode: controller.feed.timecode)
            controller.notice = "Snapshot saved: \(url.lastPathComponent), in \(folder.lastPathComponent)."
            lastSaved = url
        } catch {
            controller.notice = "The snapshot couldn't be saved: \(error.localizedDescription)"
        }
    }

    private(set) static var lastSaved: URL?

    static func revealLast() {
        if let lastSaved { NSWorkspace.shared.activateFileViewerSelecting([lastSaved]) }
    }

    /// The settings burned in under the picture.
    static func settingLines(_ c: CameraController) -> [String] {
        var exposure: [String] = []
        exposure.append("ISO \(c.isoLabel)")
        if let shutter = c.shutterLabel { exposure.append(shutter) }
        if let iris = c.readings.fNumber { exposure.append(iris) }
        if let wb = c.whiteBalanceLabel { exposure.append("WB \(wb)") }
        if let focus = c.readings.focusMode { exposure.append(focus) }
        var look: [String] = []
        if !c.formatLabel.isEmpty { look.append(c.formatLabel) }
        look.append("Signal \(c.monitor.signalSummary)")
        if !c.monitor.options.lut.isEmpty { look.append("LUT \(c.monitor.lutName)") }
        return [exposure.joined(separator: "  ·  "), look.joined(separator: "  ·  ")]
    }

    static func write(_ image: CGImage, timecode: String?) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH-mm-ss"
        var name = "Viewfinder \(stamp.string(from: Date()))"
        if let timecode { name += " TC " + timecode.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: ";", with: "-") }
        var url = folder.appendingPathComponent(name + ".png")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(n).png")
            n += 1
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }
}

/// The composed snapshot: picture with guides (and scopes), then the settings strip.
private struct SnapshotCard: View {
    let image: CGImage
    let timecode: String?
    let lines: [String]
    let options: MonitorOptions
    let magnified: Bool
    let withScopes: Bool

    var body: some View {
        let size = CGSize(width: image.width, height: image.height)
        // Overlays are drawn at the size they have on a ~1000-point-wide window, then scaled.
        let scale = max(1, size.width / 1000)
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                if !magnified {
                    GuidesOverlay(rect: CGRect(origin: .zero, size: size), options: options)
                        .frame(width: size.width, height: size.height)
                }
                if withScopes {
                    ScopesOverlay(maxWidth: size.width / scale)
                        .scaleEffect(scale, anchor: .bottomLeading)
                        .frame(width: size.width, height: size.height, alignment: .bottomLeading)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()

            HStack(alignment: .center, spacing: 16 * scale) {
                if let timecode {
                    Text(timecode).font(.system(size: 15 * scale, weight: .medium, design: .monospaced))
                }
                VStack(alignment: .leading, spacing: 2 * scale) {
                    ForEach(lines, id: \.self) { line in
                        Text(line).lineLimit(1)
                    }
                }
                .font(.system(size: 11 * scale, design: .monospaced))
                Spacer(minLength: 0)
                Text(Date.now.formatted(date: .abbreviated, time: .standard))
                    .font(.system(size: 11 * scale, design: .monospaced))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12 * scale)
            .padding(.vertical, 8 * scale)
            .frame(width: size.width, alignment: .leading)
            .background(Color.black)
        }
    }
}
