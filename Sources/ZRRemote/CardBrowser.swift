import AppKit
import SwiftUI
import ViewfinderNikon
import ViewfinderPTP

// MARK: - Model

enum CardFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case clips = "Clips"
    case photos = "Photos"
    case raw = "RAW"
    case rated = "Rated"

    var id: String { rawValue }

    func admits(_ item: NikonCardItem, rating: Int?) -> Bool {
        switch self {
        case .all: true
        case .clips: item.kind.isMovie
        case .photos: item.kind.isStill
        case .raw: item.kind == .rawClip || item.kind == .rawPhoto
        case .rated: (rating ?? 0) > 0
        }
    }
}

struct CardDownload: Equatable {
    var done: UInt64
    var total: UInt64
    var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
}

/// The files on the camera's cards. Every camera call is a short exclusive section, so the
/// picture keeps flowing while the list, thumbnails and downloads come in.
@MainActor
final class CardBrowserModel: ObservableObject {
    @Published private(set) var items: [NikonCardItem] = []
    @Published private(set) var listing = false
    @Published private(set) var listedOnce = false
    @Published var filter: CardFilter = .all {
        didSet { if filter == .rated { readAllRatings() } }
    }
    @Published var selection: Set<String> = [] {
        didSet {
            guard let item = selected else { return }
            readRating(item)
            if item.size == nil { readSize(item) }
        }
    }
    @Published private(set) var thumbnails: [String: NSImage] = [:]
    @Published private(set) var ratings: [String: Int] = [:]
    @Published private(set) var downloads: [String: CardDownload] = [:]
    @Published private(set) var downloaded: [String: URL] = [:]
    @Published private(set) var waiting: [String] = []
    @Published var message: String?
    @Published var downloadFolder: URL {
        didSet { UserDefaults.standard.set(downloadFolder.path, forKey: "cardDownloadFolder") }
    }

    weak var controller: CameraController?
    private var listTask: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private var wantedThumbnails: [NikonCardItem] = []
    private var missingThumbnails: Set<String> = []
    private var downloadTask: Task<Void, Never>?
    private var ratingTask: Task<Void, Never>?

    init() {
        if let path = UserDefaults.standard.string(forKey: "cardDownloadFolder") {
            downloadFolder = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
            downloadFolder = movies.appendingPathComponent(AppInfo.name, isDirectory: true)
        }
    }

    private var camera: NikonCamera? { controller?.camera }

    var visible: [NikonCardItem] {
        items.filter { filter.admits($0, rating: ratings[$0.id]) }
    }

