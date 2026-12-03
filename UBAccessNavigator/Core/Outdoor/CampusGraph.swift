import Foundation

/// The outdoor walkways around the demo area, as a graph: points where walkways meet or
/// end (nodes) and the straight walkway pieces between them (edges). Also the building
/// outlines, for telling when someone has gone inside, and the places you can be guided to.
///
/// The real data is in CampusData.swift.
struct CampusGraph {
    struct Node: Equatable, Identifiable {
        var id: String
        var position: LatLon
        var note: String
        var local: LocalPoint { Geo.local(position) }
    }

    /// A walkway piece. Walkable both ways.
    struct Edge: Equatable {
        var from: String
        var to: String
    }

    struct Building: Equatable, Identifiable {
        var id: String
        var name: String
        /// The outline, corners in order.
        var outline: [LatLon]
        var localOutline: [LocalPoint] { outline.map(Geo.local) }

        func contains(_ point: LocalPoint) -> Bool {
            Geo.contains(localOutline, point)
        }
    }

    /// A place outdoor guidance can take you, such as a building entrance.
    struct Destination: Equatable, Identifiable {
        /// The graph node it is at.
        var nodeID: String
        /// Spoken as "You've arrived at the <name>.", e.g. "Davis Hall east entrance".
        var name: String
        /// The building it belongs to.
        var buildingID: String
        /// The matching place on the indoor map (campus_map.json), where indoor guidance
        /// picks up once you are through the door.
        var indoorLandmarkID: String?
        var id: String { nodeID }
    }

    /// Where a position lands on the nearest walkway.
    struct WalkwaySnap: Equatable {
        var edge: Edge
        var snap: SegmentSnap
        var point: LocalPoint { snap.point }
        var distance: Double { snap.distance }
    }

    var nodes: [Node]
    var edges: [Edge]
    var buildings: [Building]
    var destinations: [Destination]

    func node(_ id: String) -> Node? {
        nodes.first { $0.id == id }
    }

    func destination(_ nodeID: String) -> Destination? {
        destinations.first { $0.nodeID == nodeID }
    }

    func building(_ id: String) -> Building? {
        buildings.first { $0.id == id }
    }

    /// An edge's length in meters, measured from its end points.
    func length(of edge: Edge) -> Double {
        guard let a = node(edge.from), let b = node(edge.to) else { return .infinity }
        return Geo.distance(a.local, b.local)
    }

    /// The nearest point on any walkway.
    func nearestWalkway(to point: LocalPoint) -> WalkwaySnap? {
        var best: WalkwaySnap?
        for edge in edges {
            guard let a = node(edge.from), let b = node(edge.to) else { continue }
            let snap = Geo.snap(point, toSegment: a.local, b.local)
            if best == nil || snap.distance < best!.distance {
                best = WalkwaySnap(edge: edge, snap: snap)
            }
        }
        return best
    }

    /// Problems with the data: edges naming nodes that don't exist, destinations off the
    /// graph, duplicate ids. Empty when the data is fine.
    func problems() -> [String] {
        var problems: [String] = []
        let ids = nodes.map(\.id)
        if Set(ids).count != ids.count { problems.append("Duplicate node ids.") }
        for edge in edges where node(edge.from) == nil || node(edge.to) == nil {
            problems.append("Edge \(edge.from) – \(edge.to) names a missing node.")
        }
        for destination in destinations {
            if node(destination.nodeID) == nil { problems.append("Destination \(destination.name) is not a node.") }
            if building(destination.buildingID) == nil { problems.append("Destination \(destination.name) has no building.") }
        }
        return problems
    }
}
