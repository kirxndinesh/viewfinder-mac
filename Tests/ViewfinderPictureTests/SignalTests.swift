import Foundation
import Testing

@testable import ViewfinderPicture

@Suite("Transfer curves")
struct TransferTests {
    @Test func publishedKnownValues() {
        // BT.709: 18 % grey encodes to 1.099·0.18^0.45 − 0.099.
        #expect(abs(PictureTransfer.rec709.encode(linear: 0.18) - 0.409_007_7) < 1e-6)
        #expect(PictureTransfer.rec709.encode(linear: 1) == 1)
        // N-Log: 18 % grey = 650·(0.1875)^(1/3) / 1023, black = 650·0.0075^(1/3) / 1023.
        #expect(abs(PictureTransfer.nlog.encode(linear: 0.18) - 0.363_667_8) < 1e-6)
        #expect(abs(PictureTransfer.nlog.encode(linear: 0) - 0.124_372_6) < 1e-6)
        // N-Log's log segment: code 619 is linear 1.0.
        #expect(abs(NLogCurve.decode(619.0 / 1023) - 1) < 1e-12)
        // HLG: diffuse white (linear 1) sits on the BT.2408 75 % signal.
        #expect(abs(PictureTransfer.hlg.encode(linear: 1) - 0.75) < 1e-12)
        // Log3G10: 18 % grey encodes to one third.
        #expect(abs(PictureTransfer.log3G10.encode(linear: 0.18) - 1.0 / 3) < 1e-6)
    }

    @Test func roundTripsInsideEachCurve() {
        for transfer in PictureTransfer.allCases {
            for step in 1...200 {
                let linear = transfer.peakLinear * Double(step) / 210
                let back = transfer.decode(encoded: transfer.encode(linear: linear))
                #expect(abs(back - linear) <= 1e-9 * max(1, linear), "\(transfer) at \(linear)")
            }
            for step in 0...255 {
                let code = Double(step) / 255
                let linear = transfer.decode(encoded: code)
                guard linear > 0 else { continue }  // codes under paper black clamp to 0
                #expect(abs(transfer.encode(linear: linear) - code) < 1e-8, "\(transfer) at \(step)")
            }
        }
    }

    @Test func clampsOutOfRangeInput() {
        for transfer in PictureTransfer.allCases {
            #expect(transfer.encode(linear: -1) == transfer.encode(linear: 0))
            #expect(transfer.decode(encoded: 2) == transfer.decode(encoded: 1))
            #expect(transfer.decode(encoded: -1) >= 0)
            #expect(transfer.encode(linear: 1e9) <= 1)
        }
        #expect(PictureTransfer.rec709.stops(encoded: 0) == -.infinity)
        #expect(abs(PictureTransfer.nlog.stops(encoded: PictureTransfer.nlog.middleGrayEncoded)) < 1e-9)
    }

    @Test func labels() {
        #expect(PictureTransfer.allCases.map(\.label) == ["Rec.709", "HLG", "N-Log", "Log3G10"])
        #expect(abs(PictureTransfer.nlog.middleGrayPaperIRE - 36.366_777) < 1e-5)
    }
}

@Suite("Level axes")
struct LevelTests {
    @Test func waveformAxisEndsAndGrey() {
        for transfer in PictureTransfer.allCases {
            let axis = LevelAxis(transfer: transfer, clipByte: 255)
            #expect(axis.table.count == 256)
            #expect(axis.table[0] == 0)
            #expect(axis.table[255] == 100)
            #expect(zip(axis.table, axis.table.dropFirst()).allSatisfy { $0 <= $1 }, "\(transfer)")
            let grey = transfer.middleGrayEncoded
            #expect(abs(LevelAxis.ire(grey, transfer: transfer, clipByte: 255) - grey * 100) < 1e-9)
        }
        // N-Log paper black (code 32 after rounding) and everything under it reads 0.
        let nlog = LevelAxis(transfer: .nlog, clipByte: 255)
        #expect(nlog.table[32] == 0)
        #expect(nlog.table[33] > 0)
        #expect(LevelAxis.table(for: .nlog, clipByte: 255) == nlog.table)
    }

    @Test func histogramRemapKeepsTotal() {
        var bins = [Int](repeating: 0, count: 256)
        for code in 0..<256 { bins[code] = code % 7 + 1 }
        let axis = LevelAxis(transfer: .nlog, clipByte: 255)
        let remapped = axis.remapHistogram(bins)
        #expect(remapped.reduce(0, +) == bins.reduce(0, +))
        // Everything at or below N-Log black lands in bucket 0.
        #expect(remapped[0] == bins[0...32].reduce(0, +))
    }