    var selected: NikonCardItem? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return items.first { $0.id == id }
    }

    var selectedItems: [NikonCardItem] { items.filter { selection.contains($0.id) } }

    var isDownloading: Bool { downloadTask != nil }

    func cardLabel(_ storageID: UInt32) -> String {
        let slot = Int(storageID >> 16)
        return (1...2).contains(slot) ? "Card \(slot)" : String(format: "Card 0x%08X", storageID)
    }

    // MARK: Listing

    func load() {
        guard listTask == nil, let camera else { return }
        listing = true
        message = nil
        let sink = CardListSink(self)
        listTask = Task { [weak self] in
            do {
                let all = try await camera.listCards(batch: 6) { batch in await sink.add(batch) }
                guard let self, self.camera === camera else { return }
                self.items = NikonCardIndex.sorted(all)
            } catch {
                guard let self else { return }
                self.message = "The card list didn't finish: \(Self.describe(error))"
            }
            guard let self else { return }
            self.listing = false
            self.listedOnce = true
            self.listTask = nil
            let known = Set(self.items.map(\.id))
            self.selection = self.selection.intersection(known)
        }
    }

    fileprivate func received(_ batch: [NikonCardItem]) {
        var merged = items
        for item in batch where !merged.contains(where: { $0.id == item.id }) { merged.append(item) }
        items = NikonCardIndex.sorted(merged)
    }

    func reload() {
        listTask?.cancel()
        listTask = nil
        load()
    }

    /// The link closed: forget everything that came from this camera.
    func reset() {
        listTask?.cancel()
        thumbnailTask?.cancel()
        downloadTask?.cancel()
        ratingTask?.cancel()
        listTask = nil
        thumbnailTask = nil
        downloadTask = nil
        ratingTask = nil
        items = []
        thumbnails = [:]
        ratings = [:]
        downloads = [:]
        waiting = []
        wantedThumbnails = []
        missingThumbnails = []
        selection = []
        listing = false
        listedOnce = false
    }

    /// Card events: a new file, a deleted one, a card put in or taken out.
    func handle(_ event: PTPEvent) {
        guard listedOnce, let camera else { return }
        switch event.code.rawValue {
        case 0x4002:  // ObjectAdded
            guard let handle = event.parameters.first else { return }
            Task { [weak self] in
                guard let item = try? await camera.cardItem(handle), let self, self.camera === camera else { return }
                self.received([item])
            }
        case 0x4003:  // ObjectRemoved
            guard let handle = event.parameters.first else { return }
            items.removeAll { $0.handle == handle }
        case 0x4004, 0x4005:  // StoreAdded, StoreRemoved
            reload()
        default:
            break
        }
    }

    // MARK: Thumbnails

    /// Called as a cell comes into view. Thumbnails are fetched one at a time, newest wish first.
    func wantThumbnail(_ item: NikonCardItem) {
        guard thumbnails[item.id] == nil, !missingThumbnails.contains(item.id),
            !wantedThumbnails.contains(where: { $0.id == item.id })
        else { return }
        wantedThumbnails.append(item)
        pumpThumbnails()
    }

    func forgetThumbnailWish(_ item: NikonCardItem) {
        wantedThumbnails.removeAll { $0.id == item.id }
    }

    private func pumpThumbnails() {
        guard thumbnailTask == nil, let camera, let item = wantedThumbnails.popLast() else { return }
        thumbnailTask = Task { [weak self] in
            let data = try? await camera.thumbnail(item.handle)
            guard let self else { return }
            self.thumbnailTask = nil
            guard self.camera === camera else { return }
            if let data, let image = NSImage(data: data) {
                self.thumbnails[item.id] = image
            } else {
                self.missingThumbnails.insert(item.id)
            }
            self.pumpThumbnails()
        }
    }

    /// A file of 4 GB or more lists no size; ask the camera (GetObjectSize, parameters unverified).
    private func readSize(_ item: NikonCardItem) {
        guard let camera else { return }
        Task { [weak self] in
            guard let size = try? await camera.fileSize(of: item), let self, self.camera === camera,
                let index = self.items.firstIndex(where: { $0.id == item.id })
            else { return }
            self.items[index].size = size
        }
    }

    // MARK: Ratings (parameters unverified)

    private func readRating(_ item: NikonCardItem) {
        guard ratings[item.id] == nil, let camera else { return }
        Task { [weak self] in
            guard let stars = try? await camera.rating(of: item), let self, self.camera === camera else { return }
            self.ratings[item.id] = stars
        }
    }

    private func readAllRatings() {
        guard ratingTask == nil, let camera else { return }
        let unknown = items.filter { ratings[$0.id] == nil }
        ratingTask = Task { [weak self] in
            for item in unknown {
                guard !Task.isCancelled else { break }
                let stars = try? await camera.rating(of: item)
                guard let self, self.camera === camera else { return }
                if let stars { self.ratings[item.id] = stars }
            }
            self?.ratingTask = nil
        }
    }

    func rate(_ item: NikonCardItem, stars: Int) {
        guard let camera else { return }
        let before = ratings[item.id]
        ratings[item.id] = stars
        Task { [weak self] in
            do {
                let reported = try await camera.setRating(stars, for: item)
                self?.ratings[item.id] = reported
                self?.controller?.appendLog("\(item.name) rated \(reported) stars")
            } catch {
                self?.ratings[item.id] = before
                self?.message = "The camera didn't take the rating: \(Self.describe(error))"
            }
        }
    }

    // MARK: Downloads

    /// Queues files for download into the download folder, one at a time.
    func download(_ chosen: [NikonCardItem]) {
        if controller?.isRecording == true {
            message = "Downloads wait until the camera stops recording."
            return
        }
        for item in chosen where !waiting.contains(item.id) && downloads[item.id] == nil {
            waiting.append(item.id)
        }
        pumpDownloads()
    }

    private func pumpDownloads() {
        guard downloadTask == nil, let camera, let id = waiting.first,
            let item = items.first(where: { $0.id == id })
        else {
            if let id = waiting.first, !items.contains(where: { $0.id == id }) {
                waiting.removeFirst()
                pumpDownloads()
            }
            return
        }
        waiting.removeFirst()
        downloads[id] = CardDownload(done: 0, total: item.size ?? UInt64(item.reportedSize))
        let folder = downloadFolder
        let sink = CardProgressSink(self, id: id)
        downloadTask = Task { [weak self] in
            do {
                let url = try await camera.download(item, into: folder) { done, total in
                    await sink.send(done, total)
                }
                self?.downloaded[id] = url
                self?.controller?.appendLog("downloaded \(item.name) to \(url.path)")
            } catch NikonCardError.cancelled {
                self?.message = "Stopped. The part already copied stays in the folder; downloading \(item.name) again picks up from there."
            } catch is CancellationError {
                self?.message = "Stopped. Downloading \(item.name) again picks up where it left off."
            } catch NikonCardError.whileRecording {
                self?.message = "The camera started recording, so the download of \(item.name) paused. Download it again after the take."
                self?.waiting.removeAll()
            } catch {
                self?.message = "\(item.name) didn't download: \(Self.describe(error))"
            }
            guard let self else { return }
            self.downloads[id] = nil
            self.downloadTask = nil
            self.pumpDownloads()
        }
    }

    fileprivate func progress(_ id: String, _ done: UInt64, _ total: UInt64) {
        guard downloads[id] != nil else { return }
        downloads[id] = CardDownload(done: done, total: total)
    }

    func cancelDownloads() {
        waiting.removeAll()
        downloadTask?.cancel()
    }

    /// The camera began recording: stop at the next chunk so the record path keeps the link.
    func recordingStarted() {
        guard downloadTask != nil else { return }
        waiting.removeAll()
        downloadTask?.cancel()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = downloadFolder
        panel.prompt = "Use Folder"
        if panel.runModal() == .OK, let url = panel.url { downloadFolder = url }
    }

    // MARK: Delete

    func delete(_ item: NikonCardItem) {
        guard let camera else { return }
        Task { [weak self] in
            do {
                try await camera.delete(item)
                guard let self else { return }
                self.items.removeAll { $0.id == item.id }
                self.selection.remove(item.id)
                self.controller?.appendLog("deleted \(item.name) from the card")
            } catch {
                self?.message = Self.describe(error)
            }
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case NikonCardError.whileRecording: "Not while the camera is recording."
        case NikonCardError.protected(let name): "\(name) is protected on the camera. Remove the protection there first."
        case NikonCardError.gone(let name): "\(name) is no longer on the card."
        case NikonCardError.notOffered(let operation): "This camera doesn't offer \(operation)."
        case NikonCardError.refused(let operation, let response): "The camera refused \(operation) (\(response))."
        case PTPTransferError.largeFileNotSupported: "This file is 4 GB or larger and the camera doesn't offer the large-file read."
        default: "\(error)"
        }
    }
}

