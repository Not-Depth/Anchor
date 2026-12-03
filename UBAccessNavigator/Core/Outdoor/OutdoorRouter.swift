import Foundation

/// A walking route over the outdoor walkways: a line of points from where you are to the
/// destination.
struct OutdoorRoute: Equatable {
    struct Point: Equatable {
        /// The walkway node, or nil for the starting point (where you were snapped to).
        var nodeID: String?
        var local: LocalPoint
    }

    /// Where a position is relative to the route.
    struct Progress: Equatable {
        /// Meters along the route from the start to the closest point on it.
        var along: Double
        /// Meters from the position to the route.
        var offRoute: Double
    }

    var points: [Point]
    var destination: CampusGraph.Destination
    /// Meters from the start to each point; the last one is the route's length.
    let distances: [Double]

    init(points: [Point], destination: CampusGraph.Destination) {
        self.points = points
        self.destination = destination
        var distances = [0.0]
        for i in points.indices.dropFirst() {
            distances.append(distances[i - 1] + Geo.distance(points[i - 1].local, points[i].local))
        }
        self.distances = distances
    }

    var length: Double { distances.last ?? 0 }
    var nodeIDs: [String] { points.compactMap(\.nodeID) }
    var end: LocalPoint { points.last!.local }

    /// The point `along` meters from the start (clamped to the route).
    func point(at along: Double) -> LocalPoint {
        let along = min(max(along, 0), length)
        let i = distances.lastIndex { $0 <= along } ?? 0
        guard i < points.count - 1 else { return end }
        let span = distances[i + 1] - distances[i]
        let fraction = span > 0 ? (along - distances[i]) / span : 0
        return points[i].local + (points[i + 1].local - points[i].local) * fraction
    }

    /// How far along the route a position is, and how far off it.
    func progress(of position: LocalPoint) -> Progress {
        guard points.count >= 2 else {
            return Progress(along: 0, offRoute: points.first.map { Geo.distance($0.local, position) } ?? .infinity)
        }
        var best = Progress(along: 0, offRoute: .infinity)
        for i in points.indices.dropLast() {
            let snap = Geo.snap(position, toSegment: points[i].local, points[i + 1].local)
            if snap.distance < best.offRoute {
                best = Progress(along: distances[i] + snap.fraction * (distances[i + 1] - distances[i]),
                                offRoute: snap.distance)
            }
        }
        return best
    }
}

/// Finds the shortest walk over the outdoor walkways (Dijkstra; the graph is tiny).
struct OutdoorRouter {
    /// Farther than this from every walkway, the position is too unreliable to route from.
    static let maximumSnapDistance = 25.0

    let graph: CampusGraph

    /// The shortest route from a GPS-based position to a destination, or nil if the
    /// position is more than `maximumSnapDistance` from every walkway (or there is no way
    /// there). The route starts at the nearest point on the nearest walkway.
    func route(from position: LocalPoint, to destinationNodeID: String) -> OutdoorRoute? {
        guard let snap = graph.nearestWalkway(to: position),
              snap.distance <= Self.maximumSnapDistance else { return nil }
        return route(from: snap, to: destinationNodeID)
    }

    /// The shortest route from a point on a walkway. A temporary start node is joined to
    /// both ends of the walkway it lies on.
    func route(from start: CampusGraph.WalkwaySnap, to destinationNodeID: String) -> OutdoorRoute? {
        guard let destination = graph.destination(destinationNodeID) else { return nil }
        let startID = "\u{0}start"

        var neighbors: [String: [(id: String, cost: Double)]] = [:]
        for edge in graph.edges {
            let length = graph.length(of: edge)
            neighbors[edge.from, default: []].append((edge.to, length))
            neighbors[edge.to, default: []].append((edge.from, length))
        }
        let startEdgeLength = graph.length(of: start.edge)
        neighbors[startID] = [
            (start.edge.from, start.snap.fraction * startEdgeLength),
            (start.edge.to, (1 - start.snap.fraction) * startEdgeLength),
        ]

        var cost: [String: Double] = [startID: 0]
        var previous: [String: String] = [:]
        var done: Set<String> = []
        while let current = cost.filter({ !done.contains($0.key) }).min(by: { $0.value < $1.value })?.key {
            if current == destinationNodeID { break }
            done.insert(current)
            for next in neighbors[current] ?? [] where !done.contains(next.id) {
                let candidate = cost[current]! + next.cost
                if candidate < cost[next.id] ?? .infinity {
                    cost[next.id] = candidate
                    previous[next.id] = current
                }
            }
        }
        guard cost[destinationNodeID] != nil else { return nil }

        var ids = [destinationNodeID]
        while let back = previous[ids[0]] { ids.insert(back, at: 0) }
        var points: [OutdoorRoute.Point] = []
        for id in ids {
            let point = id == startID
                ? OutdoorRoute.Point(nodeID: nil, local: start.point)
                : OutdoorRoute.Point(nodeID: id, local: graph.node(id)!.local)
            // When the start is right on a node, keep just the node.
            if let last = points.last, Geo.distance(last.local, point.local) < 0.5 {
                points[points.count - 1] = point
            } else {
                points.append(point)
            }
        }
        return OutdoorRoute(points: points, destination: destination)
    }
}
