import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ViewfinderNikon
import ViewfinderPTP

// MARK: - Model

/// A lens without a CPU, kept on this Mac and sent to the camera's non-CPU lens data.
struct NonCPULens: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Millimetres.
    var focalLength: Double
    /// f-number, such as 1.4.
    var maxAperture: Double

    var label: String {
        let focal = focalLength == focalLength.rounded() ? String(Int(focalLength)) : String(format: "%.1f", focalLength)
        return "\(name.isEmpty ? "Unnamed lens" : name) · \(focal) mm f/\(String(format: "%g", maxAperture))"
    }
}

/// One preset setting and how sending it went, for the report after loading a preset.
struct PresetLine: Identifiable {
    let id = UUID()
    let name: String
    let label: String
    let outcome: NikonPresetOutcome

    var summary: String {
        switch outcome {
        case .applied: "Set"
        case .alreadySet: "Already set"
        case .notOffered(let reason): reason
        case .refused(let reason): "Refused: \(reason)"
        }
    }

    var succeeded: Bool {
        switch outcome {
        case .applied, .alreadySet: true
        default: false
        }
    }
}

/// The full camera menu: every setting the camera advertises, read from its own descriptions.
@MainActor
final class CameraMenuModel: ObservableObject {
    @Published private(set) var menu = NikonSettingsMenu()
    @Published private(set) var progress: (done: Int, total: Int)?
    @Published var query = ""
    /// Nil shows every group.
    @Published var group: NikonSettingGroup?
    @Published var presetReport: (name: String, lines: [PresetLine])?
    @Published var lenses: [NonCPULens] {
        didSet { saveLenses() }
    }

    weak var controller: CameraController?
    private var loadTask: Task<Void, Never>?

    init() {
        if let data = UserDefaults.standard.data(forKey: "nonCPULenses"),
            let saved = try? JSONDecoder().decode([NonCPULens].self, from: data)
        {
            lenses = saved
        } else {
            lenses = []
        }
    }

    var isLoaded: Bool { !menu.entries.isEmpty }
    var isLoading: Bool { loadTask != nil }

    var sections: [(group: NikonSettingGroup, entries: [NikonMenuEntry])] {
        let all = menu.sections(matching: query)
        guard let group, query.isEmpty else { return all }
        return all.filter { $0.group == group }
    }

    func count(in group: NikonSettingGroup) -> Int {
        menu.entries.filter { $0.group == group }.count
    }

    var groupsPresent: [NikonSettingGroup] {
        NikonSettingGroup.allCases.filter { count(in: $0) > 0 }
    }

    /// Reads the whole menu from the camera. Each setting is one round trip, so this runs when
    /// the window opens rather than at connect.
    func load() {
        guard loadTask == nil, let controller, let camera = controller.camera else { return }
        let codes = NikonSettingsMenu.codes(for: controller.identity)
        progress = (0, codes.count)
        let report = ProgressSink(self)
        loadTask = Task { [weak self] in
            let menu = await camera.readMenu(codes) { done, total in report.send(done, total) }
            guard let self, self.controller?.camera === camera else { return }
            self.menu = menu
            self.progress = nil
            self.loadTask = nil
            controller.appendLog("camera menu read: \(menu.entries.count) settings")
        }
    }

    fileprivate func showProgress(_ done: Int, _ total: Int) { progress = (done, total) }

