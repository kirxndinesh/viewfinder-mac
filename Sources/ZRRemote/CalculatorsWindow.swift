import SwiftUI
import ViewfinderNikon

// Camera > Calculators: depth of field, exposure, flicker-free shutter, recording time, crop
// factor, panning speed and lens coverage. The arithmetic is `ShootingMath` (tested); the ZR's
// image areas come from Nikon's published specifications. "Use Camera Values" fills in what the
// connected camera reports.

enum Calculator: String, CaseIterable, Identifiable {
    case depthOfField = "Depth of field"
    case exposure = "Exposure"
    case flicker = "Flicker-free shutter"
    case recordingTime = "Recording time"
    case crop = "Crop factor"
    case panning = "Panning speed"
    case coverage = "Lens coverage"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .depthOfField: "camera.metering.center.weighted"
        case .exposure: "camera.aperture"
        case .flicker: "lightbulb"
        case .recordingTime: "sdcard"
        case .crop: "crop"
        case .panning: "arrow.left.and.right"
        case .coverage: "circle.dashed"
        }
    }
}

@MainActor
final class CalculatorInputs: ObservableObject {
    @Published var area: ZRImageArea = .fxVideo
    @Published var focalLength = 50.0
    @Published var aperture = 2.8
    @Published var distanceMetres = 3.0
    @Published var useStandardCoC = true
    @Published var circleOfConfusion = 0.029
    @Published var fps = 24.0
    @Published var shutterAngle = 180.0
    @Published var iso = 800.0
    @Published var ndStops = 0.0
    @Published var newAperture = 4.0
    @Published var newISO = 800.0
    @Published var newNDStops = 0.0
    @Published var mainsHertz = 50.0
    @Published var cardGigabytes = 128.0
    @Published var megabitsPerSecond = 800.0
    @Published var plannedMinutes = 30.0
    @Published var secondsToCross = 7.0
    @Published var imageCircle = 43.3
    @Published var filledFrom: String?

    var coc: Double { useStandardCoC ? ShootingMath.circleOfConfusion(for: area) : circleOfConfusion }

    /// Fills in what the camera reports; leaves the rest.
    func fill(from c: CameraController) {
        var used: [String] = []
        if let f = c.readings.focalLength, f > 0 { focalLength = f; used.append("focal length") }
        if let text = c.readings.fNumber, let n = Double(text.replacingOccurrences(of: "f/", with: "")) {
            aperture = n
            newAperture = n
            used.append("aperture")
        }
        if let size = c.readings.screenSize, size.framesPerSecond > 0 {
            fps = size.exactFramesPerSecond
            area = ZRImageArea.forRecording(width: size.width, height: size.height, dx: false)
            used.append("frame rate")
            if let type = c.readings.fileType, let mbps = RecordTimeEstimate.bitrateMbps(fileType: type, screenSize: size) {
                megabitsPerSecond = (mbps * 10).rounded() / 10
                used.append("bitrate (estimate)")
            }
        }
        if let iso = Double(c.isoLabel.filter(\.isNumber)), iso > 0 {
            self.iso = iso
            newISO = iso
            used.append("ISO")
        }
        if let shutter = c.shutterLabel {
            if shutter.hasSuffix("°"), let angle = Double(shutter.dropLast()) {
                shutterAngle = angle
                used.append("shutter")
            } else if shutter.hasPrefix("1/"), let d = Double(shutter.dropFirst(2)), d > 0 {
                shutterAngle = ShootingMath.shutterAngle(seconds: 1 / d, framesPerSecond: fps)
                used.append("shutter")
            }
        }
        // The card with the most room: a full card in one slot shouldn't read as no time left.
        if let index = c.cards.indices.max(by: { c.cards[$0].info.freeSpaceInBytes < c.cards[$1].info.freeSpaceInBytes }) {
            let card = c.cards[index]
            cardGigabytes = (Double(card.info.freeSpaceInBytes) / 1e9 * 10).rounded() / 10
            used.append(c.cards.count > 1 ? "free space on card \(card.slot)" : "free card space")
        }
        filledFrom = used.isEmpty ? "The camera hasn't reported these values yet." : "From the camera: " + used.joined(separator: ", ") + "."
    }
}

struct CalculatorsWindow: View {
    @EnvironmentObject private var controller: CameraController
    @StateObject private var inputs = CalculatorInputs()
    @State private var selection: Calculator? = .depthOfField

