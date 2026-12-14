import Foundation

// The operator's assist choices. Raw values and case order are those of OpenCine's
// `MonitorPeakingColor`, `MonitorPeakingSense` and `MonitorFalseColorSelection`, so settings the
// app saved before this module still decode and menus keep their order.

/// Focus peaking stroke colour.
public enum PeakingColour: String, CaseIterable, Codable, Sendable, Identifiable {
    case white = "White"
    case blue = "Blue"
    case red = "Red"
    case green = "Green"

    public var id: String { rawValue }

    public var rgb: (Double, Double, Double) {
        switch self {
        case .white: (246.0 / 255, 241.0 / 255, 226.0 / 255)
        case .blue: (64.0 / 255, 142.0 / 255, 1)
        case .red: (1, 72.0 / 255, 64.0 / 255)
        case .green: (74.0 / 255, 220.0 / 255, 132.0 / 255)
        }
    }
}

/// Focus peaking sensitivity: a sharpness-ratio threshold and a noise gate.
public enum PeakingSensitivity: String, CaseIterable, Codable, Sendable, Identifiable {
    case low = "Low"
    case medium = "Med"
    case high = "High"

    public var id: String { rawValue }

    /// Fine/coarse edge ratio a stroke starts at (ceiling 4).
    public var ratioThreshold: Double {
        switch self {
        case .low: 2.30
        case .medium: 2.10
        case .high: 1.90
        }
    }

    /// Coarse edge energy under which nothing paints (sensor noise).
    public var noiseGate: Double {
        switch self {
        case .low: 0.00522
        case .medium: 0.00174
        case .high: 0.00058
        }
    }
}

/// False-colour scale.
public enum FalseColourScale: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Scene stops around 18 % grey (−2…+2 zones, crush and clip).
    case sceneStops = "SceneStops"
    /// Video-mode IRE bands, labelled "Stops" in the app.
    case stops = "CineStop"
    /// Six IRE zones.
    case ire = "IRE"
    /// Shadow and highlight warnings only.
    case limits = "Limits"

    public var id: String { rawValue }

    /// The app's menu label.
    public var label: String {
        switch self {
        case .ire: "IRE"
        case .stops: "Stops"
        case .sceneStops: "Scene stops"
        case .limits: "Limits"
        }
    }

    public var usesSceneStops: Bool { self == .sceneStops }

    /// Half-width of a soft band edge: half an IRE, or a twentieth of a stop.
    public var edgeSoftness: Double { usesSceneStops ? 0.05 : 0.5 }
}

/// Zebra stripe colours.
public enum ZebraColour {
    public static let highlight = (red: 1.0, green: 1.0, blue: 1.0)
    public static let midtone = (red: 1.0, green: 0.72, blue: 0.2)
}

/// Which limits the broadcast-safe assist marks. See docs/picture-parity.md §6.
public enum BroadcastSafeRule: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Composite excursion Y′ ± C outside −20…120 IRE.
    case composite120 = "Composite120"
    /// Composite excursion Y′ ± C outside −10…110 IRE.
    case composite110 = "Composite110"
    /// EBU R103 limits with the codes read as narrow-range video (16 = 0 %, 235 = 100 %):
    /// Y′ outside −1…103 %, or R′, G′ or B′ outside −5…105 %.
    case videoLevels = "VideoLevels"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .composite120: "Composite −20…120 IRE"
        case .composite110: "Composite −10…110 IRE"
        case .videoLevels: "Video levels (EBU R103)"
        }
    }
}
