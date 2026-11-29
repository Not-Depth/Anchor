import Foundation

// MARK: - Map file model
//
// These types mirror `Resources/campus_map.json` one-to-one, so Swift's synthesized
// Codable conformance can load the file without any custom decoding code.
//
// Everything in Core/ uses Foundation only (no SwiftUI, UIKit or ARKit), so it can be
// unit-tested with `swift test` on a Mac or Linux without a simulator.

/// How trustworthy the whole map file is.
enum MapDataStatus: String, Codable, Equatable {
    /// Invented for demonstration. Does not describe any real building.
    case fictionalDemo = "fictional_demo"
    /// Traced from a real building's floor plans, not yet checked on site. Lengths are
    /// estimates measured on the plans.
    case floorPlanUnverified = "floor_plan_unverified"
    /// Collected on site, not yet independently checked.
    case surveyedUnverified = "surveyed_unverified"
    /// Collected on site and independently checked.
    case surveyedVerified = "surveyed_verified"

    /// Shown in banners and Settings.
    var displayName: String {
        switch self {
        case .fictionalDemo: "Fictional demo data"
        case .floorPlanUnverified: "Drafted from floor plans"
        case .surveyedUnverified: "Surveyed data, not yet verified"
        case .surveyedVerified: "Surveyed and verified data"
        }
    }

    /// How lengths in this map were obtained, shown next to every distance.
    /// `nil` when lengths were measured on site.
    var lengthNote: String? {
        switch self {
        case .fictionalDemo: "simulated"
        case .floorPlanUnverified: "estimated from floor plan"
        case .surveyedUnverified, .surveyedVerified: nil
        }
    }

    /// True until someone has checked the data on site.
    var needsOnSiteCheck: Bool {
        self != .surveyedVerified
    }
}

struct CampusMap: Codable, Equatable {
    var schemaVersion: Int
    var id: String
    var name: String
    var dataStatus: MapDataStatus
    /// Shown wherever the map is used. Required so the data's limits are never hidden.
    var disclaimer: String
    var floors: [Floor]
    var landmarks: [Landmark]
    var connections: [Connection]
}

struct Floor: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    /// Used only for sorting floors in the UI (1 = Floor 1, 2 = Floor 2, ...).
    var level: Int
}

enum LandmarkKind: String, Codable, Equatable {
    case outdoor
    case entrance
    case junction
    case stairLanding = "stair_landing"
    case elevatorLobby = "elevator_lobby"
    /// A lounge, seating area or lobby that people walk through.
    case openArea = "open_area"
    /// A room behind a door (classroom, lecture hall, restroom, office). Routes never pass
    /// through a room: it can only be where a route starts or ends.
    case room

    /// Whether a route may pass through this landmark on the way somewhere else.
    var allowsPassingThrough: Bool {
        self != .room
    }
}

/// A place a person can confirm they have reached.
struct Landmark: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var floorID: String
    var kind: LandmarkKind
    /// Non-visual cues that help someone confirm arrival (sounds, floor texture, signs).
    var arrivalCue: String
    var canStartHere: Bool
    var isDestination: Bool
    /// Optional position for the schematic drawing, 0...1 on each axis of its floor.
    var schematic: SchematicPoint?
}

struct SchematicPoint: Codable, Equatable {
    var x: Double
    var y: Double
}

/// A way to travel between two landmarks.
struct Connection: Codable, Equatable, Identifiable {
    var id: String
    /// Human-readable name used in summaries and warnings, e.g. "Elevator A".
    var name: String
    var from: String
    var to: String
    var type: ConnectionType
    var direction: Directionality
    /// Recorded travel length. `nil` means it was not recorded (common for elevators and
    /// stairs). The app never invents a length when this is missing.
    var lengthMeters: Double?
    /// Weight used by Dijkstra. Defaults to `lengthMeters` when omitted. Use it to make
    /// a connection "more expensive" than its length (for example, elevator waiting time).
    /// It is never shown or spoken as a distance.
    var routingCost: Double?
    /// Whether the connection can be used right now (e.g. an elevator out of service).
    var availability: Availability
    var verification: Verification
    var instructions: Instructions

    /// The weight Dijkstra uses. Map validation guarantees one of the two values exists.
    var effectiveCost: Double {
        routingCost ?? lengthMeters ?? .infinity
    }
}

enum ConnectionType: String, Codable, Equatable, CaseIterable {
    case corridor
    case door
    case stairs
    case ramp
    case elevator
    case bridge

    var displayName: String {
        switch self {
        case .corridor: return "Corridor"
        case .door: return "Doorway"
        case .stairs: return "Stairs"
        case .ramp: return "Ramp"
        case .elevator: return "Elevator"
        case .bridge: return "Bridge"
        }
    }
}

enum Directionality: String, Codable, Equatable {
    /// Can be traveled `from -> to` and `to -> from`.
    case bidirectional
    /// Can only be traveled `from -> to` (for example, an exit-only door).
    case oneWay = "one_way"
}

/// Current availability, such as an elevator out of service or a corridor closed for
/// repairs. Unavailable connections are never used in a route.
enum Availability: String, Codable, Equatable {
    case available
    case unavailable
    case unknown

    var displayName: String {
        switch self {
        case .available: return "Available"
        case .unavailable: return "Unavailable"
        case .unknown: return "Availability unknown"
        }
    }
}

/// Where a connection's information came from. Lets future surveyed data record who
/// checked what, and when.
struct Verification: Codable, Equatable {
    enum Status: String, Codable, Equatable {
        /// Authored for the fictional demo. Drives simulated routing only.
        case simulated
        /// Reported or surveyed once, not yet independently checked.
        case unverified
        /// Checked on site by a named person on a known date.
        case verified
    }

    var status: Status
    var source: String
    /// ISO 8601 date, e.g. "2026-11-20".
    var checkedOn: String?
    var checkedBy: String?
    var notes: String?
}

/// Authored, landmark-based directions. The app only speaks what is written here;
/// it never generates turns, compass directions or distances on its own.
struct Instructions: Codable, Equatable {
    /// Used when traveling `from -> to`.
    var forward: String
    /// Used when traveling `to -> from`. Required for bidirectional connections.
    var reverse: String?
}

// MARK: - Lookups

extension CampusMap {
    func landmark(withID id: String) -> Landmark? {
        landmarks.first { $0.id == id }
    }

    func floor(withID id: String) -> Floor? {
        floors.first { $0.id == id }
    }

    var sortedFloors: [Floor] {
        floors.sorted { $0.level < $1.level }
    }

    var startLandmarks: [Landmark] {
        landmarks.filter(\.canStartHere)
    }

    var destinationLandmarks: [Landmark] {
        landmarks.filter(\.isDestination)
    }

    var isFictional: Bool {
        dataStatus == .fictionalDemo
    }
}