    func reload() {
        loadTask?.cancel()
        loadTask = nil
        load()
    }

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        menu = NikonSettingsMenu()
        progress = nil
    }

    /// Re-reads one row after the camera's value may have changed.
    func refresh(_ code: PTPPropertyCode, on camera: NikonCamera) async {
        guard isLoaded, let entry = await camera.menuEntry(code) else { return }
        menu.update(entry)
    }

    func set(_ code: PTPPropertyCode, to value: PTPValue) {
        controller?.enqueue(code, value)
    }

    // MARK: Presets

    func makePreset(name: String, groups: Set<NikonSettingGroup>, includeMonitoring: Bool) -> NikonPreset {
        let monitoring = includeMonitoring ? controller?.monitor.encodedOptions() : nil
        return NikonPreset.capture(
            menu, groups: groups, name: name, camera: controller?.identity?.displayName ?? "Nikon camera",
            monitoring: monitoring)
    }

    func savePreset(name: String, groups: Set<NikonSettingGroup>, includeMonitoring: Bool) {
        let preset = makePreset(name: name, groups: groups, includeMonitoring: includeMonitoring)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.presetType]
        panel.nameFieldStringValue = (name.isEmpty ? "Viewfinder preset" : name) + "." + NikonPreset.fileExtension
        panel.message = "Saves \(preset.settings.count) camera settings\(preset.monitoring == nil ? "" : " and the monitoring settings")."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try preset.encoded().write(to: url, options: .atomic)
            controller?.notice = "Saved \(preset.settings.count) settings to \(url.lastPathComponent)."
        } catch {
            controller?.notice = "Couldn't save the preset: \(error.localizedDescription)"
        }
    }

    func chooseAndApplyPreset() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.presetType, .json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a Viewfinder preset to send to the camera."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let preset = try NikonPreset.decode(try Data(contentsOf: url))
            apply(preset)
        } catch let error as NikonPresetError {
            controller?.notice = error.description
        } catch {
            controller?.notice = "That file isn't a Viewfinder preset."
        }
    }

    func apply(_ preset: NikonPreset) {
        guard let controller, let camera = controller.camera else {
            controller?.notice = "Connect to the camera to load a preset."
            return
        }
        if let monitoring = preset.monitoring { controller.monitor.applyEncodedOptions(monitoring) }
        Task { [weak self] in
            let outcomes = await camera.send(preset)
            guard let self else { return }
            let lines = outcomes.map { PresetLine(name: $0.0.name, label: $0.0.label, outcome: $0.1) }
            self.presetReport = (preset.name, lines)
            await controller.rereadAfterPreset(camera)
            if self.isLoaded {
                for (setting, _) in outcomes { await self.refresh(PTPPropertyCode(setting.code), on: camera) }
            }
        }
    }

    static let presetType = UTType(filenameExtension: NikonPreset.fileExtension, conformingTo: .json) ?? .json

    // MARK: Non-CPU lenses

    private func saveLenses() {
        if let data = try? JSONEncoder().encode(lenses) { UserDefaults.standard.set(data, forKey: "nonCPULenses") }
    }

    /// Sends a lens to one of the camera's non-CPU lens numbers: the number first, then the
    /// focal length, aperture and name, which the camera stores under that number. Each value is
    /// checked against the camera's own list first, so nothing is sent that it would refuse.
    func send(_ lens: NonCPULens, toNumber number: Int) {
        guard let controller, let camera = controller.camera else { return }
        Task { [weak self] in
            let session = camera.session
            let numberCode = PTPPropertyCode(0xD093), focalCode = PTPPropertyCode(0x0001_D04A)
            let apertureCode = PTPPropertyCode(0x0001_D04B), nameCode = PTPPropertyCode(0x0001_D04C)
            let focal = PTPValue.unsigned(UInt64((lens.focalLength * 100).rounded()))
            let aperture = PTPValue.unsigned(UInt64((lens.maxAperture * 100).rounded()))
            var writes: [(PTPPropertyCode, PTPValue)] = [(numberCode, .unsigned(UInt64(number)))]
            for (code, value, what) in [(focalCode, focal, "focal length"), (apertureCode, aperture, "aperture")] {
                guard let descriptor = try? await session.describe(code) else {
                    controller.notice = "The camera didn't describe its non-CPU lens \(what), so nothing was sent."
                    return
                }
                guard descriptor.allows(value) else {
                    let near = Self.nearest(value, in: descriptor).map {
                        " The nearest it offers is \(NikonSettingCatalogue.label($0, for: code))."
                    } ?? ""
                    controller.notice = "The camera doesn't offer \(NikonSettingCatalogue.label(value, for: code)) as a non-CPU lens \(what).\(near)"
                    return
                }
                writes.append((code, value))
            }
            if !lens.name.isEmpty { writes.append((nameCode, .string(lens.name))) }
            controller.enqueueInOrder(writes)
            controller.notice = "Sending \(lens.label) to non-CPU lens number \(number)."
            _ = self
        }
    }

    static func nearest(_ value: PTPValue, in descriptor: PTPPropertyDescriptor) -> PTPValue? {
        guard case .enumeration(let values) = descriptor.form, let target = value.int64Value else { return nil }
        return values.min { abs(($0.int64Value ?? .max) - target) < abs(($1.int64Value ?? .max) - target) }
    }
}