    var body: some View {
        NavigationSplitView {
            List(Calculator.allCases, selection: $selection) { calc in
                Label(calc.rawValue, systemImage: calc.symbol).tag(calc)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            Form {
                if let selection { detail(selection) }
                Section {
                    HStack {
                        Button("Use Camera Values") { inputs.fill(from: controller) }
                            .disabled(!controller.isConnected)
                        if let note = inputs.filledFrom {
                            Text(note).font(DS.Typography.labelSm).foregroundStyle(Theme.inkSecondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func detail(_ calc: Calculator) -> some View {
        switch calc {
        case .depthOfField: depthOfField
        case .exposure: exposure
        case .flicker: flicker
        case .recordingTime: recordingTime
        case .crop: crop
        case .panning: panning
        case .coverage: coverage
        }
    }

    // MARK: Calculators

    private var areaPicker: some View {
        Picker("Image area", selection: $inputs.area) {
            ForEach(ZRImageArea.allCases) { area in
                Text(area.label).tag(area)
            }
        }
    }

    private var depthOfField: some View {
        Section {
            areaPicker
            number("Focal length", $inputs.focalLength, unit: "mm")
            number("Aperture", $inputs.aperture, unit: "f-number")
            number("Focus distance", $inputs.distanceMetres, unit: "m")
            Toggle("Standard circle of confusion (diagonal ÷ 1500)", isOn: $inputs.useStandardCoC)
            if !inputs.useStandardCoC {
                number("Circle of confusion", $inputs.circleOfConfusion, unit: "mm", digits: 4)
            }
            if let dof = ShootingMath.depthOfField(
                focalLength: inputs.focalLength, aperture: inputs.aperture,
                distance: inputs.distanceMetres * 1000, circleOfConfusion: inputs.coc)
            {
                result("Near limit", metres(dof.near))
                result("Far limit", dof.far.map(metres) ?? "Infinity")
                result("Total", dof.total.map(metres) ?? "Infinite")
                result("Hyperfocal distance", metres(dof.hyperfocal))
                result("Circle of confusion used", String(format: "%.3f mm", inputs.coc))
            } else {
                Text("Focus distance must be longer than the focal length.").foregroundStyle(Theme.inkSecondary)
            }
        } header: {
            Text("Depth of field")
        } footer: {
            Text("Thin-lens formulas, distances from the sensor. Treat the limits as a guide: what looks sharp depends on the screen and the viewer.")
        }
    }

    private var exposure: some View {
        Group {
            Section("Now") {
                number("Frame rate", $inputs.fps, unit: "fps", digits: 3)
                number("Shutter angle", $inputs.shutterAngle, unit: "°")
                result("Shutter speed", speed(ShootingMath.seconds(shutterAngle: inputs.shutterAngle, framesPerSecond: inputs.fps)))
                number("Aperture", $inputs.aperture, unit: "f-number")
                number("ISO", $inputs.iso, unit: "", digits: 0)
                number("ND", $inputs.ndStops, unit: "stops")
                result(
                    "Exposure value",
                    String(format: "EV %.1f at ISO 100", ShootingMath.exposureValue(
                        aperture: inputs.aperture,
                        seconds: ShootingMath.seconds(shutterAngle: inputs.shutterAngle, framesPerSecond: inputs.fps),
                        iso: inputs.iso, ndStops: inputs.ndStops)))
            }
            Section {
                number("New aperture", $inputs.newAperture, unit: "f-number")
                number("New ISO", $inputs.newISO, unit: "", digits: 0)
                number("New ND", $inputs.newNDStops, unit: "stops")
                let seconds = ShootingMath.equivalentSeconds(
                    seconds: ShootingMath.seconds(shutterAngle: inputs.shutterAngle, framesPerSecond: inputs.fps),
                    aperture: inputs.aperture, iso: inputs.iso, ndStops: inputs.ndStops,
                    toAperture: inputs.newAperture, iso: inputs.newISO, ndStops: inputs.newNDStops)
                let angle = ShootingMath.shutterAngle(seconds: seconds, framesPerSecond: inputs.fps)
                result("Same exposure at", speed(seconds) + String(format: " (%.1f°)", angle))
                if angle > 360 {
                    Text("Longer than one frame: open the iris, raise ISO or take ND out instead.")
                        .foregroundStyle(Theme.warning)
                }
            } header: {
                Text("Keep the exposure")
            } footer: {
                Text("ND density converts to stops at 0.3 per stop (ND 0.9 = 3 stops).")
            }
        }
    }

    private var flicker: some View {
        Section {
            Picker("Mains frequency", selection: $inputs.mainsHertz) {
                Text("50 Hz").tag(50.0)
                Text("60 Hz").tag(60.0)
            }
            .pickerStyle(.segmented)
            number("Frame rate", $inputs.fps, unit: "fps", digits: 3)
            let angles = ShootingMath.flickerFreeAngles(framesPerSecond: inputs.fps, mainsHertz: inputs.mainsHertz)
            result("Safe shutter angles", angles.isEmpty ? "None at this frame rate" : angles.map { String(format: "%.1f°", $0) }.joined(separator: ", "))
            result(
                "Safe shutter speeds",
                ShootingMath.flickerFreeSeconds(mainsHertz: inputs.mainsHertz, longest: 1 / max(inputs.fps, 1))
                    .map(speed).joined(separator: ", "))
            let current = ShootingMath.seconds(shutterAngle: inputs.shutterAngle, framesPerSecond: inputs.fps)
            result(
                "Current \(String(format: "%.1f°", inputs.shutterAngle))",
                ShootingMath.isFlickerFree(seconds: current, mainsHertz: inputs.mainsHertz) ? "Flicker-free" : "May flicker")
        } header: {
            Text("Flicker-free shutter")
        } footer: {
            Text("Lights on mains pulse at twice its frequency. An exposure lasting whole pulses averages them out. LED and HMI drivers can behave differently: test on set.")
        }
    }

    private var recordingTime: some View {
        Section {
            number("Free space", $inputs.cardGigabytes, unit: "GB")
            number("Bitrate", $inputs.megabitsPerSecond, unit: "Mb/s")
            result("Recording time", minutes(ShootingMath.recordingMinutes(gigabytes: inputs.cardGigabytes, megabitsPerSecond: inputs.megabitsPerSecond)))
            number("Planned recording", $inputs.plannedMinutes, unit: "min")
            result("Space needed", String(format: "%.1f GB", ShootingMath.gigabytes(minutes: inputs.plannedMinutes, megabitsPerSecond: inputs.megabitsPerSecond)))
        } header: {
            Text("Recording time")
        } footer: {
            Text("GB as cards are sold (10⁹ bytes). Bitrates from the camera are estimates, because RAW compression varies with the picture.")
        }
    }

    private var crop: some View {
        Section {
            areaPicker
            number("Focal length", $inputs.focalLength, unit: "mm")
            number("Aperture", $inputs.aperture, unit: "f-number")
            let factor = ShootingMath.cropFactor(inputs.area)
            result("Area", String(format: "%.2f × %.2f mm", inputs.area.width, inputs.area.height))
            result("Crop factor", String(format: "%.2f× by width, %.2f× by diagonal", factor, ShootingMath.diagonalCropFactor(inputs.area)))
            result("Full-frame equivalent", String(format: "%.0f mm f/%.1f", inputs.focalLength * factor, inputs.aperture * factor))
            result("Horizontal angle of view", String(format: "%.1f°", ShootingMath.angleOfView(focalLength: inputs.focalLength, across: inputs.area.width)))
        } header: {
            Text("Crop factor")
        } footer: {
            Text("Against 36 × 24 mm full frame. The equivalent aperture compares depth of field, not exposure.")
        }
    }

    private var panning: some View {
        Section {
            areaPicker
            number("Focal length", $inputs.focalLength, unit: "mm")
            number("Frame rate", $inputs.fps, unit: "fps", digits: 3)
            number("Seconds to cross the frame at 24 fps", $inputs.secondsToCross, unit: "s")
            let speed = ShootingMath.panningDegreesPerSecond(
                focalLength: inputs.focalLength, area: inputs.area, framesPerSecond: inputs.fps,
                secondsToCross: inputs.secondsToCross)
            result("Fastest smooth pan", String(format: "%.1f° per second", speed))
            result("A 90° pan takes at least", String(format: "%.1f s", speed > 0 ? 90 / speed : 0))
        } header: {
            Text("Panning speed")
        } footer: {
            Text("A rule of thumb, not a standard: an object taking about 7 seconds to cross the frame at 24 fps avoids strobing. Set the seconds to taste.")
        }
    }

    private var coverage: some View {
        Section {
            areaPicker
            number("Lens image circle", $inputs.imageCircle, unit: "mm")
            let share = ShootingMath.coverage(imageCircle: inputs.imageCircle, area: inputs.area)
            result("Area diagonal", String(format: "%.1f mm", inputs.area.diagonal))
            result("Coverage", share >= 1 ? "Covers the area" : String(format: "Vignettes: the circle is %.0f%% of the diagonal", share * 100))
            ForEach(ZRImageArea.allCases) { area in
                let s = ShootingMath.coverage(imageCircle: inputs.imageCircle, area: area)
                result(area.label, s >= 1 ? "Covered" : "Not covered")
            }
        } header: {
            Text("Lens coverage")
        } footer: {
            Text("Compares the image circle the lens maker quotes with each area's diagonal. Corners can still soften near the edge of the circle.")
        }
    }

    // MARK: Rows

    private func number(_ title: String, _ value: Binding<Double>, unit: String, digits: Int = 2) -> some View {
        LabeledContent(title) {
            HStack(spacing: DS.Space.space6) {
                TextField(title, value: value, format: .number.precision(.fractionLength(0...digits)))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                Text(unit).foregroundStyle(Theme.inkSecondary).frame(width: 60, alignment: .leading)
            }
        }
    }

    private func result(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value).monospacedDigit().foregroundStyle(Theme.ink).textSelection(.enabled)
        }
    }

    private func metres(_ mm: Double) -> String {
        mm >= 10_000 ? String(format: "%.1f m", mm / 1000) : String(format: "%.2f m", mm / 1000)
    }

    private func speed(_ seconds: Double) -> String {
        guard seconds > 0, seconds.isFinite else { return "—" }
        return seconds >= 1 ? String(format: "%.1f s", seconds) : String(format: "1/%.0f", 1 / seconds)
    }

    private func minutes(_ value: Double) -> String {
        let total = Int(value.rounded(.down))
        return total >= 60 ? "\(total / 60) h \(total % 60) min" : "\(total) min"
    }
}
