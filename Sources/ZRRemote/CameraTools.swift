import SwiftUI
import ViewfinderNikon
import ViewfinderPTP

/// A camera tool command from the inspector. Sent one at a time, after focus commands.
enum CameraToolCommand: Equatable {
    case zoom(NikonZoomDirection, NikonZoomSpeed)
    case recallZoom(UInt64)
    case startTracking
    case monitor(off: Bool)
    case flickerShutter(UInt32)
    case pixelMapping
    case resetMenus
    case format(storageID: UInt32)

    var tool: NikonCameraTool {
        switch self {
        case .zoom, .recallZoom: .powerZoom
        case .startTracking: .startTracking
        case .monitor: .monitorOff
        case .flickerShutter: .flickerReductionShutter
        case .pixelMapping: .pixelMapping
        case .resetMenus: .resetMenus
        case .format: .formatCard
        }
    }

    /// What to read back afterwards, so the inspector shows what the camera reports.
    var readBack: [PTPPropertyCode] {
        switch self {
        case .zoom, .recallZoom: [NikonToolCode.powerZoomPosition]
        case .monitor: [NikonToolCode.monitorOff]
        case .flickerShutter: [NikonToolCode.flickerReductionShutter]
        default: []
        }
    }
}

extension CameraController {
    /// Whether the connected camera lists the tool's command.
    func offers(_ tool: NikonCameraTool) -> Bool {
        identity?.supports(tool.operation) ?? false
    }

    /// A little-endian number the camera reported, or nil.
    func reportedNumber(_ code: PTPPropertyCode) -> UInt64? {
        guard let data = readings.raw[code], (1...8).contains(data.count) else { return nil }
        return data.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    var zoomPosition: UInt64? { reportedNumber(NikonToolCode.powerZoomPosition) }
    var monitorIsOff: Bool? { reportedNumber(NikonToolCode.monitorOff).map { $0 != 0 } }
    var flickerShutterValue: UInt64? { reportedNumber(NikonToolCode.flickerReductionShutter) }

    /// Checks a tool command here, then queues it.
    func run(tool command: CameraToolCommand) {
        guard camera != nil else { return }
        let tool = command.tool
        guard offers(tool) else {
            notice = "This camera doesn't list \(tool.name.lowercased())."
            return
        }
        switch command {
        case .zoom, .recallZoom:
            if isCameraZoomed {
                notice = "Power zoom is off while the camera's own zoom is magnifying. Set Cam zoom back to the whole frame."
                return
            }
            // A new zoom press replaces zoom steps still waiting.
            pendingToolCommands.removeAll { $0.tool == .powerZoom }
        case .pixelMapping, .resetMenus, .format:
            if tool.simulatorOnlyUntilSourced, !isSimulatorLink {
                notice = "\(tool.name) is sent only to the simulator until its parameters are sourced."
                return
            }
            guard isRecording == false else {
                notice = isRecording == true
                    ? "\(tool.name) isn't available while the camera is recording."
                    : "Waiting for the camera to say whether it's recording."
                return
            }
        default:
            break
        }
        pendingToolCommands.append(command)
        toolPending = true
        runWork()
    }

    func runTool(_ command: CameraToolCommand, on camera: NikonCamera) async {
        let tool = command.tool
        let unverified = tool.parametersSourced ? "" : " (parameters unverified)"
        do {
            switch command {
            case .zoom(let direction, let speed):
                try await camera.powerZoom(direction, speed: speed)
            case .recallZoom(let target):
                let reached = try await camera.zoom(toPosition: target)
                if let reached, (reached > target ? reached - target : target - reached) > 2 {
                    notice = "The zoom stopped at \(reached), short of \(target)."
                }
            case .startTracking:
                try await camera.startTracking()
            case .monitor(let off):
                try await camera.setMonitor(off: off)
            case .flickerShutter(let value):
                try await camera.setFlickerReductionShutter(value)
            case .pixelMapping:
                try await camera.pixelMapping()
                notice = "Pixel mapping finished."
            case .resetMenus:
                try await camera.resetMenus()
                await rereadAfterPreset(camera)
                if !cameraMenu.menu.entries.isEmpty { cameraMenu.reload() }
                notice = "The camera's menus were reset."
            case .format(let storageID):
                try await camera.format(storageID: storageID)
                await refreshCards(on: camera)
                notice = "The card in slot \(storageID >> 16) was formatted."
            }
            appendLog("\(tool.name): OK\(unverified)")
        } catch let error as NikonToolError {
            notice = Self.message(for: error)
            appendLog("\(tool.name): \(error)\(unverified)")
        } catch {
            notice = "\(tool.name) didn't reach the camera: \(describe(error))"
            appendLog("\(tool.name): \(describe(error))")
        }
        for code in command.readBack where self.camera === camera {
            if let data = try? await camera.session.rawValue(of: code) { apply(code, data) }
        }
    }

    static func message(for error: NikonToolError) -> String {
        switch error {
        case .notOffered(let tool):
            "This camera doesn't list \(tool.name.lowercased())."
        case .simulatorOnly(let tool):
            "\(tool.name) is sent only to the simulator until its parameters are sourced."
        case .whileRecording(let tool):
            "\(tool.name) isn't available while the camera is recording."
        case .refused(.powerZoom, .invalidStatus):
            "The camera refused power zoom. Its own zoom may be magnifying, or the lens isn't a power zoom."
        case .refused(let tool, let response):
            "The camera refused \(tool.name.lowercased()) (\(response))."
                + (tool.parametersSourced ? "" : " Its parameters are unverified.")
        case .stillBusy(let tool):
            "The camera was still busy with \(tool.name.lowercased()) when Viewfinder stopped waiting."
        }
    }
}

/// Three remembered power-zoom positions, saved as one string: each slot's number, or "-" when
/// empty, comma-separated. The Camera tools panel and the tiles on page 3 share it.
enum ZoomMemory {
    static let empty = "-,-,-"
    static let count = 3

