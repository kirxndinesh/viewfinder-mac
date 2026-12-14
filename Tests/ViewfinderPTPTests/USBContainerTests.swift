import Foundation
import Testing
@testable import ViewfinderPTP

// Byte fixtures for the USB container codec. These check the codec, not a camera: the USB-C path
// is untested on a cable.

@Suite("PTP over USB containers")
struct USBContainerTests {
    @Test func commandContainerLayout() {
        let bytes = PTPUSBContainer.command(PTPRequest(.getDevicePropValue, [0x5011]), transactionID: 7)
        #expect(Array(bytes) == [
            0x10, 0, 0, 0,   // length 16
            0x01, 0,         // command
            0x15, 0x10,      // 0x1015
            0x07, 0, 0, 0,   // transaction 7
            0x11, 0x50, 0, 0,
        ])
    }

    @Test func responseFoundByShapeInEitherOrder() throws {
        let response = Data([0x10, 0, 0, 0, 0x03, 0, 0x01, 0x20, 0x09, 0, 0, 0, 0x2A, 0, 0, 0])
        let dataset = Data([0xAA, 0xBB, 0xCC])
        let a = try PTPUSBContainer.result(for: .getDeviceInfo, dataset, response)
        let b = try PTPUSBContainer.result(for: .getDeviceInfo, response, dataset)
        for result in [a, b] {
            #expect(result.response == .ok)
            #expect(result.parameters == [42])
            #expect(result.data == dataset)
        }
    }

    @Test func dataHeaderStrippedOnlyWhenEveryFieldAgrees() throws {
        let response = Data([0x0C, 0, 0, 0, 0x03, 0, 0x01, 0x20, 0x05, 0, 0, 0])
        let wrapped = Data([0x0E, 0, 0, 0, 0x02, 0, 0x01, 0x10, 0x05, 0, 0, 0, 0xDE, 0xAD])
        #expect(try PTPUSBContainer.result(for: .getDeviceInfo, wrapped, response).data == Data([0xDE, 0xAD]))
        // Same bytes for another operation: the header does not match, so nothing is cut.
        #expect(try PTPUSBContainer.result(for: .getStorageIDs, wrapped, response).data == wrapped)
        // A wrong transaction ID also leaves the data whole.
        let otherTransaction = Data([0x0C, 0, 0, 0, 0x03, 0, 0x01, 0x20, 0x06, 0, 0, 0])
        #expect(try PTPUSBContainer.result(for: .getDeviceInfo, wrapped, otherTransaction).data == wrapped)
    }

    @Test func eventContainer() throws {
        let bytes = Data([0x10, 0, 0, 0, 0x04, 0, 0x06, 0x40, 0, 0, 0, 0, 0xAA, 0xD1, 0, 0])
        let event = try PTPUSBContainer.event(bytes)
        #expect(event.code == .devicePropChanged)
        #expect(event.parameters == [0xD1AA])
    }

    @Test func malformedContainersAreRefused() {
        #expect(throws: PTPUSBContainer.DecodeError.self) { try PTPUSBContainer.parse(Data([1, 2, 3])) }
        // Declared longer than the bytes.
        #expect(throws: PTPUSBContainer.DecodeError.self) {
            try PTPUSBContainer.parse(Data([0x20, 0, 0, 0, 0x03, 0, 0x01, 0x20, 0, 0, 0, 0]))
        }
        // Neither blob is a response.
        #expect(throws: PTPUSBContainer.DecodeError.self) {
            try PTPUSBContainer.result(for: .getDeviceInfo, Data([1, 2]), Data([3, 4]))
        }
    }
}
