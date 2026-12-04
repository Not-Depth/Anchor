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

    func testOtherRoutesMoveOnByThemselvesUsingMapLengths() throws {
        let route = try XCTUnwrap(RoutePlanner(map: try TestSupport.campusMap()).route(from: "north-entrance", to: "room-301").successValue)
        let guidance = RouteGuidance(route: route)
        XCTAssertTrue(guidance.isHandsFree)
        XCTAssertEqual(guidance.handsFree?.isMeasured, false)
        XCTAssertEqual(guidance.currentIndex, 1, "starts walking right away")
        for step in guidance.steps {
            guard case .travel(let legIndex) = step.kind else { continue }
            let leg = route.legs[legIndex]
            if let floorChange = step.floorChange {
                XCTAssertEqual(step.handsFreeGoal, .changeFloor(floorChange))
            } else {
                XCTAssertEqual(step.handsFreeGoal, .walk(meters: leg.connection.lengthMeters ?? HandsFreeRoute.unknownLength))
            }
            XCTAssertNil(step.directionCue, "no cues without a walk on site")
        }
    }

    func testEveryRouteMovesOnByItself() throws {
        let map = try TestSupport.campusMap()
        let planner = RoutePlanner(map: map)
        for start in map.startLandmarks.prefix(12) {
            for destination in map.destinationLandmarks where destination.id != start.id {
                guard let route = planner.route(from: start.id, to: destination.id).successValue else { continue }
                let guidance = RouteGuidance(route: route)
                XCTAssertTrue(guidance.steps.allSatisfy { step in
                    if case .travel = step.kind { return step.handsFreeGoal != nil }
                    return true
                }, "\(start.id) → \(destination.id)")
            }
        }
    }

    func testTheDemoRouteUsesItsMeasuredProfile() throws {
        XCTAssertEqual(RouteGuidance(route: try demoRoute()).handsFree?.isMeasured, true)
    }

    func testHandsFreeGuidanceStartsWalkingRightAway() throws {
        let guidance = RouteGuidance(route: try demoRoute())
        XCTAssertTrue(guidance.isHandsFree)
        XCTAssertEqual(guidance.current.kind, .travel(legIndex: 0))
        XCTAssertEqual(guidance.current.handsFreeGoal, .walk(meters: 3, turn: .left))
        XCTAssertNotNil(guidance.current.directionCue)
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

    // MARK: Turns

    /// The direction `degrees` clockwise from ARKit's −z ("ahead" at the start).
    private func facing(_ degrees: Float) -> FloorVector {
        let r = degrees * .pi / 180
        return FloorVector(x: sin(r), z: -cos(r))
    }

    /// Walks `meters` straight along `degrees`, 0.24 m per update (0.95 m/s at 4 updates a
    /// second). Returns whether the step ended, and where the walk got to.
    private func walk(_ tracker: inout HandsFreeTracker, from start: WorldPoint, degrees: Float, meters: Float,
                      floorChangeSensed: Bool = false) -> (done: Bool, at: WorldPoint) {
        var p = start
        let d = facing(degrees)
        var gone: Float = 0
        while gone < meters {
            let step = min(0.24, meters - gone)
            p = WorldPoint(x: p.x + d.x * step, y: p.y, z: p.z + d.z * step)
            gone += step
            if tracker.update(position: p, facing: d, floorChangeSensed: floorChangeSensed) { return (true, p) }
        }
        return (false, p)
    }

    /// Turns on the spot from one direction to another over a second.
    private func turn(_ tracker: inout HandsFreeTracker, at p: WorldPoint, from a: Float, to b: Float) -> Bool {
        for i in 1...4 {
            if tracker.update(position: p, facing: facing(a + (b - a) * Float(i) / 4)) { return true }
        }
        return false
    }

    func testAStepThatEndsWithATurnWaitsForTheTurn() {
        var tracker = HandsFreeTracker()
        tracker.begin(.walk(meters: 21, turn: .left))
        let walked = walk(&tracker, from: point(0, 0), degrees: 0, meters: 18)
        XCTAssertFalse(walked.done, "still walking: the elevators aren't reached yet")
        XCTAssertFalse(turn(&tracker, at: walked.at, from: 0, to: 90), "a right turn isn't the turn")
        XCTAssertTrue(turn(&tracker, at: walked.at, from: 90, to: -30), "the left turn ends it")
    }

    func testATurnAtTheStartOfAStepDoesNotEndIt() {
        // Out of the elevator, a left turn after 2 m, then the long hallway.
        var tracker = HandsFreeTracker()
        tracker.begin(.walk(meters: 14, turn: .left))
        let out = walk(&tracker, from: point(0, 0), degrees: 0, meters: 2)
        XCTAssertFalse(turn(&tracker, at: out.at, from: 0, to: -90))
        XCTAssertFalse(walk(&tracker, from: out.at, degrees: -90, meters: 10).done)
    }

    func testAMissedTurnStillMovesOnEventually() {
        var tracker = HandsFreeTracker()
        tracker.begin(.walk(meters: 10, turn: .left))
        let result = walk(&tracker, from: point(0, 0), degrees: 0, meters: 20)
        XCTAssertTrue(result.done)
        XCTAssertEqual(tracker.walked, 10, accuracy: 0.3, "walking past without turning still moves on, at the full distance")
    }

    func testAnEarlyEndedStepCarriesOverToTheNext() {
        var tracker = HandsFreeTracker()
        tracker.begin(.walk(meters: 10))
        XCTAssertTrue(walk(&tracker, from: point(0, 0), degrees: 0, meters: 20).done)
        XCTAssertEqual(tracker.leftover, -1.5, accuracy: 0.3, "ended at 85%: 1.5 m of it still to walk")
        tracker.begin(.walk(meters: 20, turn: .left), carry: tracker.leftover)
        XCTAssertEqual(tracker.remaining ?? 0, 21.5, accuracy: 0.3)
        // Turn-ended and floor steps leave nothing over.
        XCTAssertEqual(tracker.leftover, 0)
    }

    // MARK: The walk in the video

    /// Replays the walk from the video (Classroom 203 → Restrooms 307 and 308) through the
    /// guidance and checks every step moves on by itself, at the right place.
    func testTheVideoWalkMovesThroughEveryStepByItself() throws {
        var guidance = RouteGuidance(route: try demoRoute())
        var tracker = HandsFreeTracker()
        var log: [String] = []
        var p = point(0, 0)

        func begin(carry: Double = 0) { tracker.begin(guidance.current.handsFreeGoal, carry: carry) }
        func advance(_ label: String) { log.append(label); let carry = tracker.leftover; guidance.confirmCurrentStep(); begin(carry: carry) }
        begin()

        // Out of the classroom door (about 3 m), then left with the railing on the right.
        var r = walk(&tracker, from: p, degrees: 90, meters: 2.4); p = r.at
        XCTAssertFalse(r.done)
        XCTAssertTrue(turn(&tracker, at: p, from: 90, to: 0)); advance("out of the classroom")

        // Straight down the corridor and hallway to the elevators (about 26 m), with three steps.
        var heading: Float = 0
        var walkedSoFar: Float = 0
        while guidance.current.handsFreeGoal.map({ if case .walk(_, nil) = $0 { true } else { false } }) == true {
            r = walk(&tracker, from: p, degrees: heading, meters: 26 - walkedSoFar)
            walkedSoFar += (r.at.flat - p.flat).length; p = r.at
            XCTAssertTrue(r.done)
            advance("straight step ends after \(Int(walkedSoFar)) m")
        }
        r = walk(&tracker, from: p, degrees: heading, meters: 25.5 - walkedSoFar); p = r.at
        XCTAssertFalse(r.done, "the hallway step lasts to the elevators")
        XCTAssertTrue(turn(&tracker, at: p, from: 0, to: -90)); advance("turned left to the elevators")
        heading = -90

        // Elevator: walk in, turn around, ride up; the barometer senses Floor 3.
        XCTAssertEqual(guidance.current.floorChange?.direction, .up)
        r = walk(&tracker, from: p, degrees: heading, meters: 2); p = r.at
        XCTAssertFalse(r.done)
        XCTAssertFalse(turn(&tracker, at: p, from: -90, to: 90))
        XCTAssertTrue(tracker.update(position: p, floorChangeSensed: true)); advance("Floor 3")
        heading = 90

        // Floor 3: out to the railing and left (its own step), along the hallway, then
        // "Turn left now" into the passage.
        XCTAssertEqual(guidance.current.directionCue?.hasPrefix("Walk straight out of the elevator"), true)
        r = walk(&tracker, from: p, degrees: heading, meters: 2.6); p = r.at
        XCTAssertFalse(r.done)
        XCTAssertTrue(turn(&tracker, at: p, from: 90, to: 0)); advance("turned left at the railing")
        XCTAssertEqual(guidance.current.directionCue, "I'll tell you when to turn left.")
        r = walk(&tracker, from: p, degrees: 0, meters: 7.2); p = r.at
        XCTAssertFalse(r.done)
        XCTAssertTrue(turn(&tracker, at: p, from: 0, to: -90)); advance("left into the passage")
        XCTAssertEqual(guidance.current.directionCue?.hasPrefix("Turn left now"), true)
        r = walk(&tracker, from: p, degrees: -90, meters: 5.2); p = r.at
        XCTAssertFalse(r.done)
        XCTAssertTrue(turn(&tracker, at: p, from: -90, to: -180)); advance("restrooms on the left")

        XCTAssertTrue(guidance.isFinished, "\(log)")
        XCTAssertEqual(log.count, 8, "\(log)")
    }

    // MARK: Recorded distances and cues

    func testRecordedDistancesReplaceTheProfile() throws {
        let route = try demoRoute()
        let key = HandsFreeRoute.recordingKey(route: route, connectionID: "c203-south-hall")
        let guidance = RouteGuidance(route: route, recorded: [key: 15.2])
        let hallway = try XCTUnwrap(guidance.steps.first { $0.directionCue?.contains("I'll tell you when the elevators") == true })
        XCTAssertEqual(hallway.handsFreeGoal, .walk(meters: 15.2, turn: .left), "keeps the turn, takes the recorded distance")
        XCTAssertEqual(key, "room-203>restrooms-3|c203-south-hall")
        // Other routes' recordings, nonsense values and floor steps are left alone.
        let elevator = try XCTUnwrap(RouteGuidance(route: route, recorded: [key: 0]).steps.first { $0.floorChange != nil })
        XCTAssertNotNil(elevator.handsFreeGoal)
        XCTAssertEqual(RouteGuidance(route: route, recorded: [key: 0]).steps.first { $0.directionCue == hallway.directionCue }?.handsFreeGoal,
                       .walk(meters: 12, turn: .left))
    }

    func testTheElevatorsAreAnnouncedWhenYouReachThem() throws {
        let guidance = RouteGuidance(route: try demoRoute())
        let elevator = try XCTUnwrap(guidance.steps.first { $0.floorChange != nil })
        XCTAssertEqual(elevator.spokenPhrases.first?.hasPrefix("The elevators are on your left now."), true)
        let arrived = try XCTUnwrap(guidance.steps.last)
        XCTAssertEqual(arrived.spokenPhrases, ["You have arrived at Floor 3 restroom.",
                                               "Your destination is on your left. Men's is on the left, and women's is on the right."])
    }

    func testTheHallwayAfterTheElevatorIsTwoSteps() throws {
        let route = try demoRoute()
        let guidance = RouteGuidance(route: route)
        let hallway = guidance.steps.filter {
            guard case .travel(let i) = $0.kind else { return false }
            return route.legs[i].connection.id == "c309-north-hall"
        }
        XCTAssertEqual(hallway.map(\.partIndex), [0, 1])
        XCTAssertEqual(hallway.map(\.handsFreeGoal), [.walk(meters: 3, turn: .left), .walk(meters: 7.6, turn: .left)])
        XCTAssertNil(hallway[0].arrivalCue, "the landmark's cue comes with the last part")
        XCTAssertNotNil(hallway[1].arrivalCue)
        XCTAssertEqual(guidance.steps.last?.progressLabel, "Step \(guidance.steps.count) of \(guidance.steps.count)")
        // A recorded distance for a part replaces just that part.
        let key = HandsFreeRoute.recordingKey(route: route, connectionID: "c309-north-hall", part: 1)
        XCTAssertEqual(key, "room-203>restrooms-3|c309-north-hall#1")
        let recorded = RouteGuidance(route: route, recorded: [key: 12.5]).steps.filter { $0.partIndex != nil }
        XCTAssertEqual(recorded.map(\.handsFreeGoal), [.walk(meters: 3, turn: .left), .walk(meters: 12.5, turn: .left)])
    }

    // MARK: Learning where the turn is

    func testTurningTowardTheElevatorsTeachesTheRealDistance() {
        var tracker = HandsFreeTracker()
        tracker.begin(.walk(meters: 12, turn: .left))
        let walked = walk(&tracker, from: point(0, 0), degrees: 0, meters: 9)
        XCTAssertFalse(walked.done)
        XCTAssertTrue(turn(&tracker, at: walked.at, from: 0, to: -90), "pointing the camera at the elevators")
        XCTAssertEqual(tracker.learnedDistance ?? 0, 9, accuracy: 0.5, "next time the step ends at 9 m, turning or not")
    }

    func testNothingIsLearnedFromWalkingPastOrFromAnEarlyGlance() {
        var tracker = HandsFreeTracker()
        tracker.begin(.walk(meters: 12, turn: .left))
        XCTAssertTrue(walk(&tracker, from: point(0, 0), degrees: 0, meters: 20).done)
        XCTAssertNil(tracker.learnedDistance, "ended at the full distance: nothing new learned")

        tracker.begin(.walk(meters: 12, turn: .left))
        let early = walk(&tracker, from: point(0, 0), degrees: 0, meters: 6.5)
        XCTAssertTrue(turn(&tracker, at: early.at, from: 0, to: -90))
        XCTAssertNil(tracker.learnedDistance, "under 60% of the step: a glance, not the elevators")

        tracker.begin(.walk(meters: 7.2))
        XCTAssertTrue(walk(&tracker, from: point(0, 0), degrees: 0, meters: 10).done)
        XCTAssertNil(tracker.learnedDistance, "straight steps don't learn")
    }
}
