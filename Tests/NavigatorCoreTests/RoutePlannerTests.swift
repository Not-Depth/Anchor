import XCTest
@testable import NavigatorCore

final class RoutePlannerTests: XCTestCase {
    private func legIDs(_ route: Route) -> [String] {
        route.legs.map(\.connection.id)
    }

    // MARK: Davis Hall scenarios

    private let allFloorChanges: Set<String> = [
        "elevators-1-2", "elevators-2-3", "elevators-1-3",
        "west-stairwell-1-2", "west-stairwell-2-3", "west-stairwell-1-3",
        "east-stairwell-1-2", "east-stairwell-2-3", "east-stairwell-1-3",
        "stairway-s103-s203a", "stairway-s203b-s308",
    ]

    func testNorthEntranceToDavis101FollowsTheMainHallway() throws {
        let planner = RoutePlanner(map: try TestSupport.campusMap())
        let route = try XCTUnwrap(planner.route(from: "north-entrance", to: "room-101").successValue)
        XCTAssertEqual(legIDs(route), ["north-entrance-doors", "c102-north-hall", "c102-south-hall", "davis-101-back-doors"])
        XCTAssertEqual(route.recordedLengthMeters, 8 + 10 + 15 + 8)
        XCTAssertEqual(route.lengthNote, "estimated from floor plan")
        XCTAssertFalse(route.usesSimulatedData)
    }

    func testThirdFloorByElevatorRidesStraightThrough() throws {
        let planner = RoutePlanner(map: try TestSupport.campusMap())
        let route = try XCTUnwrap(planner.route(from: "north-entrance", to: "room-301").successValue)
        XCTAssertEqual(legIDs(route), [
            "north-entrance-doors", "c102-north-hall", "elevators-1-3",
            "c309-south-hall", "c309-to-c302", "corridor-c302", "classroom-301-door",
        ])
        // One elevator ride, not two: nobody should be told to get out at Floor 2.
        XCTAssertEqual(route.legs.filter { $0.connection.type == .elevator }.count, 1)
        XCTAssertEqual(route.legsWithUnknownLength, 1)
    }

    func testClosedElevatorsRerouteByStairs() throws {
        let map = TestSupport.setting(.unavailable, on: ["elevators-1-2", "elevators-2-3", "elevators-1-3"],
                                      in: try TestSupport.campusMap())
        let route = try XCTUnwrap(RoutePlanner(map: map).route(from: "north-entrance", to: "room-301").successValue)
        XCTAssertFalse(route.legs.contains { $0.connection.type == .elevator })
        XCTAssertTrue(route.usesStairs)
        XCTAssertEqual(route.warnings.first, Route.stairsWarning, "says why it uses stairs")
        XCTAssertEqual(route.landmarksInOrder.last?.id, "room-301")
    }

    func testEveryWayUpstairsClosedExplainsTheBlocker() throws {
        let map = TestSupport.setting(.unavailable, on: allFloorChanges, in: try TestSupport.campusMap())
        let failure = RoutePlanner(map: map).route(from: "north-entrance", to: "room-301").failureValue
        guard case .noSuitableRoute(let diagnosis)? = failure else {
            return XCTFail("Expected noSuitableRoute, got \(String(describing: failure))")
        }
        XCTAssertEqual(diagnosis.reason, .blockedByUnavailableConnections)
        XCTAssertEqual(diagnosis.blockingConnections.count, 1)
        XCTAssertTrue(diagnosis.blockingConnections.allSatisfy { [.stairs, .elevator].contains($0.type) })
        XCTAssertTrue(diagnosis.explanation.contains("(unavailable)"))
    }

    func testRoutesGoAroundDavis101NotThroughIt() throws {
        // The lecture hall has doors on two sides; cutting through it would be shorter.
        let planner = RoutePlanner(map: try TestSupport.campusMap())
        let route = try XCTUnwrap(planner.route(from: "east-entrance", to: "room-205").successValue)
        XCTAssertFalse(route.landmarksInOrder.dropLast().contains { $0.id == "room-101" })
        XCTAssertEqual(legIDs(route), [
            "east-entrance-doors", "walkway-beside-101", "stair-s103-approach", "c102-south-hall",
            "elevators-1-2", "c203-south-hall", "c203-to-c202", "classroom-205-door",
        ])
    }

