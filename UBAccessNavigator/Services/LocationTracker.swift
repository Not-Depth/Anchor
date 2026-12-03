import CoreLocation
import Foundation
import Observation

/// A source of GPS positions, so live GPS and the scripted demo walk can be swapped.
protocol LocationProviding {
    /// Positions as they arrive (about once a second). Ends when the task reading it is
    /// cancelled.
    func locations() -> AsyncStream<CLLocation>
}

/// Real GPS, through Core Location's live updates (iOS 17+), tuned for walking navigation.
struct LiveLocationProvider: LocationProviding {
    func locations() -> AsyncStream<CLLocation> {
        AsyncStream { continuation in
            let task = Task {
                do {
                    for try await update in CLLocationUpdate.liveUpdates(.otherNavigation) {
                        if let location = update.location {
                            continuation.yield(location)
                        }
                    }
                } catch {
                    // Updates stopped (for example, location services were turned off).
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Asks for location permission and reports whether we have it.
@MainActor
@Observable
final class LocationPermission: NSObject, CLLocationManagerDelegate {
    enum Status: Equatable {
        case notAsked, allowed, denied
    }

    private(set) var status: Status = .notAsked
    /// True when the person turned off Precise Location for Anchor, so positions can be
    /// off by a kilometer or more.
    private(set) var reducedAccuracy = false

    @ObservationIgnored private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        refresh()
    }

    /// Shows the system permission prompt if the person hasn't answered it yet.
    func request() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    private func refresh() {
        switch manager.authorizationStatus {
        case .notDetermined: status = .notAsked
        case .authorizedWhenInUse, .authorizedAlways: status = .allowed
        default: status = .denied
        }
        reducedAccuracy = manager.accuracyAuthorization == .reducedAccuracy
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.refresh() }
    }
}

/// Cleans up GPS readings (see `LocationFilter`) and publishes the smoothed position.
@MainActor
@Observable
final class LocationTracker {
    private(set) var position: CLLocationCoordinate2D?
    /// Roughly how precise `position` is, in meters.
    private(set) var accuracy: Double?
    /// The latest raw reading's accuracy, good or not, for the screen.
    private(set) var lastReadingAccuracy: Double?

    @ObservationIgnored private var filter = LocationFilter()

    /// The smoothed position on the local map.
    var localPosition: LocalPoint? { filter.localPosition }

    /// Adds a reading. Returns false if it was too vague to use.
    @discardableResult
    func add(_ location: CLLocation) -> Bool {
        lastReadingAccuracy = location.horizontalAccuracy
        let reading = LocationReading(position: LatLon(location.coordinate.latitude, location.coordinate.longitude),
                                      accuracy: location.horizontalAccuracy)
        let kept = filter.add(reading)
        if kept, let smoothed = filter.position {
            position = CLLocationCoordinate2D(latitude: smoothed.latitude, longitude: smoothed.longitude)
            accuracy = filter.accuracy
        }
        return kept
    }

    func reset() {
        filter.reset()
        position = nil
        accuracy = nil
        lastReadingAccuracy = nil
    }
}

/// Replays the scripted demo walk (see `DemoWalk`): one position per second, with
/// GPS-like noise, as if the person were walking the route.
struct DemoLocationProvider: LocationProviding {
    let readings: [LocationReading]

    func locations() -> AsyncStream<CLLocation> {
        let readings = readings
        return AsyncStream { continuation in
            let task = Task {
                // A moment for the opening announcement before the first position.
                try? await Task.sleep(for: .seconds(3))
                for reading in readings {
                    try? await Task.sleep(for: .seconds(DemoWalk.interval))
                    if Task.isCancelled { break }
                    continuation.yield(CLLocation(
                        coordinate: CLLocationCoordinate2D(latitude: reading.position.latitude,
                                                           longitude: reading.position.longitude),
                        altitude: 0, horizontalAccuracy: reading.accuracy, verticalAccuracy: -1,
                        timestamp: Date()))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Which way the top of the iPhone points, from the compass (true north when available).
/// Used for clock-face directions ("The path is at your 2 o'clock.").
@MainActor
@Observable
final class HeadingProvider: NSObject, CLLocationManagerDelegate {
    /// Compass degrees: 0 north, 90 east. Nil until the compass reports.
    private(set) var heading: Double?

    @ObservationIgnored private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.headingFilter = 5
    }

    func start() {
        guard CLLocationManager.headingAvailable() else { return }
        manager.startUpdatingHeading()
    }

    func stop() {
        manager.stopUpdatingHeading()
        heading = nil
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        // trueHeading is negative when it isn't known (for example, no location fix yet).
        let degrees = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        let accurate = newHeading.headingAccuracy >= 0
        Task { @MainActor in self.heading = accurate ? degrees : nil }
    }
}
