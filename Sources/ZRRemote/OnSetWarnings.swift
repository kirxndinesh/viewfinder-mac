import Foundation
import ViewfinderNikon

// The warnings bar: things that stop a take, read from what the camera reports. Each warning
// comes from a signal the camera sends with a published meaning (storage info, the StoreFull
// event, battery bars, the record command's answer). The overheat warning stays out: which bit
// of the camera's warning status means heat isn't published, so it isn't guessed.

struct OnSetWarning: Identifiable, Equatable {
    enum Kind: String {
        case noCard, cardFull, cardLow, batteryLow, recordRefused, camera
    }

    let kind: Kind
    let text: String
    let detail: String
    var id: String { kind.rawValue + "|" + text }

    var symbol: String {
        switch kind {
        case .noCard, .cardFull, .cardLow: "sdcard"
        case .batteryLow: "battery.25percent"
        case .recordRefused: "record.circle"
        case .camera: "exclamationmark.triangle"
        }
    }
}

enum OnSetWarnings {
    struct Card: Equatable {
        var slot: Int
        var freeBytes: UInt64
        var capacityBytes: UInt64
        /// Recording time left at the current format, when it can be estimated.
        var minutesLeft: Int?
        /// The camera sent StoreFull for this card and no later reading showed room.
        var reportedFull: Bool
    }

    struct Inputs: Equatable {
        var connected = true
        /// Storage has been read at least once, so an empty list means no card.
        var cardsRead = true
        var cards: [Card] = []
        var battery: NikonBattery?
        var onExternalPower: Bool?
        var recordRefused = false
        var isRecording: Bool?
        var cameraWarningBits: UInt64?
    }

    /// Under this many minutes a card is low.
    static let lowMinutes = 10
    /// Under this a card counts as full, whatever the camera says.
    static let fullBytes: UInt64 = 50_000_000

    static func evaluate(_ i: Inputs) -> [OnSetWarning] {
        guard i.connected else { return [] }
        var out: [OnSetWarning] = []
        if i.cardsRead && i.cards.isEmpty {
            out.append(.init(kind: .noCard, text: "No card", detail: "The camera reports no card, so it can't record."))
        }
        for card in i.cards {
            let name = i.cards.count > 1 || card.slot > 0 ? "Card \(card.slot)" : "Card"
            if card.reportedFull || card.freeBytes < fullBytes {
                out.append(.init(kind: .cardFull, text: "\(name) full", detail: "The camera reports \(name.lowercased()) full."))
            } else if let minutes = card.minutesLeft, minutes < lowMinutes {
                out.append(
                    .init(
                        kind: .cardLow, text: "\(name): about \(max(minutes, 0)) min left",
                        detail: "An estimate at the current format."))
            } else if card.capacityBytes > 0, Double(card.freeBytes) / Double(card.capacityBytes) < 0.03 {
                out.append(.init(kind: .cardLow, text: "\(name) almost full", detail: "Less than 3% free."))
            }
        }
        if i.onExternalPower != true, let battery = i.battery {
            switch battery {
            case .critical:
                out.append(.init(kind: .batteryLow, text: "Battery critical", detail: "Change the battery before the next take."))
            case .bars(let bars) where bars <= 1:
                out.append(
                    .init(
                        kind: .batteryLow, text: "Battery low: \(bars) of \(NikonBattery.barCount) bars",
                        detail: "As the camera's gauge shows it."))
            default:
                break
            }
        }
        if i.recordRefused && i.isRecording != true {
            out.append(
                .init(
                    kind: .recordRefused, text: "Recording was refused",
                    detail: "The camera said no to Record. A full card, a lock or a setting on the body can block it."))
        }
        if let bits = i.cameraWarningBits, bits != 0 {
            out.append(
                .init(
                    kind: .camera, text: String(format: "Camera warning 0x%llX", bits),
                    detail: "Nikon doesn't publish what these bits mean. Check the camera's screen."))
        }
        return out
    }
}

extension CameraController {
    var onSetWarnings: [OnSetWarning] {
        OnSetWarnings.evaluate(
            .init(
                connected: isConnected, cardsRead: cardsRead,
                cards: cards.map { card in
                    .init(
                        slot: card.slot, freeBytes: card.info.freeSpaceInBytes,
                        capacityBytes: card.info.maxCapacity,
                        minutesLeft: recordMinutes(freeBytes: card.info.freeSpaceInBytes),
                        reportedFull: fullStorageIDs.contains(card.storageID))
                },
                battery: readings.battery, onExternalPower: readings.onExternalPower,
                recordRefused: recordRefused, isRecording: isRecording,
                cameraWarningBits: readings.warningBits))
    }
}
