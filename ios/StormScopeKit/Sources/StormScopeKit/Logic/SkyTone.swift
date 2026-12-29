import Foundation

/// The weather outside as one colour, for the buttons of My day. It repeats what the picture shows and the words say;
/// it is never the only sign of anything, and no colour of it means "safe". Red is not among them: red is kept for
/// weather that gets in the way of a plan.
public enum SkyTone: String, Sendable, CaseIterable {
    case sun, cloud, fog, rain, snow, storm, night, unknown

    /// What is falling comes first, then fog, then the light. Without a forecast it is a plain grey, not a sky.
    public init(known: Bool, storm: Bool, snowOrIce: Bool, rain: Bool, fog: Bool, light: Bool, cloud: Double) {
        if !known {
            self = .unknown
        } else if storm {
            self = .storm
        } else if snowOrIce {
            self = .snow
        } else if rain {
            self = .rain
        } else if fog {
            self = .fog
        } else if !light {
            self = .night
        } else {
            self = cloud >= 0.8 ? .cloud : .sun
        }
    }

    /// The button's colour, 0xRRGGBB. The same in light and dark mode.
    public var fill: UInt {
        switch self {
        case .sun: 0xF2BE4A
        case .cloud: 0x5B7083
        case .fog: 0xAEBAC3
        case .rain: 0x0F7280
        case .snow: 0xA3D2EC
        case .storm: 0x7354B0
        case .night: 0x4A5FB0
        case .unknown: 0x6C6F75
        }
    }

    /// The colour of the words on it.
    public var ink: UInt {
        switch self {
        case .sun, .fog, .snow: 0x14181D
        case .cloud, .rain, .storm, .night, .unknown: 0xFFFFFF
        }
    }
}