    @Test func monitorPercentAndCodeAreInverse() {
        for transfer in PictureTransfer.allCases {
            for percent in stride(from: 1.0, through: 99.0, by: 7) {
                let code = LevelScale.code(monitorPercent: percent, transfer: transfer, clipByte: 255)
                let back = LevelScale.monitorPercent(code, transfer: transfer, clipByte: 255)
                #expect(abs(back - percent) < 1e-9, "\(transfer) \(percent)")
            }
        }
    }

    @Test func zebraHighlightStopsAtTheClipShelf() {
        for transfer in PictureTransfer.allCases {
            // 99 and 100 name codes above the shelf (255 − 7), so they start at the shelf.
            #expect(LevelScale.zebraHighlightCode(monitorPercent: 99, transfer: transfer, clipByte: 255) == 248.0 / 255)
            #expect(LevelScale.zebraHighlightCode(monitorPercent: 100, transfer: transfer, clipByte: 255) == 248.0 / 255)
            let ninety = LevelScale.zebraHighlightCode(monitorPercent: 90, transfer: transfer, clipByte: 255)
            #expect(abs(ninety - 0.9) < 1e-9)
        }
        // A lower ceiling reaches into the headroom above 100.
        let headroom = LevelScale.zebraHighlightCode(monitorPercent: 104, transfer: .nlog, clipByte: 234)
        #expect(headroom > 234.0 / 255 && headroom < 1)
    }

    @Test func zebraMidtoneBand() {
        let codes = ZebraCodes(highlightIRE: 95, midtoneIRE: 55, transfer: .rec709, clipByte: 255)
        #expect(abs(codes.highlight! - 0.95) < 1e-9)
        #expect(abs(codes.midtoneLower! - 0.50) < 1e-9)
        #expect(abs(codes.midtoneUpper! - 0.60) < 1e-9)
        let off = ZebraCodes(highlightIRE: nil, midtoneIRE: nil, transfer: .nlog, clipByte: 255)
        #expect(off.highlight == nil && off.midtoneLower == nil && off.midtoneUpper == nil)
    }

    /// The table in docs/picture-parity.md §3: the app's levels at clipByte 255, as 8-bit codes.
    @Test func zebraCodeTableAtFullCeiling() {
        let highlight: [(Double, Double)] = [(99, 248), (95, 242.25), (90, 229.5), (80, 204), (70, 178.5)]
        for transfer in PictureTransfer.allCases {
            for (level, code) in highlight {
                let codes = ZebraCodes(highlightIRE: level, midtoneIRE: 55, transfer: transfer, clipByte: 255)
                #expect(abs(codes.highlight! * 255 - code) < 1e-9, "\(transfer) \(level)")
                #expect(abs(codes.midtoneLower! * 255 - 127.5) < 1e-9, "\(transfer)")
                #expect(abs(codes.midtoneUpper! * 255 - 153) < 1e-9, "\(transfer)")
            }
        }
    }
}

@Suite("Options")
struct OptionTests {
    @Test func savedRawValuesAndOrder() throws {
        #expect(PeakingColour.allCases.map(\.rawValue) == ["White", "Blue", "Red", "Green"])
        #expect(PeakingSensitivity.allCases.map(\.rawValue) == ["Low", "Med", "High"])
        #expect(FalseColourScale.allCases.map(\.rawValue) == ["SceneStops", "CineStop", "IRE", "Limits"])
        #expect(CreativeLook.allCases.map(\.rawValue) == ["Mono", "Contrast", "Warm", "Cool"])
        struct Saved: Codable { var color: PeakingColour; var sense: PeakingSensitivity; var scale: FalseColourScale }
        let json = Data(#"{"color":"Green","sense":"Med","scale":"CineStop"}"#.utf8)
        let saved = try JSONDecoder().decode(Saved.self, from: json)
        #expect(saved.color == .green && saved.sense == .medium && saved.scale == .stops)
    }

    @Test func sampleInterval() {
        #expect(ScopeTap.sampleInterval(activeScopeCount: 1) == 1.0 / 25)
        #expect(ScopeTap.sampleInterval(activeScopeCount: 2) == 1.0 / 25)
        #expect(ScopeTap.sampleInterval(activeScopeCount: 3) == 1.0 / 10)
        #expect(ScopeTap.sampleInterval(activeScopeCount: 4) == 1.0 / 10)
    }
}
