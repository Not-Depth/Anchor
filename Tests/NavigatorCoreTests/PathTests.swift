import XCTest
@testable import NavigatorCore

// MARK: - A tiny synthetic LiDAR

/// Renders depth frames of simple scenes (floor, walls, boxes, poles), so the path-aware
/// logic can be tested end to end without an iPhone.
private struct SyntheticScene {
    enum Shape {
        /// Axis-aligned box from `min` to `max`.
        case box(min: WorldPoint, max: WorldPoint)
        /// Vertical cylinder standing on the floor.
        case pole(x: Float, z: Float, radius: Float, height: Float)
    }

    var floorHeight: Float = 0
    var shapes: [Shape] = []
    /// ARKit confidence given to depth that lands on a shape (the floor is always high).
    /// Medium imitates glare and reflections on a shiny floor.
    var shapeConfidence: UInt8 = 2

    static let width = 256
    static let height = 192
    /// About what ARKit reports for the depth map of an iPhone Pro's main camera.
    static let intrinsics = CameraIntrinsics(fx: 1450, fy: 1450, cx: 960, cy: 720).scaled(by: 256 / 1920)

    /// A portrait phone at `position`, facing `yaw` (0 = world −z, 90° = +x) and tilted
    /// down by `pitchDown`, the way someone holds it while walking.
    static func pose(at position: WorldPoint, yawDegrees: Float = 0, pitchDownDegrees: Float = 20) -> CameraPose {
        let yaw = yawDegrees * .pi / 180
        let pitch = pitchDownDegrees * .pi / 180
        let facing = (x: sin(yaw), z: -cos(yaw))
        let forward = (x: facing.x * cos(pitch), y: -sin(pitch), z: facing.z * cos(pitch))
        let zAxis = (x: -forward.x, y: -forward.y, z: -forward.z)
        // In portrait, the camera's y axis points to the person's right.
        let yAxis = (x: -facing.z, y: Float(0), z: facing.x)
        let xAxis = (x: yAxis.y * zAxis.z - yAxis.z * zAxis.y,
                     y: yAxis.z * zAxis.x - yAxis.x * zAxis.z,
                     z: yAxis.x * zAxis.y - yAxis.y * zAxis.x)
        return CameraPose(columns: [xAxis.x, xAxis.y, xAxis.z, 0,
                                    yAxis.x, yAxis.y, yAxis.z, 0,
                                    zAxis.x, zAxis.y, zAxis.z, 0,
                                    position.x, position.y, position.z, 1])
    }

    func frame(pose: CameraPose, time: TimeInterval) -> DepthFrame {
        let k = Self.intrinsics
        let c = pose.columns
        let origin = pose.position
        var depths = [Float](repeating: 0, count: Self.width * Self.height)
        var confidences = [UInt8](repeating: 2, count: depths.count)
        for v in 0..<Self.height {
            for u in 0..<Self.width {
                // Ray with a z-depth of 1 in camera space, turned into the world.
                let cx = (Float(u) - k.cx) / k.fx
                let cy = -(Float(v) - k.cy) / k.fy
                let direction = WorldPoint(x: c[0] * cx + c[4] * cy - c[8],
                                           y: c[1] * cx + c[5] * cy - c[9],
                                           z: c[2] * cx + c[6] * cy - c[10])
                let depth = hit(from: origin, direction: direction) ?? 0
                depths[v * Self.width + u] = depth
                if depth > 0, origin.y + direction.y * depth > floorHeight + 0.01 {
                    confidences[v * Self.width + u] = shapeConfidence
                }
            }
        }
        return DepthFrame(width: Self.width, height: Self.height, depths: depths,
                          confidences: confidences,
                          intrinsics: k, pose: pose, timestamp: time)
    }

    private func hit(from o: WorldPoint, direction d: WorldPoint) -> Float? {
        var best: Float?
        func consider(_ t: Float) { if t > 0.01, best == nil || t < best! { best = t } }
        if d.y < -1e-5 { consider((floorHeight - o.y) / d.y) }
        for shape in shapes {
            switch shape {
            case .box(let lo, let hi):
                var tMin = -Float.infinity, tMax = Float.infinity
                for (oc, dc, l, h) in [(o.x, d.x, lo.x, hi.x), (o.y, d.y, lo.y, hi.y), (o.z, d.z, lo.z, hi.z)] {
                    if abs(dc) < 1e-6 {
                        if oc < l || oc > h { tMin = .infinity }
                    } else {
                        let a = (l - oc) / dc, b = (h - oc) / dc
                        tMin = max(tMin, min(a, b))
                        tMax = min(tMax, max(a, b))
                    }
                }
                if tMin <= tMax { consider(tMin) }
            case .pole(let px, let pz, let r, let top):
                let ox = o.x - px, oz = o.z - pz
                let a = d.x * d.x + d.z * d.z, b = 2 * (ox * d.x + oz * d.z), cc = ox * ox + oz * oz - r * r
                let disc = b * b - 4 * a * cc
                guard a > 1e-8, disc >= 0 else { continue }
                let t = (-b - disc.squareRoot()) / (2 * a)
                let y = o.y + d.y * t
                if y >= floorHeight && y <= top { consider(t) }
            }
        }
        return best.flatMap { $0 < 6 ? $0 : nil }
    }
}

/// Walks a scene in straight steps and returns the last snapshot.
private func walk(_ scene: SyntheticScene, from start: WorldPoint, velocity: FloorVector, seconds: Double,
                  yawDegrees: Float = 0, into path: inout PathScene) -> [PathSnapshot] {
    var snapshots: [PathSnapshot] = []
    let steps = Int(seconds * 10)
    for i in 0...steps {
        let t = Double(i) / 10
        let p = WorldPoint(x: start.x + velocity.x * Float(t), y: start.y, z: start.z + velocity.z * Float(t))
        let frame = scene.frame(pose: SyntheticScene.pose(at: p, yawDegrees: yawDegrees), time: 100 + t)
        snapshots.append(path.process(frame, detectedFloorHeight: nil, detectedPeople: nil))
    }
    return snapshots
}