    func testEveryRouteChangesFloorByElevator() throws {
        let map = try TestSupport.campusMap()
        let planner = RoutePlanner(map: map)
        var checked = 0
        for start in map.startLandmarks {
            for destination in map.destinationLandmarks where destination.id != start.id {
                guard let route = planner.route(from: start.id, to: destination.id).successValue else { continue }
                XCTAssertFalse(route.usesStairs, "\(start.id) → \(destination.id)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 500)
    }

    func testFloorPlanRoutesShowOneDataWarning() throws {
        let planner = RoutePlanner(map: try TestSupport.campusMap())
        let route = try XCTUnwrap(planner.route(from: "north-entrance", to: "room-301").successValue)
        XCTAssertEqual(route.warnings, [Route.floorPlanWarning])
    }

    func testReverseInstructionIsUsedWhenTravelingBackwards() throws {
        let planner = RoutePlanner(map: try TestSupport.campusMap())
        let route = try XCTUnwrap(planner.route(from: "room-301", to: "north-entrance").successValue)
        let ride = try XCTUnwrap(route.legs.first { $0.connection.id == "elevators-1-3" })
        XCTAssertTrue(ride.isReversed)
        XCTAssertTrue(ride.instruction.contains("select Floor 1"))
        XCTAssertEqual(route.legs.last?.instruction,
                       "From the main hallway, go through the double doors into the north entrance vestibule.")
    }

    func testEveryCampusRouteIsConnectedAndNeverPassesThroughARoom() throws {
        // Covers every start/destination pair, not just the named examples above.
        let map = try TestSupport.campusMap()
        let planner = RoutePlanner(map: map)
        var routes = 0
        for start in map.startLandmarks {
            for destination in map.destinationLandmarks where destination.id != start.id {
                let route = try XCTUnwrap(planner.route(from: start.id, to: destination.id).successValue,
                                          "\(start.id) -> \(destination.id)")
                routes += 1
                var current = start.id
                for (index, leg) in route.legs.enumerated() {
                    XCTAssertEqual(leg.from.id, current)
                    XCTAssertNotEqual(leg.connection.availability, .unavailable)
                    XCTAssertFalse(leg.instruction.isEmpty)
                    if leg.isReversed { XCTAssertEqual(leg.connection.direction, .bidirectional) }
                    if index < route.legs.count - 1 {
                        XCTAssertNotEqual(leg.to.kind, .room, "\(start.id) -> \(destination.id) passes through \(leg.to.id)")
                    }
                    current = leg.to.id
                }
                XCTAssertEqual(current, destination.id)
            }
        }
        XCTAssertGreaterThan(routes, 400)
    }

    // MARK: Edge cases on small maps

    func testDisconnectedDestinationReportsNotConnected() {
        let map = TestSupport.map(
            landmarks: ["a", "b", "island"].map { TestSupport.landmark($0) },
            connections: [TestSupport.connection("ab", "a", "b")]
        )
        let failure = RoutePlanner(map: map).route(from: "a", to: "island").failureValue
        XCTAssertEqual(failure, .noSuitableRoute(NoRouteDiagnosis(reason: .notConnected, blockingConnections: [])))
    }

    func testSameStartAndDestinationAndUnknownIDs() throws {
        let planner = RoutePlanner(map: try TestSupport.campusMap())
        XCTAssertEqual(planner.route(from: "north-entrance", to: "north-entrance").failureValue, .sameStartAndDestination)
        XCTAssertEqual(planner.route(from: "nowhere", to: "north-entrance").failureValue, .unknownLandmark("nowhere"))
    }

    func testUnavailableConnectionIsNeverUsed() {
        let map = TestSupport.map(
            landmarks: ["a", "b", "c"].map { TestSupport.landmark($0) },
            connections: [
                TestSupport.connection("short", "a", "c", length: 5, availability: .unavailable),
                TestSupport.connection("ab", "a", "b", length: 10),
                TestSupport.connection("bc", "b", "c", length: 10),
            ]
        )
        let route = RoutePlanner(map: map).route(from: "a", to: "c").successValue
        XCTAssertEqual(route.map(legIDs), ["ab", "bc"])
    }

    func testOnlyRouteClosedGivesNoRouteInsteadOfUsingIt() {
        let map = TestSupport.map(
            landmarks: ["a", "b", "c"].map { TestSupport.landmark($0) },
            connections: [
                TestSupport.connection("hall", "a", "b"),
                TestSupport.connection("lift", "b", "c", type: .elevator, length: nil, cost: 20, availability: .unavailable),
            ]
        )
        let failure = RoutePlanner(map: map).route(from: "a", to: "c").failureValue
        guard case .noSuitableRoute(let diagnosis)? = failure else {
            return XCTFail("Expected noSuitableRoute")
        }
        XCTAssertEqual(diagnosis.reason, .blockedByUnavailableConnections)
        XCTAssertEqual(diagnosis.blockingConnections.map(\.id), ["lift"])
    }

    func testRouteAvoidsPassingThroughARoom() {
        let map = TestSupport.map(
            landmarks: [TestSupport.landmark("a"), TestSupport.landmark("hall", kind: .room), TestSupport.landmark("b")],
            connections: [
                TestSupport.connection("a-hall", "a", "hall", length: 5),
                TestSupport.connection("hall-b", "hall", "b", length: 5),
                TestSupport.connection("long-way", "a", "b", length: 40),
            ]
        )
        let route = RoutePlanner(map: map).route(from: "a", to: "b").successValue
        XCTAssertEqual(route.map(legIDs), ["long-way"])
        // A room is still fine as the start or the destination.
        XCTAssertEqual(RoutePlanner(map: map).route(from: "hall", to: "b").successValue.map(legIDs), ["hall-b"])
        XCTAssertEqual(RoutePlanner(map: map).route(from: "a", to: "hall").successValue.map(legIDs), ["a-hall"])
    }

    func testOnlyWayThroughARoomIsNoRoute() {
        let map = TestSupport.map(
            landmarks: [TestSupport.landmark("a"), TestSupport.landmark("hall", kind: .room), TestSupport.landmark("b")],
            connections: [TestSupport.connection("a-hall", "a", "hall"), TestSupport.connection("hall-b", "hall", "b")]
        )
        XCTAssertEqual(RoutePlanner(map: map).route(from: "a", to: "b").failureValue,
                       .noSuitableRoute(NoRouteDiagnosis(reason: .notConnected, blockingConnections: [])))
    }

    func testRoutingCostCanOverrideLength() {
        // The elevator is physically short but slow (waiting), so the corridor wins.
        let map = TestSupport.map(
            landmarks: ["a", "b"].map { TestSupport.landmark($0) },
            connections: [
                TestSupport.connection("lift", "a", "b", type: .elevator, length: 2, cost: 40),
                TestSupport.connection("hall", "a", "b", type: .corridor, length: 30),
            ]
        )
        let route = RoutePlanner(map: map).route(from: "a", to: "b").successValue
        XCTAssertEqual(route.map(legIDs), ["hall"])
    }
}
