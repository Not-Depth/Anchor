import Foundation

/// One GPS reading: where the phone thinks it is, and how sure it is.
struct LocationReading: Equatable {
    var position: LatLon
    /// The radius in meters the true position is probably within (Core Location's
    /// `horizontalAccuracy`). Negative means the reading is invalid.
    var accuracy: Double
}

/// Cleans up GPS readings: drops bad ones and smooths the rest.
///
/// - A reading is dropped if its accuracy is negative (invalid) or worse than 20 m.
/// - The position is the average of the last 4 good readings, weighted by 1 / accuracy²,
///   so one precise reading outweighs several vague ones.
struct LocationFilter {
    static let maximumAccuracy = 20.0
    static let window = 4

    private(set) var readings: [LocationReading] = []

    /// Adds a reading. Returns false if it was dropped.
    @discardableResult
    mutating func add(_ reading: LocationReading) -> Bool {
        guard reading.accuracy >= 0, reading.accuracy <= Self.maximumAccuracy else { return false }
        readings.append(reading)
        if readings.count > Self.window { readings.removeFirst(readings.count - Self.window) }
        return true
    }

    mutating func reset() {
        readings = []
    }

    /// The smoothed position on the local map, or nil before the first good reading.
    var localPosition: LocalPoint? {
        Geo.weightedAverage(readings.map { (Geo.local($0.position), max($0.accuracy, 1)) })
    }

    /// The smoothed position as GPS coordinates.
    var position: LatLon? {
        localPosition.map(Geo.latLon)
    }

    /// How precise the smoothed position is, roughly: the combined accuracy of the
    /// readings it averages.
    var accuracy: Double? {
        let weights = readings.map { 1 / pow(max($0.accuracy, 1), 2) }.reduce(0, +)
        return weights > 0 ? 1 / weights.squareRoot() : nil
    }
}
