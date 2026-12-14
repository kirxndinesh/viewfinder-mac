import SwiftUI
import ViewfinderNikon

// The camera lists frame size and rate as one value (MovScreenSize). These menus split it the way
// the camera's own menu reads: a size, then a rate. Each item writes one value the camera listed,
// exactly as listed, so no unlisted pair is ever sent. The tile pages and the Recording panel
// share them.

/// Each frame size the camera lists for its codec, once. Picking one keeps the current rate where
/// that size offers it, otherwise the nearest rate it does offer.
struct FrameSizeMenuItems: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        let formats = controller.recordingFormats
        let current = controller.readings.screenSize
        if formats.listed.isEmpty { Text("Waiting for the camera…") }
        ForEach(formats.sizes, id: \.raw) { size in
            Button {
                controller.setFrameSize(size)
            } label: {
                let title = [size.resolutionLabel, size.cropLabel].compactMap { $0 }.joined(separator: " · ")
                if size.width == current?.width && size.height == current?.height {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }
        }
    }
}

/// Every rate the camera lists for its codec, grouped by frame size with the current size first.
/// A rate under another size switches to that size too.
struct FrameRateMenuItems: View {
    @EnvironmentObject private var controller: CameraController

    var body: some View {
        let formats = controller.recordingFormats
        let current = controller.readings.screenSize
        if formats.listed.isEmpty { Text("Waiting for the camera…") }
        ForEach(formats.rateGroups(current: current)) { group in
            Section(group.size.resolutionLabel) {
                ForEach(group.rates, id: \.raw) { value in
                    Button {
                        controller.setFormat(raw: value.raw)
                    } label: {
                        let title = formats.rateLabel(value)
                        if value.raw == current?.raw {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            }
        }
    }
}
