import SwiftUI

/// View > Customize Layout: order and show or hide the exposure strip's menus and the inspector's
/// panels, and save the arrangement by name. Every row can be moved with its arrow buttons as
/// well as by dragging.
struct LayoutWindow: View {
    @EnvironmentObject private var controller: CameraController
    @EnvironmentObject private var layout: LayoutStore
    @State private var name = ""

    /// A list row round a 24-point arrow button, so every row shows without scrolling.
    private static let rowHeight: CGFloat = 34

    var body: some View {
        Form {
            Section {
                List {
                    ForEach(layout.current.strip) { item in
                        row(
                            item.label, shown: !layout.current.hiddenStrip.contains(item),
                            toggle: { toggle(&layout.current.hiddenStrip, item) },
                            up: { layout.current.strip = ScreenLayout.moved(layout.current.strip, item, by: -1) },
                            down: { layout.current.strip = ScreenLayout.moved(layout.current.strip, item, by: 1) },
                            first: item == layout.current.strip.first, last: item == layout.current.strip.last)
                    }
                    .onMove { layout.current.strip.move(fromOffsets: $0, toOffset: $1) }
                }
                .frame(height: CGFloat(StripItem.allCases.count) * Self.rowHeight)
            } header: {
                Text("Exposure strip, left to right")
            } footer: {
                Text("Photo mode has its own strip and keeps its order.")
                    .font(DS.Typography.labelSm).foregroundStyle(Theme.inkSecondary)
            }

            Section("Inspector panels, top to bottom") {
                Toggle("Show the inspector", isOn: $controller.sidebarVisible)
                List {
                    ForEach(layout.current.panels) { panel in
                        row(
                            panel.label, shown: !layout.current.hiddenPanels.contains(panel),
                            toggle: { toggle(&layout.current.hiddenPanels, panel) },
                            up: { layout.current.panels = ScreenLayout.moved(layout.current.panels, panel, by: -1) },
                            down: { layout.current.panels = ScreenLayout.moved(layout.current.panels, panel, by: 1) },
                            first: panel == layout.current.panels.first, last: panel == layout.current.panels.last)
                    }
                    .onMove { layout.current.panels.move(fromOffsets: $0, toOffset: $1) }
                }
                .frame(height: CGFloat(InspectorPanel.allCases.count) * Self.rowHeight)
            }

            Section("Saved layouts") {
                HStack {
                    TextField("Name", text: $name, prompt: Text("Handheld, Studio…"))
                        .onSubmit(save)
                    Button("Save Current Layout", action: save)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if layout.saved.isEmpty {
                    Text("Saved layouts appear in View > Layouts.")
                        .foregroundStyle(Theme.inkSecondary)
                }
                ForEach(layout.saved) { named in
                    HStack {
                        Text(named.name)
                        Spacer()
                        Button("Use") { layout.apply(named, to: controller) }
                        Button("Delete", role: .destructive) { layout.delete(named.name) }
                    }
                }
                Button("Back to the Standard Layout") {
                    layout.reset()
                    controller.sidebarVisible = true
                }
            }
        }
        .formStyle(.grouped)
        .preferredColorScheme(.dark)
    }

    private func save() {
        layout.save(as: name, inspectorVisible: controller.sidebarVisible)
        name = ""
    }

    private func toggle<T: Hashable>(_ set: inout Set<T>, _ item: T) {
        if set.contains(item) { set.remove(item) } else { set.insert(item) }
    }

    /// A full-size target round a small chevron.
    private func arrow(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .frame(width: DS.Space.space24, height: DS.Space.space24)
            .contentShape(Rectangle())
    }

    private func row(
        _ title: String, shown: Bool, toggle: @escaping () -> Void, up: @escaping () -> Void,
        down: @escaping () -> Void, first: Bool, last: Bool
    ) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { shown }, set: { _ in toggle() }))
            Spacer()
            Button(action: up) { arrow("chevron.up") }
                .buttonStyle(.borderless).disabled(first).accessibilityLabel("Move \(title) up")
            Button(action: down) { arrow("chevron.down") }
                .buttonStyle(.borderless).disabled(last).accessibilityLabel("Move \(title) down")
        }
    }
}