// MARK: - Geometry

final class PathGeometryTests: XCTestCase {
    func testCenterPixelIsStraightAhead() {
        let frame = DepthFrame(width: 4, height: 4, depths: [], confidences: nil,
                               intrinsics: CameraIntrinsics(fx: 2, fy: 2, cx: 2, cy: 2),
                               pose: SyntheticScene.pose(at: WorldPoint(x: 0, y: 1.4, z: 0), pitchDownDegrees: 0),
                               timestamp: 0)
        let point = frame.worldPoint(x: 2, y: 2, depth: 3)
        XCTAssertEqual(point.x, 0, accuracy: 1e-5)
        XCTAssertEqual(point.y, 1.4, accuracy: 1e-5)
        XCTAssertEqual(point.z, -3, accuracy: 1e-5)
    }

    func testTopOfTheLandscapeImageIsThePersonsRight() {
        // ARKit's image is landscape; held in portrait, its top edge is on the right.
        let frame = DepthFrame(width: 4, height: 4, depths: [], confidences: nil,
                               intrinsics: CameraIntrinsics(fx: 2, fy: 2, cx: 2, cy: 2),
                               pose: SyntheticScene.pose(at: WorldPoint(x: 0, y: 1.4, z: 0), pitchDownDegrees: 0),
                               timestamp: 0)
        XCTAssertGreaterThan(frame.worldPoint(x: 2, y: 0, depth: 3).x, 0.5)
        XCTAssertGreaterThan(frame.worldPoint(x: 0, y: 2, depth: 3).y, 2.0)  // and its left edge is up
    }

    func testFacingIgnoresTilt() throws {
        let facing = try XCTUnwrap(SyntheticScene.pose(at: WorldPoint(x: 0, y: 1, z: 0), yawDegrees: 90, pitchDownDegrees: 40).facing)
        XCTAssertEqual(facing.x, 1, accuracy: 1e-4)
        XCTAssertEqual(facing.z, 0, accuracy: 1e-4)
        XCTAssertNil(SyntheticScene.pose(at: WorldPoint(x: 0, y: 1, z: 0), pitchDownDegrees: 89).facing)
    }

    func testVisionBoxesMapToTheLandscapeDepthMap() {
        // Right half of the portrait picture = top half of the landscape depth map.
        XCTAssertEqual(PixelRect.fromPortraitVisionBox(minX: 0.5, minY: 0, maxX: 1, maxY: 1, depthWidth: 256, depthHeight: 192),
                       PixelRect(x: 0..<256, y: 0..<96))
        // Top half of the portrait picture (Vision's y grows upward) = left half of the map.
        XCTAssertEqual(PixelRect.fromPortraitVisionBox(minX: 0, minY: 0.5, maxX: 1, maxY: 1, depthWidth: 256, depthHeight: 192),
                       PixelRect(x: 0..<128, y: 0..<192))
        XCTAssertNil(PixelRect.fromPortraitVisionBox(minX: 0.5, minY: 0.5, maxX: 0.5, maxY: 0.5, depthWidth: 256, depthHeight: 192))
    }

    func testLowConfidenceAndOutOfRangePixelsAreSkipped() {
        let frame = DepthFrame(width: 2, height: 1, depths: [1.0, 9.0], confidences: [0, 2],
                               intrinsics: CameraIntrinsics(fx: 1, fy: 1, cx: 1, cy: 0.5), pose: .identity, timestamp: 0)
        XCTAssertNil(frame.depth(x: 0, y: 0))  // low confidence
        XCTAssertNil(frame.depth(x: 1, y: 0))  // beyond LiDAR range
        XCTAssertEqual(frame.worldPoints(step: 1), [])
    }

    func testFloorIsEstimatedFromWhatLiDARSees() throws {
        let scene = SyntheticScene(floorHeight: 0.02)
        let frame = scene.frame(pose: SyntheticScene.pose(at: WorldPoint(x: 0, y: 1.4, z: 0), pitchDownDegrees: 30), time: 0)
        let floor = try XCTUnwrap(FloorEstimate.fromPoints(frame.worldPoints(step: 4), cameraHeight: 1.4))
        XCTAssertEqual(floor, 0.02, accuracy: 0.03)
        // Pointing at the ceiling, there's no floor to see.
        XCTAssertNil(FloorEstimate.fromPoints([], cameraHeight: 1.4))
    }
}

// MARK: - Motion

final class MotionTrackerTests: XCTestCase {
    private func feed(_ tracker: inout MotionTracker, seconds: Double, position: (Double) -> FloorVector,
                      facing: (Double) -> FloorVector?) -> MotionState {
        var state = MotionState()
        for i in 0...Int(seconds * 10) {
            let t = Double(i) / 10
            let p = position(t)
            state = tracker.update(position: WorldPoint(x: p.x, y: 1.4, z: p.z), facing: facing(t), time: t)
        }
        return state
    }

    func testWalkingGivesSpeedAndDirection() throws {
        var tracker = MotionTracker()
        let state = feed(&tracker, seconds: 2, position: { FloorVector(x: 0, z: Float(-1.2 * $0)) },
                         facing: { _ in FloorVector(x: 0.3, z: -0.95).normalized })
        XCTAssertTrue(state.isWalking)
        XCTAssertEqual(state.speed, 1.2, accuracy: 0.05)
        // Heading follows the feet, not where the phone points.
        let heading = try XCTUnwrap(state.heading)
        XCTAssertEqual(heading.z, -1, accuracy: 0.01)
        XCTAssertFalse(state.suddenMovement)
    }

