import Testing

@testable import ZRRemote

/// Plug and play over USB-C: which camera, if any, connects by itself.
@Suite("Connect on plug-in")
struct PlugInConnectTests {
    static func camera(_ id: String) -> USBCameraEntry {
        USBCameraEntry(id: "usb:\(id)", name: "NIKON ZR", sessionReady: false, cardScanPercent: 0)
    }

    @Test func aCameraPluggedInConnects() {
        let zr = Self.camera("a")
        #expect(CameraController.cameraToConnectOnPlugIn(seen: [], attached: [zr], idle: true) == zr)
    }

    @Test func aCameraAlreadySeenWaitsForConnect() {
        // Left plugged in after Disconnect, or after a failed connect: no retry loop.
        let zr = Self.camera("a")
        #expect(CameraController.cameraToConnectOnPlugIn(seen: [zr.id], attached: [zr], idle: true) == nil)
    }

    @Test func nothingConnectsWhileBusy() {
        // Connected (over Wi-Fi or USB-C), connecting, pairing or reconnecting.
        let zr = Self.camera("a")
        #expect(CameraController.cameraToConnectOnPlugIn(seen: [], attached: [zr], idle: false) == nil)
    }

    @Test func onlyTheNewCameraConnects() {
        let old = Self.camera("a")
        let new = Self.camera("b")
        #expect(CameraController.cameraToConnectOnPlugIn(seen: [old.id], attached: [old, new], idle: true) == new)
    }

    @Test func twoAtOnceWaitForAChoice() {
        let a = Self.camera("a")
        let b = Self.camera("b")
        #expect(CameraController.cameraToConnectOnPlugIn(seen: [], attached: [a, b], idle: true) == nil)
    }

    @Test func onlyIdleAndFailedPhasesAllowIt() {
        #expect(ConnectionPhase.idle.allowsConnectOnPlugIn)
        #expect(ConnectionPhase.failed("Lost the camera").allowsConnectOnPlugIn)
        #expect(!ConnectionPhase.connected.allowsConnectOnPlugIn)
        #expect(!ConnectionPhase.connecting("Connecting…").allowsConnectOnPlugIn)
        #expect(!ConnectionPhase.reconnecting("Reconnecting…").allowsConnectOnPlugIn)
        #expect(!ConnectionPhase.pairing(pin: "4821").allowsConnectOnPlugIn)
        #expect(!ConnectionPhase.awaitingCameraConfirm(pin: nil).allowsConnectOnPlugIn)
    }
}