/// Hands read progress back to the main actor without holding the model.
private final class ProgressSink: Sendable {
    private nonisolated(unsafe) weak var model: CameraMenuModel?

    init(_ model: CameraMenuModel) { self.model = model }

    func send(_ done: Int, _ total: Int) {
        Task { @MainActor [self] in
            guard let model, model.isLoading else { return }
            model.showProgress(done, total)
        }
    }
}

extension MonitorSettings {
    /// The monitoring options as a preset keeps them.
    func encodedOptions() -> Data? { try? JSONEncoder().encode(options) }

    func applyEncodedOptions(_ data: Data) {
        if let decoded = try? JSONDecoder().decode(MonitorOptions.self, from: data) { options = decoded }
    }
}

// MARK: - Window

struct CameraMenuWindow: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var model: CameraMenuModel
    @State private var savingPreset = false
    /// The sidebar row: "all", a group's name, or "lenses". Kept here rather than on the model, so
    /// choosing a row never publishes model changes while the list is still updating.
    @State private var section = "all"

    private var showingLenses: Bool { section == "lenses" }

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                Section("Camera menu") {
                    Label("All settings", systemImage: "list.bullet").tag("all")
                    ForEach(model.groupsPresent) { group in
                        HStack {
                            Text(group.rawValue)
                            Spacer()
                            Text("\(model.count(in: group))").foregroundStyle(Theme.inkSecondary).monospacedDigit()
                        }
                        .tag(group.rawValue)
                    }
                }
                Section("On this Mac") {
                    Label("Non-CPU lenses", systemImage: "camera.aperture").tag("lenses")
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            Group {
                if showingLenses {
                    NonCPULensList()
                } else if !controller.isConnected {
                    placeholder("Connect to the camera to see its menu.")
                } else if let progress = model.progress {
                    VStack(spacing: DS.Space.space12) {
                        ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                            .frame(maxWidth: 320)
                        Text("Reading the camera's settings… \(progress.done) of \(progress.total)")
                            .font(DS.Typography.bodySm).foregroundStyle(Theme.inkSecondary).monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.sections.isEmpty {
                    placeholder(model.query.isEmpty ? "The camera listed no settings." : "No setting matches “\(model.query)”.")
                } else {
                    SettingsList()
                }
            }
            .searchable(text: $model.query, placement: .toolbar, prompt: "Search settings, values or codes")
            .toolbar {
                ToolbarItemGroup {
                    Button {
                        model.reload()
                    } label: {
                        Label("Read Again", systemImage: "arrow.clockwise")
                    }
                    .help("Read every setting from the camera again")
                    .disabled(!controller.isConnected || model.isLoading)
                    Menu {
                        Button("Save Preset…") { savingPreset = true }
                            .disabled(!model.isLoaded)
                        Button("Load Preset…") { model.chooseAndApplyPreset() }
                            .disabled(!controller.isConnected)
                    } label: {
                        // The toolbar shows only the icon, and VoiceOver read the symbol's own
                        // name ("Download Multiple") instead of what the menu is.
                        Label {
                            Text("Presets")
                        } icon: {
                            Image(systemName: "square.and.arrow.down.on.square")
                                .accessibilityLabel("Presets")
                        }
                    }
                    .accessibilityLabel("Presets")
                    .help("Save groups of settings to a file, or send a saved file to the camera")
                }
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .onChange(of: section) { _, value in
            model.group = NikonSettingGroup.allCases.first { $0.rawValue == value }
        }
        .onAppear {
            section = model.group?.rawValue ?? "all"
            if controller.isConnected && !model.isLoaded { model.load() }
        }
        .onChange(of: controller.isConnected) { _, connected in
            if connected && !model.isLoaded { model.load() }
        }
        .sheet(isPresented: $savingPreset) { SavePresetSheet() }
        .sheet(isPresented: Binding(
            get: { model.presetReport != nil }, set: { if !$0 { model.presetReport = nil } }
        )) { PresetReportSheet() }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(DS.Typography.bodyMd)
            .foregroundStyle(Theme.inkSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SettingsList: View {
    @EnvironmentObject private var model: CameraMenuModel

    var body: some View {
        List {
            ForEach(model.sections, id: \.group) { section in
                Section(section.group.rawValue) {
                    ForEach(section.entries) { entry in
                        SettingRow(entry: entry)
                    }
                }
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
    }
}

/// One setting: its name and note on the left, its value or control on the right.
private struct SettingRow: View {
    let entry: NikonMenuEntry
    @EnvironmentObject private var model: CameraMenuModel
    @State private var text = ""
    @State private var number = ""

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.space12) {
            VStack(alignment: .leading, spacing: DS.Space.space2) {
                Text(entry.name).font(DS.Typography.bodyMd).foregroundStyle(Theme.ink)
                HStack(spacing: DS.Space.space6) {
                    Text(entry.hexCode).font(DS.Typography.codeSm).foregroundStyle(Theme.inkSecondary)
                    if let note = entry.note {
                        Text(note).font(DS.Typography.bodySm).foregroundStyle(Theme.inkSecondary).lineLimit(2)
                    }
                }
            }
            Spacer(minLength: DS.Space.space16)
            control
                .frame(minWidth: 160, alignment: .trailing)
        }
        .padding(.vertical, DS.Space.space2)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var control: some View {
        switch entry.editor {
        case .pick(let choices):
            Picker(entry.name, selection: Binding(
                get: { choices.first { $0.value.sameNumber(as: entry.value ?? .unsigned(.max)) }?.value ?? entry.value },
                set: { if let value = $0 { model.set(entry.code, to: value) } }
            )) {
                if !choices.contains(where: { $0.value.sameNumber(as: entry.value ?? .unsigned(.max)) }) {
                    Text(entry.valueLabel).tag(entry.value)
                }
                ForEach(choices) { choice in
                    Text(choice.label).tag(Optional(choice.value))
                }
            }
            .labelsHidden()
            .fixedSize()
            .help(entry.isUnnamedValue ? "Shown as the camera's numbers: these options' names aren't sourced yet." : "")
        case .number(let low, let high, let step):
            HStack(spacing: DS.Space.space6) {
                TextField(entry.valueLabel, text: $number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .multilineTextAlignment(.trailing)
                    .onSubmit { sendNumber() }
                    .onAppear { number = entry.value?.int64Value.map(String.init) ?? "" }
                    .onChange(of: entry.value) { _, value in number = value?.int64Value.map(String.init) ?? "" }
                Text("\(low)–\(high)\(step > 1 ? " by \(step)" : "")")
                    .font(DS.Typography.bodySm).foregroundStyle(Theme.inkSecondary).monospacedDigit()
            }
        case .text:
            TextField("Text", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
                .onAppear { text = entry.valueLabel == "—" ? "" : entry.valueLabel }
                .onChange(of: entry.value) { _, _ in text = entry.valueLabel == "—" ? "" : entry.valueLabel }
                .onSubmit { model.set(entry.code, to: .string(text)) }
                .help("Press Return to send it to the camera")
        case .locked(let reason):
            HStack(spacing: DS.Space.space6) {
                Text(entry.valueLabel)
                    .font(DS.Typography.bodyMd.monospacedDigit())
                    .foregroundStyle(Theme.ink)
                Image(systemName: "lock.fill")
                    .font(DS.Typography.labelSm)
                    .foregroundStyle(Theme.inkSecondary)
                    .accessibilityLabel("Locked")
            }
            .help(reason)
            .accessibilityHint(reason)
        }
    }

    private func sendNumber() {
        guard let typed = Int64(number.trimmingCharacters(in: .whitespaces)), let value = entry.value(forNumber: typed)
        else {
            model.controller?.notice = "\(entry.name) takes a whole number in the range shown."
            return
        }
        model.set(entry.code, to: value)
    }
}

// MARK: - Presets

private struct SavePresetSheet: View {
    @EnvironmentObject private var model: CameraMenuModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = "Preset"
    @State private var chosen: Set<NikonSettingGroup> = [.exposure, .whiteBalance, .recording, .picture, .focus, .audio]
    @State private var monitoring = true

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space16) {
            Text("Save a preset").font(DS.Typography.headlineSm)
            TextField("Name", text: $name)
            Text("Settings to include").font(DS.Typography.labelMd).foregroundStyle(Theme.inkSecondary)
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.space6) {
                    ForEach(model.groupsPresent) { group in
                        let count = changeable(in: group)
                        Toggle(isOn: Binding(
                            get: { chosen.contains(group) },
                            set: { if $0 { chosen.insert(group) } else { chosen.remove(group) } }
                        )) {
                            Text("\(group.rawValue) (\(count))")
                        }
                        .disabled(count == 0)
                    }
                }
            }
            .frame(maxHeight: 260)
            Toggle("Monitoring: LUT, assists, scopes and guides", isOn: $monitoring)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save…") {
                    dismiss()
                    model.savePreset(name: name, groups: chosen, includeMonitoring: monitoring)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.allSatisfy { changeable(in: $0) == 0 } && !monitoring)
            }
        }
        .padding(DS.Space.space24)
        .frame(width: 420)
    }

    private func changeable(in group: NikonSettingGroup) -> Int {
        model.menu.entries.filter { $0.group == group && $0.isChangeable }.count
    }
}

private struct PresetReportSheet: View {
    @EnvironmentObject private var model: CameraMenuModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let lines = model.presetReport?.lines ?? []
        let done = lines.filter(\.succeeded).count
        VStack(alignment: .leading, spacing: DS.Space.space12) {
            Text("Loaded “\(model.presetReport?.name ?? "")”").font(DS.Typography.headlineSm)
            Text("\(done) of \(lines.count) settings are as saved.")
                .font(DS.Typography.bodySm).foregroundStyle(Theme.inkSecondary)
            List(lines) { line in
                HStack {
                    Image(systemName: line.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(line.succeeded ? DS.Colors.textSuccess : Theme.warning)
                        .accessibilityLabel(line.succeeded ? "Done" : "Not set")
                    VStack(alignment: .leading) {
                        Text("\(line.name): \(line.label)")
                        Text(line.summary).font(DS.Typography.bodySm).foregroundStyle(Theme.inkSecondary)
                    }
                }
            }
            .frame(minHeight: 240)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Space.space24)
        .frame(width: 480, height: 420)
    }
}

// MARK: - Non-CPU lenses

private struct NonCPULensList: View {
    @EnvironmentObject private var model: CameraMenuModel
    @EnvironmentObject private var controller: CameraController
    @State private var number = 1
    @State private var selection: NonCPULens.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.space12) {
            // No fixedSize here: when the window measures its smallest size it offers almost no
            // width, and a fixed-height paragraph then claims one character per line, which made
            // the pane taller than the window.
            Text("Lenses without a CPU, kept on this Mac. Send one to a lens number on the camera, then choose that number on the camera, or under Lens in the camera menu.")
                .font(DS.Typography.bodySm).foregroundStyle(Theme.inkSecondary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .top, spacing: DS.Space.space16) {
                VStack(alignment: .leading, spacing: DS.Space.space8) {
                    // Plain rows rather than a selectable List: a selectable list in the split
                    // view's detail column is taken for navigation and breaks the window's layout.
                    ScrollView {
                        LazyVStack(spacing: DS.Space.space2) {
                            ForEach(model.lenses) { lens in
                                lensRow(lens, selected: lens.id == selection)
                            }
                        }
                        .padding(DS.Space.space4)
                    }
                    .background(Theme.cell, in: RoundedRectangle(cornerRadius: DS.Radius.radiusContainer))
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.radiusContainer)
                            .strokeBorder(Theme.edge, lineWidth: Theme.hairline)
                    )
                    .overlay {
                        if model.lenses.isEmpty {
                            Text("No lenses yet")
                                .font(DS.Typography.bodySm).foregroundStyle(Theme.inkSecondary)
                        }
                    }
                    HStack(spacing: DS.Space.space8) {
                        Button {
                            let lens = NonCPULens(name: "New lens", focalLength: 50, maxAperture: 1.4)
                            model.lenses.append(lens)
                            selection = lens.id
                        } label: {
                            Label("Add Lens", systemImage: "plus")
                        }
                        Button {
                            model.lenses.removeAll { $0.id == selection }
                            selection = nil
                        } label: {
                            Label("Remove", systemImage: "minus")
                        }
                        .disabled(selection == nil)
                    }
                }
                .frame(width: 260)
                editor
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .padding(DS.Space.space16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func lensRow(_ lens: NonCPULens, selected: Bool) -> some View {
        Button {
            selection = lens.id
        } label: {
            VStack(alignment: .leading, spacing: DS.Space.space2) {
                Text(lens.name.isEmpty ? "Unnamed lens" : lens.name)
                    .font(DS.Typography.bodyMd).foregroundStyle(Theme.ink)
                Text(Self.optics(lens))
                    .font(DS.Typography.bodySm).foregroundStyle(Theme.inkSecondary).monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DS.Space.space8)
            .padding(.vertical, DS.Space.space6)
            .background(
                selected ? DS.Colors.bgAccentSubtle : Color.clear,
                in: RoundedRectangle(cornerRadius: DS.Radius.radiusControl))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var editor: some View {
        if let id = selection, let lens = model.lenses.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: DS.Space.space12) {
                Text("Lens").font(DS.Typography.labelMd).foregroundStyle(Theme.inkSecondary)
                Grid(alignment: .leading, horizontalSpacing: DS.Space.space12, verticalSpacing: DS.Space.space8) {
                    GridRow {
                        Text("Name").font(DS.Typography.bodyMd).foregroundStyle(Theme.ink)
                            .lineLimit(1).fixedSize()
                        TextField("Name", text: field(lens, \.name))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                    }
                    GridRow {
                        Text("Focal length").font(DS.Typography.bodyMd).foregroundStyle(Theme.ink)
                            .lineLimit(1).fixedSize()
                        HStack(spacing: DS.Space.space6) {
                            TextField("mm", value: field(lens, \.focalLength), format: .number)
                                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                                .frame(width: 90)
                            Text("mm").font(DS.Typography.bodySm).foregroundStyle(Theme.inkSecondary)
                        }
                    }
                    GridRow {
                        Text("Maximum aperture").font(DS.Typography.bodyMd).foregroundStyle(Theme.ink)
                            .lineLimit(1).fixedSize()
                        HStack(spacing: DS.Space.space6) {
                            Text("f/").font(DS.Typography.bodySm).foregroundStyle(Theme.inkSecondary)
                            TextField("f/", value: field(lens, \.maxAperture), format: .number)
                                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                                .frame(width: 90)
                        }
                    }
                }
                Divider().overlay(Theme.seam)
                Text("Camera").font(DS.Typography.labelMd).foregroundStyle(Theme.inkSecondary)
                HStack(spacing: DS.Space.space12) {
                    Stepper("Lens number \(number)", value: $number, in: 1...20)
                        .fixedSize()
                    Button("Send to Camera") {
                        if let current = model.lenses.first(where: { $0.id == id }) { model.send(current, toNumber: number) }
                    }
                    .disabled(!controller.isConnected)
                    .help("Writes the lens number, then the focal length, aperture and name stored under it.")
                }
                Text(controller.isConnected
                     ? "Parameters unverified on a real ZR. Each value is checked against the camera's own list before anything is sent."
                     : "Connect to the camera to send.")
                    .font(DS.Typography.labelSm).foregroundStyle(Theme.inkSecondary)
                    .lineLimit(3)
            }
            .padding(DS.Space.space16)
            .background(Theme.cell, in: RoundedRectangle(cornerRadius: DS.Radius.radiusContainer))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.radiusContainer)
                    .strokeBorder(Theme.edge, lineWidth: Theme.hairline)
            )
        } else {
            Text(model.lenses.isEmpty ? "Add a lens to describe it here." : "Choose a lens to change it or send it to the camera.")
                .font(DS.Typography.bodyMd).foregroundStyle(Theme.inkSecondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    /// One field of a stored lens, found by id so a removed lens never leaves a stale index.
    private func field<Value>(_ lens: NonCPULens, _ path: WritableKeyPath<NonCPULens, Value>) -> Binding<Value> {
        let id = lens.id, fallback = lens[keyPath: path]
        return Binding(
            get: { model.lenses.first { $0.id == id }?[keyPath: path] ?? fallback },
            set: { value in
                guard let index = model.lenses.firstIndex(where: { $0.id == id }) else { return }
                model.lenses[index][keyPath: path] = value
            })
    }

    static func optics(_ lens: NonCPULens) -> String {
        let focal = lens.focalLength == lens.focalLength.rounded()
            ? String(Int(lens.focalLength)) : String(format: "%.1f", lens.focalLength)
        return "\(focal) mm · f/\(String(format: "%g", lens.maxAperture))"
    }
}