    func testStandingStillUsesTheFacingDirection() throws {
        var tracker = MotionTracker()
        let state = feed(&tracker, seconds: 2, position: { _ in FloorVector(x: 0.01, z: 0) },
                         facing: { _ in FloorVector(x: 1, z: 0) })
        XCTAssertFalse(state.isWalking)
        XCTAssertEqual(try XCTUnwrap(state.heading).x, 1, accuracy: 1e-4)
    }

    func testSharpTurnIsASuddenMovementButASlowTurnIsNot() {
        var sharp = MotionTracker()
        let turned = feed(&sharp, seconds: 1.5, position: { _ in .zero }, facing: { t in
            let angle = Float(min(max((t - 1.0) / 0.3, 0), 1)) * .pi / 2  // 90° in 0.3 s
            return FloorVector(x: sin(angle), z: -cos(angle))
        })
        XCTAssertTrue(turned.suddenMovement)

        var slow = MotionTracker()
        let gentle = feed(&slow, seconds: 4, position: { _ in .zero }, facing: { t in
            let angle = Float(t / 4) * .pi / 2  // 90° in 4 s
            return FloorVector(x: sin(angle), z: -cos(angle))
        })
        XCTAssertFalse(gentle.suddenMovement)
    }

    func testLungeIsASuddenMovement() {
        var tracker = MotionTracker()
        let state = feed(&tracker, seconds: 2, position: { t in
            FloorVector(x: 0, z: t < 1.5 ? 0 : Float(-1.6 * (t - 1.5)))
        }, facing: { _ in FloorVector(x: 0, z: -1) })
        XCTAssertTrue(state.suddenMovement)
    }
}

// MARK: - Map and hazard kinds

final class PathHazardTests: XCTestCase {
    /// Fills a block of the map with points, several per cell, seen at `time`.
    /// Adds a block of points, seen in `frames` frames a tenth of a second apart (enough by
    /// default for even low things to count).
    private func block(_ map: inout ObstacleMap, x: ClosedRange<Float>, z: ClosedRange<Float>,
                       heights: ClosedRange<Float>, time: TimeInterval = 0, frames: Int = ObstacleMap.lowObjectFrames) {
        var points: [WorldPoint] = []
        for x in stride(from: x.lowerBound, through: x.upperBound, by: 0.03) {
            for z in stride(from: z.lowerBound, through: z.upperBound, by: 0.03) {
                for y in stride(from: heights.lowerBound, through: heights.upperBound, by: 0.05) {
                    points.append(WorldPoint(x: x, y: y, z: z))
                }
            }
        }
        for frame in 0..<frames {
            map.add(points, floorHeight: 0, time: time + Double(frame) / 10)
        }
    }

    private func nearest(_ map: ObstacleMap, lookAhead: Float = 4) -> PathHazard? {
        PathHazardFinder.nearest(in: map, from: .zero, heading: FloorVector(x: 0, z: -1), lookAhead: lookAhead)
    }

    func testWallAhead() throws {
        var map = ObstacleMap()
        block(&map, x: -1.5...1.5, z: -2.05 ... -2.0, heights: 0.1...1.9)
        let hazard = try XCTUnwrap(nearest(map))
        XCTAssertEqual(hazard.kind, .wall)
        XCTAssertEqual(hazard.distance, 2.0, accuracy: 0.11)
    }

    func testLightPostIsAnObstacle() {
        // Poles and posts aren't a kind of their own.
        var map = ObstacleMap()
        block(&map, x: -0.1...0.1, z: -1.6 ... -1.45, heights: 0.1...1.9)
        XCTAssertEqual(nearest(map)?.kind, .obstacle)
    }

    func testClearingAroundAPersonRemovesWhatWasMappedOfThem() {
        var map = ObstacleMap()
        block(&map, x: -0.1...0.1, z: -1.6 ... -1.45, heights: 0.1...1.9)   // an arm, say
        block(&map, x: -1.5...1.5, z: -3.05 ... -3.0, heights: 0.1...1.9)   // a wall behind
        map.clear(around: FloorVector(x: 0, z: -1.5), radius: 0.7)
        XCTAssertEqual(nearest(map)?.kind, .wall)
    }

    func testRockIsSomethingOnTheFloor() {
        var map = ObstacleMap()
        block(&map, x: -0.15...0.15, z: -1.5 ... -1.3, heights: 0.1...0.25)
        XCTAssertEqual(nearest(map)?.kind, .floorObject)
    }

    func testAGlintOnAShinyFloorIsNotAnObject() {
        // A reflection: low, and only there for a frame or two before it moves.
        var map = ObstacleMap()
        block(&map, x: -0.15...0.15, z: -1.5 ... -1.3, heights: 0.1...0.25, frames: 2)
        XCTAssertNil(nearest(map))
        // A glint that wanders from frame to frame never settles in one place.
        var wandering = ObstacleMap()
        for i in 0..<10 {
            let z = -1.0 - Float(i) * 0.25
            block(&wandering, x: -0.05...0.05, z: z ... z + 0.05, heights: 0.1...0.15, time: Double(i) / 10, frames: 1)
        }
        XCTAssertNil(nearest(wandering))
    }

    func testTallThingsCountStraightAway() {
        var map = ObstacleMap()
        block(&map, x: -0.1...0.1, z: -1.5 ... -1.4, heights: 0.1...1.5, frames: 1)
        XCTAssertNotNil(nearest(map), "a post doesn't need to be seen for half a second")
    }

    func testWideLowEdgeIsAStep() {
        var map = ObstacleMap()
        block(&map, x: -1.5...1.5, z: -1.3 ... -1.2, heights: 0.1...0.18)
        XCTAssertEqual(nearest(map)?.kind, .step)
    }

    func testBenchIsAnObstacle() {
        var map = ObstacleMap()
        block(&map, x: -0.3...0.3, z: -2 ... -1.6, heights: 0.4...0.8)
        XCTAssertEqual(nearest(map)?.kind, .obstacle)
    }

