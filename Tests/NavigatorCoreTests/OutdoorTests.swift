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

    // MARK: Test 5: route

    private let start = LatLon(43.0030264, -78.7878261)

    private func routeToEastDoor() throws -> OutdoorRoute {
        try XCTUnwrap(OutdoorRouter(graph: graph).route(from: Geo.local(start), to: "davis_east_door"))
    }

    func testRoutesFromWhereYouAreToTheEastEntrance() throws {
        let route = try routeToEastDoor()
        XCTAssertNil(route.points.first?.nodeID, "starts at the snapped position")
        XCTAssertEqual(route.nodeIDs, ["walk_davis_north", "walk_east_corner", "east_sidewalk_s", "davis_east_door"])
        XCTAssertEqual(route.length, 111, accuracy: 3)
        let maneuvers = InstructionBuilder.maneuvers(for: route)
        XCTAssertEqual(InstructionBuilder.walk(maneuvers[0], destination: route.destination),
                       "Walk east about 85 meters, then turn right.")
    }

    func testRouteSentencesForTheWholeWalk() throws {
        let route = try routeToEastDoor()
        let maneuvers = InstructionBuilder.maneuvers(for: route)
        XCTAssertEqual(maneuvers.map(\.turn), [.right, .right, nil])
        XCTAssertEqual(maneuvers.map { InstructionBuilder.roundedMeters($0.length) }, [85, 20, 5])
        XCTAssertEqual(InstructionBuilder.approach(.right), "In 20 meters, turn right.")
        XCTAssertEqual(InstructionBuilder.turnNow(.right, next: maneuvers[1], destination: route.destination),
                       "Turn right now. Then in about 20 meters, turn right.")
        XCTAssertEqual(InstructionBuilder.turnNow(.right, next: maneuvers[2], destination: route.destination),
                       "Turn right now. The Davis Hall east entrance is about 5 meters ahead.")
        XCTAssertEqual(InstructionBuilder.arrived(route.destination), "You've arrived at the Davis Hall east entrance.")
    }

    func testRouteToTheNorthEntranceTurnsLeftOffTheWalkway() throws {
        let route = try XCTUnwrap(OutdoorRouter(graph: graph).route(from: Geo.local(start), to: "davis_north_door"))
        XCTAssertEqual(route.nodeIDs, ["walk_davis_north", "davis_north_door"])
        let maneuvers = InstructionBuilder.maneuvers(for: route)
        XCTAssertEqual(InstructionBuilder.walk(maneuvers[0], destination: route.destination),
                       "Walk east about 20 meters, then turn right.")
    }

    func testNoRouteFarFromEveryWalkway() {
        XCTAssertNil(OutdoorRouter(graph: graph).route(from: LocalPoint(0, -200), to: "davis_east_door"))
    }

    func testProgressAlongTheRoute() throws {
        let route = try routeToEastDoor()
        let corner = try XCTUnwrap(graph.node("walk_east_corner")).local
        let progress = route.progress(of: corner + LocalPoint(-10, 2))
        XCTAssertEqual(progress.along, route.distances[2] - 10, accuracy: 0.5)
        XCTAssertEqual(progress.offRoute, 2, accuracy: 0.3)
    }

    // MARK: Test 6: turns

    func testTurnAtTheEastCornerIsRight() throws {
        XCTAssertEqual(InstructionBuilder.turn(at: "walk_east_corner", in: try routeToEastDoor()), .right)
    }

    func testTurnClassification() {
        XCTAssertEqual(TurnDirection(angle: 25), .straight)
        XCTAssertEqual(TurnDirection(angle: -30), .straight)
        XCTAssertEqual(TurnDirection(angle: 45), .right)
        XCTAssertEqual(TurnDirection(angle: -90), .left)
        XCTAssertEqual(TurnDirection(angle: 170), .turnAround)
    }

    // MARK: Test 1: filtering

    private func reading(_ local: LocalPoint, _ accuracy: Double) -> LocationReading {
        LocationReading(position: Geo.latLon(local), accuracy: accuracy)
    }

    func testFilterKeepsFourGoodReadingsAndDropsTheVagueOne() throws {
        var filter = LocationFilter()
        let added = [
            filter.add(reading(LocalPoint(-38, 42), 9)), filter.add(reading(LocalPoint(-47, 40), 8)),
            filter.add(reading(LocalPoint(-41, 33), 10)), filter.add(reading(LocalPoint(-45, 45), 12)),
            filter.add(reading(LocalPoint(0, 0), 35)),
        ]
        XCTAssertEqual(added, [true, true, true, true, false])
        XCTAssertEqual(filter.readings.count, 4)
        XCTAssertFalse(filter.readings.contains { $0.accuracy == 35 })
        let position = try XCTUnwrap(filter.localPosition)
        XCTAssertEqual(position.x, -42.9, accuracy: 0.1)
        XCTAssertEqual(position.y, 39.8, accuracy: 0.1)
    }

    func testFilterDropsInvalidReadingsAndKeepsOnlyTheLatestFour() {
        var filter = LocationFilter()
        XCTAssertFalse(filter.add(reading(LocalPoint(0, 0), -1)))
        XCTAssertNil(filter.localPosition)
        for i in 0..<6 { filter.add(reading(LocalPoint(Double(i), 0), 5)) }
        XCTAssertEqual(filter.readings.count, 4)
        XCTAssertEqual(filter.localPosition!.x, 3.5, accuracy: 0.01)
        XCTAssertEqual(filter.accuracy!, 2.5, accuracy: 0.01)
    }

    // MARK: Test 7: off route

    private let offRoute = LatLon(43.0031411, -78.7871283)

    private func navigatorToEastDoor() -> OutdoorNavigator {
        OutdoorNavigator(graph: graph, candidates: [graph.destination("davis_east_door")!])
    }

    func testOffRoutePointIsAbout12Meters() throws {
        XCTAssertEqual(try routeToEastDoor().progress(of: Geo.local(offRoute)).offRoute, 12, accuracy: 1)
    }

    func testThreeOffRouteUpdatesInARowReroute() {
        var navigator = navigatorToEastDoor()
        XCTAssertEqual(navigator.start(now: 0), ["Finding your position."])
        XCTAssertEqual(navigator.update(position: Geo.local(start), now: 1),
                       ["Walk east about 85 meters, then turn right."])
        XCTAssertEqual(navigator.state, .navigating)

        let off = Geo.local(offRoute)
        XCTAssertEqual(navigator.update(position: off, now: 2), [])
        XCTAssertEqual(navigator.update(position: off, now: 3), [])
        XCTAssertEqual(navigator.state, .navigating, "one or two off-route updates don't re-route")
        let rerouted = navigator.update(position: off, now: 4)
        XCTAssertEqual(rerouted.first, "Recalculating.")
        XCTAssertEqual(rerouted.count, 2)
        XCTAssertEqual(navigator.state, .navigating)
        XCTAssertEqual(navigator.route?.destination.nodeID, "davis_east_door")
        XCTAssertEqual(navigator.route?.progress(of: off).offRoute ?? 99, 0, accuracy: 0.01,
                       "the new route starts where they are and leads back to the walkway")
        XCTAssertEqual(rerouted.last, "Walk south about 10 meters, then turn left.")
    }

    func testBackOnRouteResetsTheOffRouteCount() {
        var navigator = navigatorToEastDoor()
        _ = navigator.update(position: Geo.local(start), now: 0)
        let off = Geo.local(offRoute)
        _ = navigator.update(position: off, now: 1)
        _ = navigator.update(position: off, now: 2)
        _ = navigator.update(position: Geo.local(start) + LocalPoint(5, 0), now: 3)
        XCTAssertEqual(navigator.update(position: off, now: 4), [])
        XCTAssertEqual(navigator.state, .navigating)
    }

    // MARK: Whole walk

    /// Walks the route at 1.4 m per update and collects everything said.
    private func walk(_ route: OutdoorRoute, with navigator: inout OutdoorNavigator) -> [String] {
        var said: [String] = []
        var t = 0.0
        var d = 0.0
        while d <= route.length + 2, navigator.state != .arrived {
            let i = (route.distances.lastIndex { $0 <= d } ?? 0)
            let j = min(i + 1, route.points.count - 1)
            let span = route.distances[j] - route.distances[i]
            let f = span > 0 ? min((d - route.distances[i]) / span, 1) : 0
            let p = route.points[i].local + (route.points[j].local - route.points[i].local) * f
            said += navigator.update(position: p, now: t)
            d += 1.4
            t += 1
        }
        return said
    }

    func testWalkingToTheEastEntranceSaysEachStepOnce() throws {
        var navigator = navigatorToEastDoor()
        let said = walk(try routeToEastDoor(), with: &navigator)
        XCTAssertEqual(said, [
            "Walk east about 85 meters, then turn right.",
            "In 20 meters, turn right.",
            "Turn right now. Then in about 20 meters, turn right.",
            "Turn right now. The Davis Hall east entrance is about 5 meters ahead.",
            "You've arrived at the Davis Hall east entrance.",
        ])
        XCTAssertEqual(navigator.state, .arrived)
    }

    func testPicksTheEntranceWithTheShortestTotalWalk() {
        let both = graph.destinations
        var nearDoor = OutdoorNavigator(graph: graph, candidates: both)
        _ = nearDoor.update(position: Geo.local(start), now: 0)
        XCTAssertEqual(nearDoor.destination?.nodeID, "davis_north_door")

        // A long indoor walk from the north entrance makes the east entrance better overall.
        var inside = OutdoorNavigator(graph: graph, candidates: both, extraCost: ["davis_north_door": 200])
        _ = inside.update(position: Geo.local(start), now: 0)
        XCTAssertEqual(inside.destination?.nodeID, "davis_east_door")
    }

    func testKeepsLookingWhileFarFromEveryWalkway() {
        var navigator = navigatorToEastDoor()
        XCTAssertEqual(navigator.start(now: 0), ["Finding your position."])
        XCTAssertEqual(navigator.update(position: LocalPoint(0, -200), now: 5), [])
        XCTAssertEqual(navigator.update(position: nil, now: 21), ["Finding your position."])
        XCTAssertEqual(navigator.state, .locating)
    }

    func testRepeatLimiterBlocksTheSameSentenceFor8Seconds() {
        var limiter = SpeechRepeatLimiter()
        XCTAssertTrue(limiter.allow("Recalculating.", now: 0))
        XCTAssertFalse(limiter.allow("Recalculating.", now: 7.9))
        XCTAssertTrue(limiter.allow("Turn right now.", now: 7.9))
        XCTAssertTrue(limiter.allow("Recalculating.", now: 8))
    }

    // MARK: Demo walk

    /// Runs readings through the filter and the navigator, like NavigationSession does.
    private func run(_ readings: [LocationReading], candidates: [CampusGraph.Destination]) -> (said: [String], state: OutdoorNavigator.State) {
        var filter = LocationFilter()
        var navigator = OutdoorNavigator(graph: graph, candidates: candidates)
        var limiter = SpeechRepeatLimiter()
        var said = navigator.start(now: 0)
        for (i, reading) in readings.enumerated() {
            guard filter.add(reading) || filter.localPosition == nil else { continue }
            said += navigator.update(position: filter.localPosition, now: Double(i + 1))
                .filter { limiter.allow($0, now: Double(i + 1)) }
            if navigator.state == .arrived { break }
        }
        return (said, navigator.state)
    }

    func testDemoWalkReachesTheEastEntrance() throws {
        let east = [graph.destination("davis_east_door")!]
        let route = try XCTUnwrap(DemoWalk.route(graph: graph, candidates: east))
        let result = run(DemoWalk.readings(along: DemoWalk.path(along: route, detour: false)), candidates: east)
        XCTAssertEqual(result.state, .arrived)
        XCTAssertEqual(result.said.first, "Finding your position.")
        XCTAssertFalse(result.said.contains("Recalculating."))
        XCTAssertEqual(result.said.last, "You've arrived at the Davis Hall east entrance.")
        XCTAssertTrue(result.said.contains("In 20 meters, turn right."))
    }

    func testDemoDetourRecalculatesOnceAndStillArrives() throws {
        let east = [graph.destination("davis_east_door")!]
        let route = try XCTUnwrap(DemoWalk.route(graph: graph, candidates: east))
        let path = DemoWalk.path(along: route, detour: true)
        XCTAssertEqual(path.map { route.progress(of: $0).offRoute }.max() ?? 0, 12, accuracy: 0.1)
        for seed: UInt64 in [1, 2, 3, 2026] {
            let result = run(DemoWalk.readings(along: path, seed: seed), candidates: east)
            XCTAssertEqual(result.state, .arrived, "seed \(seed): \(result.said)")
            XCTAssertEqual(result.said.filter { $0 == "Recalculating." }.count, 1, "seed \(seed): \(result.said)")
        }
    }

    func testDemoWalkMovesAt1Point4MetersPerSecond() throws {
        let route = try XCTUnwrap(DemoWalk.route(graph: graph, candidates: graph.destinations))
        let path = DemoWalk.path(along: route, detour: false)
        XCTAssertEqual(path.count, Int((route.length / 1.4).rounded(.up)) + 1)
        for (a, b) in zip(path, path.dropFirst()) {
            XCTAssertLessThanOrEqual(Geo.distance(a, b), 1.4 + 1e-9, "never faster than walking pace")
        }
        let readings = DemoWalk.readings(along: path)
        for (point, reading) in zip(path, readings) {
            let noise = Geo.local(reading.position) - point
            XCTAssertLessThanOrEqual(max(abs(noise.x), abs(noise.y)), DemoWalk.noise + 1e-6)
        }
    }

    /// DavisDemoWalk.gpx must match the demo walk. To regenerate it after changing the
    /// walkway data: ANCHOR_WRITE_GPX=1 swift test --filter testDemoGPXIsUpToDate
    func testDemoGPXIsUpToDate() throws {
        let east = [graph.destination("davis_east_door")!]
        let route = try XCTUnwrap(DemoWalk.route(graph: graph, candidates: east))
        let gpx = DemoWalk.gpx(along: DemoWalk.path(along: route, detour: true),
                               startTime: Date(timeIntervalSince1970: 1_796_396_400))  // Dec 4 2026, 15:00 UTC
        let file = TestSupport.repositoryFile("UBAccessNavigator/Resources/DavisDemoWalk.gpx")
        if ProcessInfo.processInfo.environment["ANCHOR_WRITE_GPX"] == "1" {
            try gpx.write(to: file, atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), gpx)
    }

    // MARK: Indoors

    private let insideDavis = LatLon(43.0027900, -78.7875453)

    func testThreeUpdatesInsideDavisHallPauseOutdoorDirections() {
        var navigator = navigatorToEastDoor()
        _ = navigator.update(position: Geo.local(start), now: 0)
        let inside = Geo.local(insideDavis)
        XCTAssertEqual(navigator.update(position: inside, now: 1), [])
        XCTAssertEqual(navigator.update(position: inside, now: 2), [])
        XCTAssertNotEqual(navigator.state, .indoors, "one or two readings inside don't count")
        XCTAssertEqual(navigator.update(position: inside, now: 3),
                       ["You're at Davis Hall. Outdoor directions are paused."])
        XCTAssertEqual(navigator.state, .indoors)
        XCTAssertEqual(navigator.update(position: inside, now: 4), [], "no turn-by-turn indoors")
    }

    func testComingBackOutsideResumesDirections() {
        var navigator = navigatorToEastDoor()
        _ = navigator.update(position: Geo.local(start), now: 0)
        for t in 1...3 { _ = navigator.update(position: Geo.local(insideDavis), now: Double(t)) }
        XCTAssertEqual(navigator.state, .indoors)
        XCTAssertEqual(navigator.update(position: Geo.local(start), now: 4), [])
        XCTAssertEqual(navigator.update(position: Geo.local(start), now: 5), [])
        XCTAssertEqual(navigator.update(position: Geo.local(start), now: 6),
                       ["Recalculating.", "Walk east about 85 meters, then turn right."])
        XCTAssertEqual(navigator.state, .navigating)
    }

    func testStartingInsideDavisHallSaysSoInsteadOfGuiding() {
        var navigator = navigatorToEastDoor()
        var said: [String] = []
        for t in 0..<3 { said += navigator.update(position: Geo.local(insideDavis), now: Double(t)) }
        XCTAssertEqual(navigator.state, .indoors)
        XCTAssertEqual(said.last, "You're at Davis Hall. Outdoor directions are paused.")
    }

    func testDriftingJustInsideTheWallNextToTheWalkwayIsNotIndoors() throws {
        // The north walkway passes within 2 m of Davis Hall's northwest corner.
        var navigator = navigatorToEastDoor()
        _ = navigator.update(position: Geo.local(start), now: 0)
        let corner = Geo.local(LatLon(43.0030132, -78.7878044))
        let justInside = corner + LocalPoint(3, -2)
        XCTAssertTrue(try XCTUnwrap(graph.building("davis")).contains(justInside))
        for t in 1...5 { _ = navigator.update(position: justInside, now: Double(t)) }
        XCTAssertNotEqual(navigator.state, .indoors)
    }

    func testReachingTheDoorIsArrivalNotIndoors() throws {
        var navigator = navigatorToEastDoor()
        _ = navigator.update(position: Geo.local(start), now: 0)
        let door = try XCTUnwrap(graph.node("davis_east_door")).local
        XCTAssertEqual(navigator.update(position: door, now: 1), ["You've arrived at the Davis Hall east entrance."])
        XCTAssertEqual(navigator.state, .arrived)
    }

    // MARK: Test 8: clock face

    func testClockFaceDirections() {
        XCTAssertEqual(InstructionBuilder.clock(bearing: 60, heading: 0), "The path is at your 2 o'clock.")
        XCTAssertEqual(InstructionBuilder.clock(bearing: 0, heading: 0), "The path is at your 12 o'clock.")
        XCTAssertEqual(InstructionBuilder.clockHour(bearing: 10, heading: 350), 1)
        XCTAssertEqual(InstructionBuilder.clockHour(bearing: 270, heading: 0), 9)
        XCTAssertEqual(InstructionBuilder.clockHour(bearing: 180, heading: 0), 6)
        XCTAssertEqual(InstructionBuilder.clockHour(bearing: 350, heading: 0), 12)
    }

    func testNewRouteAddsTheClockDirectionWhenTheHeadingIsKnown() {
        var navigator = navigatorToEastDoor()
        navigator.heading = 0  // facing north; the path runs east
        XCTAssertEqual(navigator.update(position: Geo.local(start), now: 0),
                       ["Walk east about 85 meters, then turn right.", "The path is at your 3 o'clock."])
        navigator.heading = 90
        XCTAssertEqual(navigator.clockDirection(from: Geo.local(start)), "The path is at your 12 o'clock.")
    }
}
