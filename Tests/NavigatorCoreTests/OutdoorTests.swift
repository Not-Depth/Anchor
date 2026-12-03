import XCTest
@testable import NavigatorCore

/// Outdoor GPS guidance around Davis Hall. The numbered tests are the ones from the
/// automatic-location plan.
final class OutdoorTests: XCTestCase {
    private let graph = CampusGraph.davisDemo

    // MARK: Data

    func testCampusDataIsConsistent() {
        XCTAssertEqual(graph.problems(), [])
    }

    func testEdgeLengthsMatchTheSurveyedLengths() {
        let expected: [String: Double] = [
            "walk_west_end-walk_west_plaza": 47.0, "walk_west_plaza-west_plaza_end": 14.2,
            "walk_west_plaza-walk_davis_north": 39.0, "walk_davis_north-davis_north_door": 6.4,
            "walk_davis_north-walk_east_corner": 66.0, "walk_east_corner-east_sidewalk_s": 20.7,
            "east_sidewalk_s-davis_east_door": 5.0,
        ]
        for edge in graph.edges {
            let length = try? XCTUnwrap(expected["\(edge.from)-\(edge.to)"])
            XCTAssertEqual(graph.length(of: edge), length ?? 0, accuracy: 0.6, "\(edge.from)-\(edge.to)")
        }
    }

    func testProjectionRoundTrips() {
        let door = LatLon(43.0028440, -78.7868340)
        let back = Geo.latLon(Geo.local(door))
        XCTAssertEqual(back.latitude, door.latitude, accuracy: 1e-9)
        XCTAssertEqual(back.longitude, door.longitude, accuracy: 1e-9)
        XCTAssertEqual(Geo.local(Geo.origin), LocalPoint(0, 0))
    }

    func testBearingsAndTurnAngles() {
        let o = LocalPoint(0, 0)
        XCTAssertEqual(Geo.bearing(from: o, to: LocalPoint(0, 10)), 0, accuracy: 1e-9)
        XCTAssertEqual(Geo.bearing(from: o, to: LocalPoint(10, 0)), 90, accuracy: 1e-9)
        XCTAssertEqual(Geo.bearing(from: o, to: LocalPoint(0, -10)), 180, accuracy: 1e-9)
        XCTAssertEqual(Geo.bearing(from: o, to: LocalPoint(-10, 0)), 270, accuracy: 1e-9)
        XCTAssertEqual(Geo.turnAngle(bearingIn: 90, bearingOut: 180), 90, accuracy: 1e-9)
        XCTAssertEqual(Geo.turnAngle(bearingIn: 350, bearingOut: 10), 20, accuracy: 1e-9)
        XCTAssertEqual(Geo.turnAngle(bearingIn: 10, bearingOut: 350), -20, accuracy: 1e-9)
        XCTAssertEqual(Geo.compassWord(88), "east")
        XCTAssertEqual(Geo.compassWord(359), "north")
    }

    // MARK: Test 2: weighted average

    func testWeightedAverageFavorsAccurateReadings() throws {
        let average = try XCTUnwrap(Geo.weightedAverage([
            (LocalPoint(-38, 42), 9), (LocalPoint(-47, 40), 8),
            (LocalPoint(-41, 33), 10), (LocalPoint(-45, 45), 12),
        ]))
        XCTAssertEqual(average.x, -42.9, accuracy: 0.1)
        XCTAssertEqual(average.y, 39.8, accuracy: 0.1)
    }

    // MARK: Test 3: snapping

    func testSnapsOntoTheNearestWalkway() throws {
        let snap = try XCTUnwrap(graph.nearestWalkway(to: LocalPoint(-42.9, 39.8)))
        XCTAssertEqual(snap.edge, CampusGraph.Edge(from: "walk_west_plaza", to: "walk_davis_north"))
        XCTAssertEqual(snap.distance, 3.5, accuracy: 0.1)
    }

    func testSnapClampsToTheSegmentEnds() {
        let snap = Geo.snap(LocalPoint(-5, 3), toSegment: LocalPoint(0, 0), LocalPoint(10, 0))
        XCTAssertEqual(snap.point, LocalPoint(0, 0))
        XCTAssertEqual(snap.fraction, 0)
        XCTAssertEqual(snap.distance, (25.0 + 9).squareRoot(), accuracy: 1e-9)
    }

    // MARK: Test 4: inside Davis Hall

    func testPointInsideDavisHall() throws {
        let davis = try XCTUnwrap(graph.building("davis"))
        XCTAssertTrue(davis.contains(Geo.local(LatLon(43.0027900, -78.7875453))))
        XCTAssertFalse(davis.contains(Geo.local(LatLon(43.0030264, -78.7878261))))
    }

    /// The doors sit on the wall line (about half a meter inside OpenStreetMap's outline).
    func testEntrancesAreOnTheWalls() throws {
        let outline = try XCTUnwrap(graph.building("davis")).localOutline
        for destination in graph.destinations {
            let door = try XCTUnwrap(graph.node(destination.nodeID)).local
            let toWall = outline.indices.map {
                Geo.snap(door, toSegment: outline[$0], outline[($0 + 1) % outline.count]).distance
            }.min()!
            XCTAssertLessThan(toWall, 1, destination.name)
        }
    }

    func testEntrancesMatchTheIndoorMap() throws {
        let map = try TestSupport.campusMap()
        for destination in graph.destinations {
            let id = try XCTUnwrap(destination.indoorLandmarkID)
            XCTAssertEqual(map.landmarks.first { $0.id == id }?.kind, .entrance, destination.name)
        }
    }
}