    func testThingsBesideOrBehindThePathAreIgnored() {
        var map = ObstacleMap()
        block(&map, x: 0.7...1.2, z: -2.5 ... -1.0, heights: 0.1...1.9)  // to the right
        block(&map, x: -0.3...0.3, z: 1.0...1.5, heights: 0.1...1.9)     // behind
        block(&map, x: -0.3...0.3, z: -6 ... -5.5, heights: 0.1...1.9)   // too far
        XCTAssertNil(nearest(map))
    }

    func testFloorNoiseAndStrayPointsAreIgnored() {
        var map = ObstacleMap()
        block(&map, x: -1...1, z: -3 ... -0.5, heights: 0.0...0.05)  // the floor itself
        map.add([WorldPoint(x: 0, y: 1, z: -1)], floorHeight: 0, time: 0)  // one stray point
        XCTAssertNil(nearest(map))
    }

    func testTheMapForgetsAfterAFewSeconds() {
        var map = ObstacleMap()
        block(&map, x: -0.1...0.1, z: -1.6 ... -1.45, heights: 0.1...1.9, time: 0)
        map.forget(olderThan: 2.5)
        XCTAssertNotNil(nearest(map))
        map.forget(olderThan: 3.5)
        XCTAssertNil(nearest(map))
    }
}

// MARK: - People

final class PersonTrackerTests: XCTestCase {
    private func person(at position: FloorVector, velocity: FloorVector) -> TrackedPerson {
        TrackedPerson(id: 1, position: position, velocity: velocity, lastSeen: 0)
    }

    func testSomeoneWalkingTowardYouIsAThreat() throws {
        let threat = try XCTUnwrap(PersonTracker.threat(from: person(at: FloorVector(x: 0, z: -3), velocity: FloorVector(x: 0, z: 1.2)),
                                                       userPosition: .zero, userVelocity: .zero))
        XCTAssertTrue(threat.approaching)
        XCTAssertEqual(threat.distance, 2.75, accuracy: 0.01)
    }

    func testWalkingIntoSomeoneStandingStillIsAThreat() throws {
        let threat = try XCTUnwrap(PersonTracker.threat(from: person(at: FloorVector(x: 0.2, z: -2), velocity: .zero),
                                                       userPosition: .zero, userVelocity: FloorVector(x: 0, z: -1)))
        XCTAssertFalse(threat.approaching)
    }

    func testPeopleWhoWillMissYouAreNotThreats() {
        // Crossing well ahead, walking alongside, or standing still while you stand still.
        XCTAssertNil(PersonTracker.threat(from: person(at: FloorVector(x: -2, z: -3), velocity: FloorVector(x: 1, z: 0)),
                                          userPosition: .zero, userVelocity: .zero))
        XCTAssertNil(PersonTracker.threat(from: person(at: FloorVector(x: 0, z: -2), velocity: FloorVector(x: 0, z: -1)),
                                          userPosition: .zero, userVelocity: FloorVector(x: 0, z: -1)))
        XCTAssertNil(PersonTracker.threat(from: person(at: FloorVector(x: 0, z: -1.5), velocity: .zero),
                                          userPosition: .zero, userVelocity: .zero))
    }

    // MARK: Which way they're moving

    private let north = FloorVector(x: 0, z: -1)  // the user faces -z; their right is +x

    private func movement(at position: FloorVector, velocity: FloorVector, userVelocity: FloorVector = .zero,
                          previous: PersonMovement? = nil) -> PersonMovement? {
        PersonTracker.threat(from: person(at: position, velocity: velocity), userPosition: .zero,
                             userVelocity: userVelocity, userHeading: north, previous: previous)?.movement
    }

    func testWalkingStraightAtYouIsHeadOn() {
        XCTAssertEqual(movement(at: FloorVector(x: 0.1, z: -3), velocity: FloorVector(x: 0, z: 1.2)), .headOn)
    }

    func testWalkingTowardYouButOffToOneSideIsPassing() {
        // Coming down the hallway 1 m to the user's left: they'll go by, so keep going.
        XCTAssertEqual(movement(at: FloorVector(x: -1, z: -3), velocity: FloorVector(x: 0, z: 1.2)), .passing(.left))
        XCTAssertEqual(movement(at: FloorVector(x: 1, z: -3), velocity: FloorVector(x: 0, z: 1.2)), .passing(.right))
        // Too far to the side to matter.
        XCTAssertNil(movement(at: FloorVector(x: 2.5, z: -3), velocity: FloorVector(x: 0, z: 1.2)))
    }

    func testSomeoneWhoVeersAroundYouChangesFromHeadOnToPassing() {
        // First heading straight at the user…
        let first = movement(at: FloorVector(x: 0, z: -3), velocity: FloorVector(x: 0, z: 1.2))
        XCTAssertEqual(first, .headOn)
        // …a slight drift stays head-on (no flip-flopping on noisy readings)…
        XCTAssertEqual(movement(at: FloorVector(x: 0.2, z: -2.6), velocity: FloorVector(x: 0.2, z: 1.2), previous: first), .headOn)
        // …then they step to the user's right to go around.
        XCTAssertEqual(movement(at: FloorVector(x: 0.9, z: -2.2), velocity: FloorVector(x: 0.3, z: 1.2), previous: .headOn),
                       .passing(.right))
    }

    func testPassingSideDoesNotFlipOnceSaid() {
        XCTAssertEqual(movement(at: FloorVector(x: -0.7, z: -2), velocity: FloorVector(x: 0.05, z: 1.2), previous: .passing(.left)),
                       .passing(.left))
    }

    func testSomeoneWhoHasGoneByIsNoLongerMentioned() {
        XCTAssertNil(movement(at: FloorVector(x: -0.9, z: 0.3), velocity: FloorVector(x: 0, z: 1.2)))
    }

