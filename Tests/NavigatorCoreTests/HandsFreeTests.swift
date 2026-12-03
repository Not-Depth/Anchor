import XCTest
@testable import NavigatorCore

final class HandsFreeTests: XCTestCase {
    private func demoRoute() throws -> Route {
        try XCTUnwrap(RoutePlanner(map: try TestSupport.campusMap()).route(from: "room-203", to: "restrooms-3").successValue)
    }

    // MARK: Profile

    func testTheDemoRouteIsHandsFreeAndMatchesTheMap() throws {
        let route = try demoRoute()
        let profile = try XCTUnwrap(HandsFreeRoute.profile(for: route), "profile no longer matches the map's route")
        XCTAssertEqual(profile.legs.map(\.connectionID), route.legs.map(\.connection.id))
    }

    func testEveryProfileStillMatchesItsRoute() throws {
        let planner = RoutePlanner(map: try TestSupport.campusMap())
        for profile in HandsFreeRoute.all {
            let route = try XCTUnwrap(planner.route(from: profile.startID, to: profile.destinationID).successValue)
            XCTAssertNotNil(HandsFreeRoute.profile(for: route), "\(profile.startID) → \(profile.destinationID)")
        }
    }

    func testOtherRoutesStillNeedConfirming() throws {
        let route = try XCTUnwrap(RoutePlanner(map: try TestSupport.campusMap()).route(from: "north-entrance", to: "room-301").successValue)
        let guidance = RouteGuidance(route: route)
        XCTAssertFalse(guidance.isHandsFree)
        XCTAssertEqual(guidance.currentIndex, 0)
        XCTAssertTrue(guidance.steps.allSatisfy { $0.handsFreeGoal == nil })
    }

    func testHandsFreeGuidanceStartsWalkingRightAway() throws {
        let guidance = RouteGuidance(route: try demoRoute())
        XCTAssertTrue(guidance.isHandsFree)
        XCTAssertEqual(guidance.current.kind, .travel(legIndex: 0))
        XCTAssertEqual(guidance.current.handsFreeGoal, .walk(meters: 6))
        let elevator = try XCTUnwrap(guidance.steps.first { $0.floorChange != nil })
        XCTAssertEqual(elevator.handsFreeGoal, .changeFloor(try XCTUnwrap(elevator.floorChange)))
        XCTAssertTrue(guidance.steps.filter { if case .travel = $0.kind { true } else { false } }.allSatisfy { $0.handsFreeGoal != nil })
    }

    // MARK: Tracker

    private func point(_ x: Float, _ z: Float, y: Float = 1.4) -> WorldPoint {
        WorldPoint(x: x, y: y, z: z)
    }

    func testWalkingStepEndsAfterMostOfItsDistance() {
        var tracker = HandsFreeTracker()
        tracker.begin(.walk(meters: 10))
        var done = false
        var z: Float = 0
        var updates = 0
        while !done, updates < 200 {
            done = tracker.update(position: point(0, z))
            z -= 0.3
            updates += 1
        }
        XCTAssertTrue(done)
        XCTAssertEqual(tracker.walked, 8.5, accuracy: 0.35, "done at 85% of 10 m")
        XCTAssertEqual(tracker.remaining ?? 0, 1.5, accuracy: 0.35)
    }

    func testSwayingInPlaceDoesNotCount() {
        var tracker = HandsFreeTracker()
        tracker.begin(.walk(meters: 5))
        for i in 0..<400 {
            let wobble: Float = i % 2 == 0 ? 0.05 : -0.05
            XCTAssertFalse(tracker.update(position: point(wobble, wobble)))
        }
        XCTAssertEqual(tracker.walked, 0)
    }

    func testATrackingJumpIsNotWalking() {
        var tracker = HandsFreeTracker()
        tracker.begin(.walk(meters: 10))
        _ = tracker.update(position: point(0, 0))
        XCTAssertFalse(tracker.update(position: point(0, -20)), "a 20 m jump is ARKit relocating")
        XCTAssertEqual(tracker.walked, 0)
        _ = tracker.update(position: point(0, -21))
        XCTAssertEqual(tracker.walked, 1, accuracy: 0.01, "counting resumes from the new place")
    }

    func testElevatorStepEndsWhenTheBarometerSensesTheFloor() throws {
        var tracker = HandsFreeTracker()
        let up = try XCTUnwrap(ExpectedFloorChange(fromLevel: 2, toLevel: 3))
        tracker.begin(.changeFloor(up))
        XCTAssertFalse(tracker.update(position: point(0, 0)))
        XCTAssertFalse(tracker.update(position: point(1, 0)), "walking into the elevator doesn't end it")
        XCTAssertTrue(tracker.update(position: point(1, 0), floorChangeSensed: true))
    }

    func testElevatorStepEndsWhenTheCameraRisesAFloor() throws {
        var tracker = HandsFreeTracker()
        tracker.begin(.changeFloor(try XCTUnwrap(ExpectedFloorChange(fromLevel: 2, toLevel: 3))))
        XCTAssertFalse(tracker.update(position: point(0, 0, y: 1.4)))
        XCTAssertFalse(tracker.update(position: point(0, 0, y: 2.5)))
        XCTAssertTrue(tracker.update(position: point(0, 0, y: 4.2)))
        // Going down instead doesn't count.
        tracker.begin(.changeFloor(try XCTUnwrap(ExpectedFloorChange(fromLevel: 2, toLevel: 3))))
        _ = tracker.update(position: point(0, 0, y: 1.4))
        XCTAssertFalse(tracker.update(position: point(0, 0, y: -2)))
    }

    func testCuesAreSpokenBeforeTheInstruction() {
        let step = GuidanceStep(kind: .travel(legIndex: 0), progressLabel: "Step 2 of 9", instruction: "Walk.",
                                arrivalCue: "A door.", confirmLabel: nil, details: [], directionCue: "Turn left.")
        XCTAssertEqual(step.spokenPhrases, ["Turn left.", "Walk. Arrival cue: A door."])
    }
}