private final class CardListSink: @unchecked Sendable {
    weak var model: CardBrowserModel?
    init(_ model: CardBrowserModel) { self.model = model }
    func add(_ batch: [NikonCardItem]) async {
        await MainActor.run { model?.received(batch) }
    }
}

private final class CardProgressSink: @unchecked Sendable {
    weak var model: CardBrowserModel?
    let id: String
    private var last = Date.distantPast
    init(_ model: CardBrowserModel, id: String) {
        self.model = model
        self.id = id
    }
    func send(_ done: UInt64, _ total: UInt64) async {
        // A few updates a second is plenty for a progress bar.
        let now = Date()
        guard done == total || now.timeIntervalSince(last) > 0.2 else { return }
        last = now
        let id = id
        await MainActor.run { model?.progress(id, done, total) }
    }
}

// MARK: - Window

struct CardBrowserWindow: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var model: CardBrowserModel
    @Environment(\.openWindow) private var openWindow
    @State private var confirmDelete: NikonCardItem?

    private let columns = [GridItem(.adaptive(minimum: 168, maximum: 220), spacing: DS.Space.space12)]

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                toolbar
                Seam()
                content
                if let message = model.message {
                    Seam()
                    HStack(alignment: .top, spacing: DS.Space.space8) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.warning)
                        Text(message).font(DS.Typography.bodySm).foregroundStyle(Theme.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Dismiss") { model.message = nil }.controlSize(.small)
                    }
                    .padding(DS.Space.space12)
                    .background(Theme.strip)
                }
            }
            Seam(axis: .vertical)
            CardDetail(confirmDelete: $confirmDelete)
                .frame(width: 300)
        }
        .background(Theme.panel)
        .onAppear { model.load() }
        // A window opened before connecting lists the cards once the camera is there.
        .onChange(of: controller.isConnected) { _, connected in if connected { model.load() } }
        .confirmationDialog(
            "Delete \(confirmDelete?.name ?? "") from the card?",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            presenting: confirmDelete
        ) { item in
            Button("Delete from Card", role: .destructive) { model.delete(item) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This removes the file from the camera's card. It can't be undone from this Mac.")
        }
    }

    private var toolbar: some View {
        HStack(spacing: DS.Space.space12) {
            Picker("Show", selection: $model.filter) {
                ForEach(CardFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360)
            if model.listing {
                ProgressView().controlSize(.small)
                Text("Reading the card… \(model.items.count) files").font(DS.Typography.labelSm)
                    .foregroundStyle(Theme.inkSecondary)
            } else {
                Text("\(model.visible.count) of \(model.items.count) files").font(DS.Typography.labelSm)
                    .foregroundStyle(Theme.inkSecondary)
            }
            Spacer()
            Button {
                openLocalClip()
            } label: {
                Label("Open Clip on Mac…", systemImage: "film")
            }
            Button {
                model.reload()
            } label: {
                Label("Reload", systemImage: "arrow.clockwise")
            }
            .disabled(controller.camera == nil || model.listing)
        }
        .controlSize(.small)
        .padding(.horizontal, DS.Space.space12)
        .frame(height: DS.Space.space48)
        .background(Theme.strip)
    }

    @ViewBuilder private var content: some View {
        if controller.camera == nil {
            empty("Connect to the camera to see its cards.")
        } else if model.items.isEmpty && model.listedOnce {
            empty("No files on the cards.")
        } else if model.visible.isEmpty && model.listedOnce {
            empty(model.filter == .rated ? "No rated files yet." : "Nothing on the cards matches \(model.filter.rawValue).")
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: DS.Space.space12) {
                    ForEach(model.visible) { item in
                        Button {
                            select(item)
                        } label: {
                            CardCell(item: item, selected: model.selection.contains(item.id))
                        }
                        .buttonStyle(.plain)
                        .simultaneousGesture(TapGesture(count: 2).onEnded { open(item) })
                        .accessibilityAction(named: item.kind == .clip ? "Play or download" : "Download") { open(item) }
                        .onAppear { model.wantThumbnail(item) }
                        .onDisappear { model.forgetThumbnailWish(item) }
                    }
                }
                .padding(DS.Space.space12)
            }
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text)
            .font(DS.Typography.bodyMd)
            .foregroundStyle(Theme.inkSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func select(_ item: NikonCardItem) {
        if NSEvent.modifierFlags.contains(.command) {
            if model.selection.contains(item.id) { model.selection.remove(item.id) } else { model.selection.insert(item.id) }
        } else {
            model.selection = [item.id]
        }
    }

    private func open(_ item: NikonCardItem) {
        if let url = model.downloaded[item.id], item.kind == .clip {
            openWindow(id: "playback", value: url)
        } else if model.downloaded[item.id] == nil {
            model.download([item])
        }
    }

    private func openLocalClip() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.directoryURL = model.downloadFolder
        if panel.runModal() == .OK, let url = panel.url { openWindow(id: "playback", value: url) }
    }
}