    func testWalkingAcrossInFrontIsCrossing() {
        // The user walks forward; someone walks across where the user is about to be.
        let walking = FloorVector(x: 0, z: -1)
        XCTAssertEqual(movement(at: FloorVector(x: -1.5, z: -1.2), velocity: FloorVector(x: 1.2, z: 0), userVelocity: walking),
                       .crossing(from: .left))
        XCTAssertEqual(movement(at: FloorVector(x: 1.5, z: -1.2), velocity: FloorVector(x: -1.2, z: 0), userVelocity: walking),
                       .crossing(from: .right))
        // Standing still, someone crossing a meter ahead goes by without touching: nothing to say.
        XCTAssertNil(movement(at: FloorVector(x: -1.5, z: -1.2), velocity: FloorVector(x: 1.2, z: 0)))
    }

    func testCatchingUpWithSomeoneSlowerIsSameDirection() {
        XCTAssertEqual(movement(at: FloorVector(x: 0, z: -2), velocity: FloorVector(x: 0, z: -0.5),
                                userVelocity: FloorVector(x: 0, z: -1.3)), .sameDirection)
        // Walking away faster than the user: nothing to say.
        XCTAssertNil(movement(at: FloorVector(x: 0, z: -2), velocity: FloorVector(x: 0, z: -1.6),
                              userVelocity: FloorVector(x: 0, z: -1.0)))
    }

    func testTrackerFollowsThePersonAndMeasuresTheirSpeed() throws {
        var tracker = PersonTracker()
        tracker.update(detections: [FloorVector(x: 0, z: -4)], time: 0)
        tracker.update(detections: [FloorVector(x: 0, z: -3.6)], time: 0.33)
        tracker.update(detections: [FloorVector(x: 0, z: -3.2)], time: 0.66)
        XCTAssertEqual(tracker.people.count, 1)
        let tracked = try XCTUnwrap(tracker.people.first)
        XCTAssertEqual(tracked.id, 1)
        XCTAssertGreaterThan(tracked.velocity.z, 0.6)
        tracker.update(detections: [], time: 2)
        XCTAssertTrue(tracker.people.isEmpty)
    }
}

// MARK: - Whole scene

final class PathSceneTests: XCTestCase {
    func testWalkingTowardAWallFindsItAndItGetsCloser() throws {
        var path = PathScene()
        let scene = SyntheticScene(shapes: [.box(min: WorldPoint(x: -3, y: 0, z: -5.2), max: WorldPoint(x: 3, y: 2.5, z: -5))])
        let snapshots = walk(scene, from: WorldPoint(x: 0, y: 1.4, z: 0), velocity: FloorVector(x: 0, z: -1), seconds: 3, into: &path)
        let last = try XCTUnwrap(snapshots.last)
        XCTAssertTrue(last.motion.isWalking)
        XCTAssertTrue(last.floorKnown)
        let hazard = try XCTUnwrap(last.hazard)
        XCTAssertEqual(hazard.kind, .wall)
        XCTAssertEqual(hazard.distance, 2.0, accuracy: 0.25)
    }

    func testPoleInThePathIsAnObstacle() throws {
        var path = PathScene()
        let scene = SyntheticScene(shapes: [.pole(x: 0.1, z: -3.5, radius: 0.08, height: 3)])
        let snapshots = walk(scene, from: WorldPoint(x: 0, y: 1.4, z: 0), velocity: FloorVector(x: 0, z: -1), seconds: 1.5, into: &path)
        XCTAssertEqual(snapshots.last?.hazard?.kind, .obstacle)
    }

    func testHandsAreNeverMapped() throws {
        // A "hand" box in front of the camera: whatever is behind it isn't mapped.
        var path = PathScene()
        let scene = SyntheticScene(shapes: [.pole(x: 0, z: -2.0, radius: 0.08, height: 3)])
        let everything = PixelRect(x: 0..<SyntheticScene.width, y: 0..<SyntheticScene.height)
        for i in 0...10 {
            let pose = SyntheticScene.pose(at: WorldPoint(x: 0, y: 1.4, z: Float(-0.05 * Double(i))))
            let snapshot = path.process(scene.frame(pose: pose, time: 100 + Double(i) / 10), detectedFloorHeight: 0,
                                        detectedPeople: [], detectedHands: [everything])
            XCTAssertNil(snapshot.hazard)
            XCTAssertTrue(snapshot.objects.isEmpty)
        }
    }

    func testRockOnTheFloorIsFound() throws {
        var path = PathScene()
        let scene = SyntheticScene(shapes: [.box(min: WorldPoint(x: -0.15, y: 0, z: -3.1), max: WorldPoint(x: 0.15, y: 0.2, z: -2.8))])
        let snapshots = walk(scene, from: WorldPoint(x: 0, y: 1.4, z: 0), velocity: FloorVector(x: 0, z: -1), seconds: 1.0, into: &path)
        XCTAssertEqual(snapshots.last?.hazard?.kind, .floorObject)
    }

    func testLowConfidencePointsOnTheFloorAreIgnored() {
        // The same rock, but its depth comes back with medium confidence, as glare on a
        // polished floor does: it isn't reported.
        var path = PathScene()
        var scene = SyntheticScene(shapes: [.box(min: WorldPoint(x: -0.15, y: 0, z: -3.1), max: WorldPoint(x: 0.15, y: 0.2, z: -2.8))])
        scene.shapeConfidence = 1
        let snapshots = walk(scene, from: WorldPoint(x: 0, y: 1.4, z: 0), velocity: FloorVector(x: 0, z: -1), seconds: 1.0, into: &path)
        XCTAssertNil(snapshots.last?.hazard)
        XCTAssertTrue(snapshots.last?.objects.isEmpty ?? false)
    }

