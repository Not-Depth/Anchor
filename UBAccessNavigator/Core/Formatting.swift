import Foundation

/// Distance wording used on screen and in speech.
///
/// Lengths are always "about" a value: map lengths are authored estimates and LiDAR
/// readings are approximate.
enum DistanceText {
    /// Map lengths: whole meters, e.g. "about 25 m".
    static func meters(_ value: Double) -> String {
        "about \(Int(value.rounded())) m"
    }

    /// A depth reading rounded to the tenth of a meter it is shown and spoken as.
    /// Every depth wording goes through this, so a warning's words always match its number.
    static func depthTenths(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    /// Depth readings: one decimal place, e.g. "about 1.4 m".
    static func depth(_ value: Double) -> String {
        "about \(String(format: "%.1f", depthTenths(value))) m"
    }

    /// Depth readings for speech, e.g. "1.4 meters".
    static func spokenDepth(_ value: Double) -> String {
        "\(String(format: "%.1f", depthTenths(value))) meters"
    }

    /// Half-meter distances for speech, e.g. "1 meter", "1.5 meters", "2 meters".
    static func halfMeters(_ value: Double) -> String {
        let rounded = (value * 2).rounded() / 2
        let number = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
        return rounded == 1 ? "1 meter" : "\(number) meters"
    }
}