private struct CardCell: View {
    @EnvironmentObject private var model: CardBrowserModel
    let item: NikonCardItem
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space6) {
            ZStack {
                Theme.picture
                if let image = model.thumbnails[item.id] {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: item.kind.isMovie ? "film" : "photo")
                        .font(DS.Typography.titleLg)
                        .foregroundStyle(Theme.inkDisabled)
                }
                if let progress = model.downloads[item.id] {
                    VStack {
                        Spacer()
                        ProgressView(value: progress.fraction).progressViewStyle(.linear).padding(DS.Space.space6)
                    }
                }
            }
            .aspectRatio(16 / 10, contentMode: .fit)
            .clipShape(DS.Radius.shape(DS.Radius.radiusControlSm))
            .overlay(alignment: .topLeading) { KindTag(kind: item.kind).padding(DS.Space.space4) }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: DS.Space.space4) {
                    if model.downloaded[item.id] != nil {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.focusFound)
                            .accessibilityLabel("Downloaded")
                    }
                    if item.isProtected {
                        Image(systemName: "lock.fill").foregroundStyle(Theme.ink).accessibilityLabel("Protected")
                    }
                }
                .font(DS.Typography.labelSm)
                .padding(DS.Space.space6)
            }
            Text(item.name)
                .font(DS.Typography.labelMd.monospacedDigit())
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: DS.Space.space6) {
                Text(CardFormat.size(item))
                if let stars = model.ratings[item.id], stars > 0 {
                    Text(String(repeating: "★", count: stars)).foregroundStyle(Theme.edgeInk)
                }
                Spacer(minLength: 0)
                Text(model.cardLabel(item.storageID))
            }
            .font(DS.Typography.labelSm.monospacedDigit())
            .foregroundStyle(Theme.inkSecondary)
        }
        .padding(DS.Space.space8)
        .background(DS.Radius.shape(DS.Radius.radiusContainer).fill(selected ? Theme.cellPressed : Theme.cell))
        .overlay(
            DS.Radius.shape(DS.Radius.radiusContainer)
                .strokeBorder(selected ? Theme.edgeInk : Theme.edge, lineWidth: selected ? DS.Radius.borderWidthSelected : DS.Radius.borderWidth1)
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct KindTag: View {
    let kind: NikonMediaKind
    var body: some View {
        Text(label)
            .font(.edgePrint)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, DS.Space.space4)
            .background(DS.Radius.shape(DS.Radius.radiusDetail).fill(Theme.scrim))
    }
    private var label: String {
        switch kind {
        case .clip: "CLIP"
        case .rawClip: "RAW CLIP"
        case .photo: "PHOTO"
        case .rawPhoto: "RAW"
        case .other: "FILE"
        }
    }
}