    func testTallThingsCountAtMediumConfidence() {
        var path = PathScene()
        var scene = SyntheticScene(shapes: [.box(min: WorldPoint(x: -1.5, y: 0, z: -3.1), max: WorldPoint(x: 1.5, y: 2.5, z: -3.0))])
        scene.shapeConfidence = 1
        let snapshots = walk(scene, from: WorldPoint(x: 0, y: 1.4, z: 0), velocity: FloorVector(x: 0, z: -1), seconds: 1.0, into: &path)
        XCTAssertEqual(snapshots.last?.hazard?.kind, .wall)
    }

    func testWalkingAlongsideAWallFindsNothingAhead() {
        var path = PathScene()
        // A wall 1 m to the right, running the way the person walks, seen while facing it at an angle.
        let scene = SyntheticScene(shapes: [.box(min: WorldPoint(x: 1.0, y: 0, z: -10), max: WorldPoint(x: 1.2, y: 2.5, z: 2))])
        let snapshots = walk(scene, from: WorldPoint(x: 0, y: 1.4, z: 0), velocity: FloorVector(x: 0, z: -1), seconds: 2,
                             yawDegrees: 15, into: &path)
        XCTAssertNil(snapshots.last?.hazard)
    }

    func testEmptyFloorIsClear() {
        var path = PathScene()
        let snapshots = walk(SyntheticScene(), from: WorldPoint(x: 0, y: 1.4, z: 0), velocity: FloorVector(x: 0, z: -1),
                             seconds: 2, into: &path)
        XCTAssertNil(snapshots.last?.hazard)
        XCTAssertTrue(snapshots.last?.floorKnown ?? false)
    }
}

// MARK: - Boxes around what is seen

final class SeenObjectTests: XCTestCase {
    func testToCameraUndoesToWorld() {
        let pose = SyntheticScene.pose(at: WorldPoint(x: 1, y: 1.4, z: -2), yawDegrees: 30, pitchDownDegrees: 25)
        let world = pose.toWorld(x: 0.3, y: -0.2, z: -2.5)
        let back = pose.toCamera(world)
        XCTAssertEqual(back.x, 0.3, accuracy: 1e-4)
        XCTAssertEqual(back.y, -0.2, accuracy: 1e-4)
        XCTAssertEqual(back.z, -2.5, accuracy: 1e-4)
    }

    func testEverythingNearbyGetsALabeledBoxThatKeepsItsID() throws {
        var path = PathScene()
        // A post ahead and a wall off to the left, out of the path.
        let scene = SyntheticScene(shapes: [
            .pole(x: 0.1, z: -3.2, radius: 0.08, height: 3),
            .box(min: WorldPoint(x: -3.0, y: 0, z: -4.2), max: WorldPoint(x: -0.9, y: 2.5, z: -4.0)),
        ])
        let snapshots = walk(scene, from: WorldPoint(x: 0, y: 1.4, z: 0), velocity: FloorVector(x: 0, z: -0.8),
                             seconds: 1.5, into: &path)
        let last = try XCTUnwrap(snapshots.last)
        let pole = try XCTUnwrap(last.objects.first { $0.kind == .obstacle })
        XCTAssertTrue(pole.inPath)
        XCTAssertEqual(pole.distance, 2.0, accuracy: 0.3)
        XCTAssertGreaterThan(pole.maximum.y - pole.minimum.y, 1.0)
        let wall = try XCTUnwrap(last.objects.first { $0.kind == .wall })
        XCTAssertFalse(wall.inPath)
        // The same post keeps the same id from frame to frame, so its box can follow it.
        let earlier = try XCTUnwrap(snapshots[snapshots.count - 4].objects.first { $0.kind == .obstacle })
        XCTAssertEqual(earlier.id, pole.id)
        XCTAssertEqual(PathHazard.Kind.floorObject.boxLabel, "Floor object")
    }

    func testPeopleGetAStandingHeightBox() throws {
        var tracker = PersonTracker()
        tracker.update(detections: [FloorVector(x: 0, z: -3)], time: 0)
        let person = try XCTUnwrap(tracker.people.first)
        XCTAssertNotNil(PersonTracker.threat(from: person, userPosition: .zero, userVelocity: FloorVector(x: 0, z: -1)))
    }
}

// MARK: - Stick figures

final class HumanPoseTests: XCTestCase {
    private func joints(_ names: [BodyJoint], confidence: Float = 0.9) -> [BodyJoint: (point: VisionPoint, confidence: Float)] {
        let layout: [BodyJoint: VisionPoint] = [
            .nose: VisionPoint(x: 0.5, y: 0.85), .neck: VisionPoint(x: 0.5, y: 0.75),
            .leftEye: VisionPoint(x: 0.48, y: 0.87), .rightEye: VisionPoint(x: 0.52, y: 0.87),
            .leftEar: VisionPoint(x: 0.46, y: 0.86), .rightEar: VisionPoint(x: 0.54, y: 0.86),
            .leftShoulder: VisionPoint(x: 0.42, y: 0.74), .rightShoulder: VisionPoint(x: 0.58, y: 0.74),
            .leftElbow: VisionPoint(x: 0.38, y: 0.6), .rightElbow: VisionPoint(x: 0.62, y: 0.6),
            .leftWrist: VisionPoint(x: 0.25, y: 0.62), .rightWrist: VisionPoint(x: 0.64, y: 0.48),
            .root: VisionPoint(x: 0.5, y: 0.5), .leftHip: VisionPoint(x: 0.45, y: 0.5), .rightHip: VisionPoint(x: 0.55, y: 0.5),
            .leftKnee: VisionPoint(x: 0.45, y: 0.3), .rightKnee: VisionPoint(x: 0.55, y: 0.3),
            .leftAnkle: VisionPoint(x: 0.45, y: 0.1), .rightAnkle: VisionPoint(x: 0.55, y: 0.1),
        ]
        return Dictionary(uniqueKeysWithValues: names.map { ($0, (layout[$0]!, confidence)) })
    }