    static func slots(_ memory: String) -> [UInt64?] {
        let parts = memory.split(separator: ",", omittingEmptySubsequences: false).map { UInt64($0) }
        return (0..<count).map { $0 < parts.count ? parts[$0] : nil }
    }

    /// The saved string with one slot set to a position, or emptied by nil.
    static func setting(_ slot: Int, to position: UInt64?, in memory: String) -> String {
        var values = slots(memory)
        guard values.indices.contains(slot) else { return memory }
        values[slot] = position
        return values.map { $0.map(String.init) ?? "-" }.joined(separator: ",")
    }
}

// MARK: - Inspector

/// Power zoom, the camera's monitor, the flicker-reduction shutter and maintenance. Each control
/// shows only when the camera lists its command.
struct CameraToolsSection: View {
    @EnvironmentObject private var controller: CameraController
    @AppStorage("zoomSpeed") private var speed: Int = Int(NikonZoomSpeed.medium.rawValue)
    /// Three remembered zoom positions, "-" for an empty slot.
    @AppStorage("zoomMemory") private var memory = ZoomMemory.empty
    @State private var confirming: CameraToolCommand?
    @State private var choosingCard = false

    var body: some View {
        CollapsibleSection("Camera tools", key: "cameraTools") {
            if !NikonCameraTool.allCases.contains(where: controller.offers) {
                InspectorNote(
                    "This camera doesn't list power zoom, monitor off, the flicker-reduction shutter, pixel mapping, menu reset or format."
                )
            }
            if controller.offers(.powerZoom) { powerZoom }
            if controller.offers(.monitorOff) { monitor }
            if controller.offers(.flickerReductionShutter) { flicker }
            if controller.offers(.formatCard) || controller.offers(.pixelMapping) || controller.offers(.resetMenus) {
                maintenance
            }
        }
        .confirmationDialog(
            confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let command = confirming {
                Button(confirmButton(command), role: .destructive) { controller.run(tool: command) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
    }

    // MARK: Power zoom

    @ViewBuilder private var powerZoom: some View {
        SubHeading("Power zoom")
        let blocked = controller.isCameraZoomed
        let zoomSpeed = NikonZoomSpeed(rawValue: UInt32(speed)) ?? .medium
        HStack(spacing: DS.Space.space4) {
            Button {
                controller.run(tool: .zoom(.wide, zoomSpeed))
            } label: {
                Label("Wide", systemImage: "minus.magnifyingglass").frame(maxWidth: .infinity)
            }
            .help("Zooms out one step")
            Button {
                controller.run(tool: .zoom(.tele, zoomSpeed))
            } label: {
                Label("Tele", systemImage: "plus.magnifyingglass").frame(maxWidth: .infinity)
            }
            .help("Zooms in one step")
        }
        .disabled(blocked)
        LabeledRow("Speed") {
            EdgeSegmented(
                title: "Zoom speed", selection: $speed,
                options: [(value: 1, label: "Slow"), (value: 2, label: "Medium"), (value: 3, label: "Fast")])
        }
        .disabled(blocked)
        LabeledRow("Position") {
            Text(controller.zoomPosition.map(String.init) ?? "—")
                .font(DS.Typography.bodyMd.monospacedDigit())
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        LabeledRow("Memory") {
            HStack(spacing: DS.Space.space4) {
                ForEach(0..<3, id: \.self) { slot in
                    let stored = slots[slot]
                    Button(stored.map(String.init) ?? "Slot \(slot + 1)") {
                        if let stored { controller.run(tool: .recallZoom(stored)) }
                    }
                    .disabled(stored == nil || blocked)
                    .help(stored == nil ? "Empty. Use Store to remember the current position" : "Zooms back to \(stored!)")
                    .contextMenu {
                        Button("Store Current Position") { store(slot) }.disabled(controller.zoomPosition == nil)
                        Button("Clear") { clear(slot) }.disabled(stored == nil)
                    }
                }
                Menu("Store") {
                    ForEach(0..<3, id: \.self) { slot in
                        Button("In Slot \(slot + 1)") { store(slot) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(controller.zoomPosition == nil)
            }
            .controlSize(.small)
        }
        InspectorNote(
            blocked
                ? "Off while the camera's own zoom magnifies, as on the camera. Set Cam zoom back to the whole frame."
                : "Parameters unverified: the command is known, but how it reads its values is Viewfinder's guess.")
    }

    private var slots: [UInt64?] { ZoomMemory.slots(memory) }

    private func store(_ slot: Int) {
        guard let position = controller.zoomPosition else { return }
        memory = ZoomMemory.setting(slot, to: position, in: memory)
    }

    private func clear(_ slot: Int) {
        memory = ZoomMemory.setting(slot, to: nil, in: memory)
    }

    // MARK: Monitor and flicker

    @ViewBuilder private var monitor: some View {
        SubHeading("Camera monitor")
        Toggle(
            "Camera monitor off",
            isOn: Binding(
                get: { controller.monitorIsOff ?? false },
                set: { controller.run(tool: .monitor(off: $0)) }))
        .toggleStyle(.switch)
        .controlSize(.small)
        InspectorNote(
            controller.monitorIsOff == nil
                ? "The camera hasn't reported its monitor state. Parameters unverified."
                : "Shows what the camera reports. Parameters unverified.")
    }

    @ViewBuilder private var flicker: some View {
        SubHeading("Flicker reduction shutter")
        LabeledRow("Value") {
            HStack(spacing: DS.Space.space4) {
                Button {
                    step(-1)
                } label: {
                    Image(systemName: "minus")
                }
                .accessibilityLabel("Lower")
                Text(controller.flickerShutterValue.map(String.init) ?? "—")
                    .font(DS.Typography.bodyMd.monospacedDigit())
                    .foregroundStyle(Theme.ink)
                    .frame(minWidth: 56)
                Button {
                    step(1)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Higher")
            }
            .controlSize(.small)
            .disabled(controller.flickerShutterValue == nil)
        }
        InspectorNote("The camera's own number, shown as it reports it. Parameters unverified.")
    }

    private func step(_ by: Int64) {
        guard let current = controller.flickerShutterValue else { return }
        let next = max(0, min(Int64(UInt32.max), Int64(current) + by))
        controller.run(tool: .flickerShutter(UInt32(next)))
    }

    // MARK: Maintenance

    @ViewBuilder private var maintenance: some View {
        SubHeading("Maintenance")
        let idle = controller.isRecording == false
        VStack(alignment: .leading, spacing: DS.Space.space6) {
            if controller.offers(.formatCard) {
                Button("Format Card…") {
                    if controller.cards.count == 1, let card = controller.cards.first {
                        confirming = .format(storageID: card.storageID)
                    } else {
                        choosingCard = true
                    }
                }
                .disabled(controller.cards.isEmpty || !idle)
                .help("Erases every clip on the card you choose")
                .confirmationDialog("Format which card?", isPresented: $choosingCard, titleVisibility: .visible) {
                    ForEach(controller.cards, id: \.storageID) { card in
                        Button("Format Slot \(card.slot): \(Self.describe(card))", role: .destructive) {
                            controller.run(tool: .format(storageID: card.storageID))
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Everything on the card you choose is erased, and this can't be undone.")
                }
            }
            HStack(spacing: DS.Space.space6) {
                if controller.offers(.pixelMapping) {
                    Button("Pixel Mapping…") { confirming = .pixelMapping }
                        .disabled(!controller.isSimulatorLink || !idle)
                }
                if controller.offers(.resetMenus) {
                    Button("Reset Menus…") { confirming = .resetMenus }
                        .disabled(!controller.isSimulatorLink || !idle)
                }
            }
        }
        .controlSize(.small)
        if (controller.offers(.pixelMapping) || controller.offers(.resetMenus)) && !controller.isSimulatorLink {
            InspectorNote("Pixel mapping and menu reset are sent only to the simulator until their parameters are sourced.")
        } else if controller.isRecording == true {
            InspectorNote("Not while the camera is recording.")
        }
    }

    /// "128 GB, 31 GB used"
    static func describe(_ card: CardSlot) -> String {
        let used = card.info.maxCapacity - min(card.info.maxCapacity, card.info.freeSpaceInBytes)
        return "\(size(card.info.maxCapacity)), \(size(used)) used"
    }

    private var confirmTitle: String {
        switch confirming {
        case .format(let id): "Format the card in slot \(id >> 16)?"
        case .pixelMapping: "Run pixel mapping?"
        case .resetMenus: "Reset the camera's menus?"
        default: ""
        }
    }

    private var confirmMessage: String {
        switch confirming {
        case .format(let id):
            guard let card = controller.cards.first(where: { $0.storageID == id }) else {
                return "Everything on the card is erased, and this can't be undone."
            }
            let used = card.info.maxCapacity - min(card.info.maxCapacity, card.info.freeSpaceInBytes)
            return "A \(Self.size(card.info.maxCapacity)) card with \(Self.size(used)) used. Everything on it is erased, and this can't be undone."
        case .pixelMapping:
            return "The camera checks its sensor for faulty pixels. Leave the body cap on. Parameters unverified."
        case .resetMenus:
            return "The camera's settings go back to their defaults. This can't be undone from Viewfinder. Parameters unverified."
        default:
            return ""
        }
    }

    private func confirmButton(_ command: CameraToolCommand) -> String {
        switch command {
        case .format(let id): "Format Slot \(id >> 16)"
        case .pixelMapping: "Run Pixel Mapping"
        case .resetMenus: "Reset Menus"
        default: "OK"
        }
    }

    static func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}