enum CardFormat {
    static func size(_ item: NikonCardItem) -> String {
        if let size = item.size { return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
        return "4 GB or more"
    }

    static func date(_ item: NikonCardItem) -> String {
        guard let date = item.captured else { return item.capturedText.isEmpty ? "—" : item.capturedText }
        return date.formatted(date: .abbreviated, time: .standard)
    }
}

private struct CardDetail: View {
    @EnvironmentObject private var model: CardBrowserModel
    @EnvironmentObject private var controller: CameraController
    @Environment(\.openWindow) private var openWindow
    @Binding var confirmDelete: NikonCardItem?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space12) {
            if let item = model.selected {
                single(item)
            } else if model.selection.count > 1 {
                Text("\(model.selection.count) files selected").font(DS.Typography.titleMd)
                Button {
                    model.download(model.selectedItems)
                } label: {
                    Label("Download \(model.selection.count) Files", systemImage: "arrow.down.circle")
                }
            } else {
                Text("Select a file to see its details.")
                    .font(DS.Typography.bodySm)
                    .foregroundStyle(Theme.inkSecondary)
            }
            Spacer()
            downloadsFooter
        }
        .padding(DS.Space.space16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.panel)
    }

    @ViewBuilder private func single(_ item: NikonCardItem) -> some View {
        ZStack {
            Theme.picture
            if let image = model.thumbnails[item.id] {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            }
        }
        .aspectRatio(16 / 10, contentMode: .fit)
        .clipShape(DS.Radius.shape(DS.Radius.radiusControlSm))
        Text(item.name).font(DS.Typography.titleMd).textSelection(.enabled)
        VStack(alignment: .leading, spacing: DS.Space.space4) {
            ReadoutRow(title: "Size", value: CardFormat.size(item))
            ReadoutRow(title: "Taken", value: CardFormat.date(item))
            if item.width > 0 { ReadoutRow(title: "Picture", value: "\(item.width) × \(item.height)") }
            ReadoutRow(title: "Card", value: model.cardLabel(item.storageID))
            if let proxy = NikonCardIndex.proxy(for: item, in: model.items) {
                ReadoutRow(title: "Proxy", value: proxy.name)
            }
            if let pair = NikonCardIndex.companion(for: item, in: model.items) {
                ReadoutRow(title: "Pair", value: pair.name)
            }
            if item.isProtected { ReadoutRow(title: "Protected", value: "Yes") }
        }
        StarRating(stars: model.ratings[item.id], set: { model.rate(item, stars: $0) })
        Text("Rating: parameters unverified on a ZR.")
            .font(DS.Typography.labelSm)
            .foregroundStyle(Theme.inkSecondary)
        Divider()
        if let url = model.downloaded[item.id] {
            HStack {
                if item.kind == .clip {
                    Button {
                        openWindow(id: "playback", value: url)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        } else if let progress = model.downloads[item.id] {
            ProgressView(value: progress.fraction) {
                Text("Downloading \(Int(progress.fraction * 100))%").font(DS.Typography.labelSm)
            }
        } else {
            HStack {
                Button {
                    model.download([item])
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .disabled(controller.isRecording == true)
                if let proxy = NikonCardIndex.proxy(for: item, in: model.items) {
                    Button("Download Proxy") { model.download([proxy]) }
                        .disabled(controller.isRecording == true)
                }
            }
        }
        Button(role: .destructive) {
            confirmDelete = item
        } label: {
            Label("Delete from Card…", systemImage: "trash")
        }
        .disabled(item.isProtected || controller.isRecording == true || model.downloads[item.id] != nil)
        .help(item.isProtected ? "Protected on the camera" : "Asks before deleting")
    }

    @ViewBuilder private var downloadsFooter: some View {
        if model.isDownloading || !model.waiting.isEmpty {
            HStack {
                Text(model.waiting.isEmpty ? "Downloading…" : "Downloading… \(model.waiting.count) waiting")
                    .font(DS.Typography.labelSm)
                Spacer()
                Button("Stop") { model.cancelDownloads() }.controlSize(.small)
            }
        }
        VStack(alignment: .leading, spacing: DS.Space.space4) {
            Text("Downloads go to").font(DS.Typography.labelSm).foregroundStyle(Theme.inkSecondary)
            HStack {
                Text(model.downloadFolder.path)
                    .font(DS.Typography.labelSm)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Button("Change…") { model.chooseFolder() }.controlSize(.small)
            }
        }
    }
}

private struct StarRating: View {
    let stars: Int?
    let set: (Int) -> Void

    var body: some View {
        HStack(spacing: DS.Space.space4) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    set(star == stars ? 0 : star)
                } label: {
                    Image(systemName: (stars ?? 0) >= star ? "star.fill" : "star")
                        .foregroundStyle((stars ?? 0) >= star ? Theme.edgeInk : Theme.inkSecondary)
                }
                .buttonStyle(.plain)
                .help(star == stars ? "Clear the rating" : "Rate \(star) star\(star == 1 ? "" : "s")")
                .accessibilityLabel("\(star) star\(star == 1 ? "" : "s")")
            }
            if stars == nil {
                ProgressView().controlSize(.mini)
            }
        }
        .font(DS.Typography.titleMd)
    }
}