    func testAWholeStickFigureIsAPerson() throws {
        let skeleton = HumanSkeleton(joints: joints(Array(BodyJoint.allCases.filter { ![.leftEye, .rightEye, .leftEar, .rightEar].contains($0) })))
        XCTAssertTrue(skeleton.isConfirmedHuman)
        XCTAssertEqual(skeleton.visibleBones.count, HumanSkeleton.bones.count)
        // The box reaches past the outstretched hand and above the head.
        let bounds = try XCTUnwrap(skeleton.bounds)
        XCTAssertLessThan(bounds.minX, 0.25)
        XCTAssertGreaterThan(bounds.maxY, 0.9)
    }

    func testHeadAndShouldersAreEnoughCloseUp() {
        XCTAssertTrue(HumanSkeleton(joints: joints([.nose, .neck, .leftShoulder, .rightShoulder, .leftElbow])).isConfirmedHuman)
    }

    func testAnArmOrHandAloneIsNotAPerson() {
        XCTAssertFalse(HumanSkeleton(joints: joints([.leftShoulder, .leftElbow, .leftWrist])).isConfirmedHuman)
        XCTAssertFalse(HumanSkeleton(joints: joints([.leftWrist, .rightWrist, .leftElbow, .rightElbow, .leftKnee])).isConfirmedHuman)
        // Low-confidence joints don't count.
        XCTAssertFalse(HumanSkeleton(joints: joints(Array(BodyJoint.allCases), confidence: 0.1)).isConfirmedHuman)
    }

    func testHandBoxCoversTheWholeHand() throws {
        let fingers = [(VisionPoint(x: 0.5, y: 0.5), Float(0.9)), (VisionPoint(x: 0.55, y: 0.6), 0.9), (VisionPoint(x: 0.6, y: 0.55), 0.9)]
        let box = try XCTUnwrap(HandPose.bounds(of: fingers))
        XCTAssertLessThan(box.minX, 0.5)
        XCTAssertGreaterThan(box.maxY, 0.6)
        XCTAssertNil(HandPose.bounds(of: Array(fingers.prefix(2))))
    }

    func testVisionPointsMapToTheCameraImage() {
        // Top right of the portrait picture = top left of ARKit's landscape image.
        let point = VisionPoint(x: 1, y: 1).imagePoint
        XCTAssertEqual(point.x, 0)
        XCTAssertEqual(point.y, 0)
    }

    func testNothingIsDrawnOverAPerson() {
        let person = ObjectBox(id: -1, label: "Person · 2.0 m", rect: CGRect(x: 100, y: 100, width: 80, height: 200),
                               highlighted: false, isPerson: true)
        let hand = ObjectBox(id: 3, label: "Obstacle · 1.9 m", rect: CGRect(x: 170, y: 150, width: 30, height: 30), highlighted: true)
        let wall = ObjectBox(id: 4, label: "Wall · 3.0 m", rect: CGRect(x: 250, y: 50, width: 100, height: 300), highlighted: false)
        XCTAssertEqual(BoxLayout.removingOverlapsWithPeople([person, hand, wall]).map(\.id), [-1, 4])
    }
}

// MARK: - What gets said

final class PathAlertPolicyTests: XCTestCase {
    private func snapshot(hazard: PathHazard?, walking: Bool, speed: Float = 1.0, sudden: Bool = false,
                          threat: PersonThreat? = nil, time: TimeInterval = 0) -> PathSnapshot {
        PathSnapshot(time: time,
                     motion: MotionState(velocity: FloorVector(x: 0, z: walking ? -speed : 0), speed: walking ? speed : 0,
                                         heading: FloorVector(x: 0, z: -1), isWalking: walking, suddenMovement: sudden),
                     hazard: hazard, personThreat: threat, peopleTracked: threat == nil ? 0 : 1, floorKnown: true)
    }

    func testStandingStillNearAWallSaysNothing() {
        var policy = PathAlertPolicy(alertDistance: 1.5)
        XCTAssertNil(policy.update(snapshot(hazard: PathHazard(kind: .wall, distance: 1.0), walking: false), now: 0))
    }

    func testWalkingTowardAnObstacleWarns() {
        var policy = PathAlertPolicy(alertDistance: 1.5)
        let post = PathHazard(kind: .obstacle, distance: 1.9)
        XCTAssertEqual(policy.update(snapshot(hazard: post, walking: true), now: 0), .hazard(post))
        XCTAssertEqual(SpokenPhrases.pathWarning(post), "Obstacle ahead, 2 meters.")
    }

    func testWarningDistanceGrowsWithWalkingSpeed() {
        let policy = PathAlertPolicy(alertDistance: 1.5)
        XCTAssertEqual(policy.warningDistance(for: snapshot(hazard: nil, walking: true, speed: 1.0).motion), 2.0)
        XCTAssertEqual(policy.warningDistance(for: snapshot(hazard: nil, walking: true, speed: 0.5).motion), 1.5)
        XCTAssertEqual(policy.warningDistance(for: snapshot(hazard: nil, walking: true, speed: 3.0).motion), 3.5)
        var far = PathAlertPolicy(alertDistance: 1.5)
        XCTAssertNil(far.update(snapshot(hazard: PathHazard(kind: .wall, distance: 2.6), walking: true), now: 0))
    }

    func testRepeatsOnlyWhenCloserAndNotTooOften() {
        var policy = PathAlertPolicy(alertDistance: 1.5)
        XCTAssertNotNil(policy.update(snapshot(hazard: PathHazard(kind: .wall, distance: 2.0), walking: true), now: 0))
        XCTAssertNil(policy.update(snapshot(hazard: PathHazard(kind: .wall, distance: 1.5), walking: true), now: 1))
        XCTAssertNil(policy.update(snapshot(hazard: PathHazard(kind: .wall, distance: 1.95), walking: true), now: 3.5))
        XCTAssertNotNil(policy.update(snapshot(hazard: PathHazard(kind: .wall, distance: 1.2), walking: true), now: 4))
        // Right in front: "Stop." repeats every 2 seconds while still heading for it.
        XCTAssertEqual(policy.update(snapshot(hazard: PathHazard(kind: .wall, distance: 0.6), walking: true), now: 6),
                       .hazard(PathHazard(kind: .wall, distance: 0.6)))
        XCTAssertNotNil(policy.update(snapshot(hazard: PathHazard(kind: .wall, distance: 0.6), walking: true), now: 8.1))
    }

