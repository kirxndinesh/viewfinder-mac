import Foundation
import Testing

@testable import ViewfinderPicture

// The app saves its monitor choices as one JSON value under "monitorOptions". Before this module
// the peaking and false-colour fields held OpenCine's enums; they now hold this module's. The raw
// values below are OpenCine's, written out here so the check outlives OpenCine.

@Suite("Saved monitor settings")
struct SavedSettingsTests {
    /// The fields of the app's `MonitorOptions` whose types moved to this module.
    struct MovedFields: Decodable {
        var peakingColor: PeakingColour
        var peakingSensitivity: PeakingSensitivity
        var falseColorScale: FalseColourScale
    }

    @Test func settingsSavedBeforeTheModuleStillLoad() throws {
        // A value the app wrote before the switch, as it sits in the app's preferences.
        let saved = #"{"vectorscope":false,"zebraLevel":95,"waveform":true,"lut":"nlog709","centerMark":false,"zebra":true,"frameGuide":"off","falseColorScale":"IRE","peakingColor":"Red","grid":true,"zebraMidtone":false,"peaking":true,"parade":false,"peakingSensitivity":"Low","histogram":false,"falseColor":false,"signal":"auto"}"#
        let fields = try JSONDecoder().decode(MovedFields.self, from: Data(saved.utf8))
        #expect(fields.peakingColor == .red)
        #expect(fields.peakingSensitivity == .low)
        #expect(fields.falseColourScale == .ire)
    }

    @Test(arguments: ["White", "Blue", "Red", "Green"])
    func everyPeakingColourStillLoads(_ raw: String) {
        #expect(PeakingColour(rawValue: raw) != nil)
    }

    @Test(arguments: ["Low", "Med", "High"])
    func everyPeakingSensitivityStillLoads(_ raw: String) {
        #expect(PeakingSensitivity(rawValue: raw) != nil)
    }

    @Test(arguments: ["SceneStops", "CineStop", "IRE", "Limits"])
    func everyFalseColourScaleStillLoads(_ raw: String) {
        #expect(FalseColourScale(rawValue: raw) != nil)
    }
}

private extension SavedSettingsTests.MovedFields {
    var falseColourScale: FalseColourScale { falseColorScale }
}