    func testANewKindIsAnnouncedButNotWithinTheMinimumGap() {
        var policy = PathAlertPolicy(alertDistance: 1.5)
        XCTAssertNotNil(policy.update(snapshot(hazard: PathHazard(kind: .obstacle, distance: 1.8), walking: true), now: 0))
        XCTAssertNil(policy.update(snapshot(hazard: PathHazard(kind: .wall, distance: 1.7), walking: true), now: 0.5))
        XCTAssertNotNil(policy.update(snapshot(hazard: PathHazard(kind: .wall, distance: 1.6), walking: true), now: 1.6))
    }

    func testSuddenTurnAnnouncesWhatIsNowInFront() {
        var policy = PathAlertPolicy(alertDistance: 1.5)
        let wall = PathHazard(kind: .wall, distance: 1.2)
        XCTAssertNil(policy.update(snapshot(hazard: wall, walking: false), now: 0))
        XCTAssertEqual(policy.update(snapshot(hazard: wall, walking: false, sudden: true), now: 0.2), .hazard(wall))
        // A second sudden movement re-announces even within the repeat interval.
        XCTAssertNil(policy.update(snapshot(hazard: wall, walking: false), now: 1.0))
        XCTAssertNotNil(policy.update(snapshot(hazard: wall, walking: false, sudden: true), now: 2.0))
    }

    func testPeopleOnACollisionCourseAreAnnouncedEvenWhenStandingStill() {
        var policy = PathAlertPolicy(alertDistance: 1.5)
        XCTAssertEqual(policy.update(snapshot(hazard: nil, walking: false, threat: PersonThreat(distance: 2.6, movement: .headOn)), now: 0),
                       .person(.headOn))
        var other = PathAlertPolicy(alertDistance: 1.5)
        XCTAssertEqual(other.update(snapshot(hazard: nil, walking: true, threat: PersonThreat(distance: 1.4, movement: .standingInPath)), now: 0),
                       .hazard(PathHazard(kind: .person, distance: 1.4)))
    }

    func testWarningSaysWhatToDoAboutSomeoneMoving() {
        XCTAssertEqual(SpokenPhrases.personMovement(.headOn), "Person walking toward you. Stop.")
        XCTAssertEqual(SpokenPhrases.personMovement(.passing(.left)), "Person passing on your left. Keep going.")
        XCTAssertEqual(SpokenPhrases.personMovement(.crossing(from: .right)), "Person crossing from your right. Wait.")
        XCTAssertEqual(SpokenPhrases.personMovement(.sameDirection), "Person ahead, walking the same way. Slow down.")
    }

    func testHeadOnThenGoingAroundIsTwoDifferentMessages() {
        var policy = PathAlertPolicy(alertDistance: 1.5)
        XCTAssertEqual(policy.update(snapshot(hazard: nil, walking: true, threat: PersonThreat(distance: 2.5, movement: .headOn)), now: 0),
                       .person(.headOn))
        XCTAssertEqual(policy.update(snapshot(hazard: nil, walking: true, threat: PersonThreat(distance: 1.8, movement: .passing(.right))), now: 1.6),
                       .person(.passing(.right)), "the user hears that it's now safe to keep going")
        // Passing is said once, not repeated as they go by.
        XCTAssertNil(policy.update(snapshot(hazard: nil, walking: true, threat: PersonThreat(distance: 1.0, movement: .passing(.right))), now: 5))
    }

    func testSomethingInThePathBeatsSomeonePassing() {
        var policy = PathAlertPolicy(alertDistance: 1.5)
        let wall = PathHazard(kind: .wall, distance: 1.8)
        XCTAssertEqual(policy.update(snapshot(hazard: wall, walking: true, threat: PersonThreat(distance: 1.0, movement: .passing(.left))), now: 0),
                       .hazard(wall))
    }

    func testWarningWording() {
        XCTAssertEqual(SpokenPhrases.pathWarning(PathHazard(kind: .wall, distance: 1.3)), "Wall ahead, 1.5 meters.")
        XCTAssertEqual(SpokenPhrases.pathWarning(PathHazard(kind: .step, distance: 0.9)), "Step ahead, 1 meter.")
        XCTAssertEqual(SpokenPhrases.pathWarning(PathHazard(kind: .floorObject, distance: 2.2)), "Something on the floor ahead, 2 meters.")
        XCTAssertEqual(SpokenPhrases.pathWarning(PathHazard(kind: .person, distance: 9)), "Person ahead, 3.5 meters.")
        XCTAssertEqual(SpokenPhrases.pathWarning(PathHazard(kind: .wall, distance: 0.6)), "Stop. Wall right in front of you.")
    }

    func testEveryPathWarningIsInTheVoiceCatalog() throws {
        let fixed = Set(SpokenPhrases.fixed())
        XCTAssertEqual(SpokenPhrases.allPathWarnings().count, SpokenPhrases.allPersonMovements.count + PathHazard.Kind.allCases.count * 7)
        XCTAssertTrue(fixed.isSuperset(of: SpokenPhrases.allPathWarnings()))
        // Whatever distance comes in, the sentence is one the catalog has.
        for centimeters in stride(from: 0, through: 600, by: 5) {
            for kind in PathHazard.Kind.allCases {
                let phrase = SpokenPhrases.pathWarning(PathHazard(kind: kind, distance: Double(centimeters) / 100))
                XCTAssertTrue(fixed.contains(phrase), phrase)
            }
        }
    }
}
