import Foundation

// Path-aware warnings ("Things in my path" in Settings).
//
// The older mode reports the nearest surface in the middle of the camera view, whichever
// way the person is going. This mode instead:
// - keeps a short-lived map of what LiDAR has seen around the person, so things stay
//   known for a few seconds after they leave the camera view;
// - works out which way the person is walking from ARKit's tracking, and notices sudden
//   turns or lunges;
// - looks for things in a body-wide corridor along that direction and gives them a rough
//   kind (wall, pole, step, something on the floor, other obstacle) from their shape;
// - follows people found by Vision and predicts whether they will cross the person's path.
// `PathAlertPolicy` then decides what is worth saying.
//
// Limits: it only knows what the camera has seen, the corridor shape is a simple
// estimate, ramps can look like steps, and LiDAR misses glass and some thin or dark
// objects. Drop-offs (stairs down, curbs) are not detected.

// MARK: Floor

enum FloorEstimate {
    /// Estimates the floor's height (world y) from the lowest points LiDAR sees, when
    /// ARKit hasn't found a floor plane yet. nil if too little floor is visible.
    static func fromPoints(_ points: [WorldPoint], cameraHeight: Float) -> Float? {
        var heights = points.map(\.y).filter { $0 < cameraHeight - 0.7 && $0 > cameraHeight - 2.3 }
        guard heights.count >= 40 else { return nil }
        heights.sort()
        return heights[heights.count / 10]
    }
}

// MARK: Motion

struct MotionState: Equatable {
    /// Horizontal walking velocity, m/s.
    var velocity: FloorVector = .zero
    var speed: Float = 0
    /// The walking direction while walking, otherwise the direction the camera faces.
    var heading: FloorVector?
    var isWalking = false
    /// True for a moment after a sharp turn or a sudden step forward.
    var suddenMovement = false
}

/// Follows the camera's position and direction to tell walking from standing still,
/// which way the person is going, and when they move suddenly.
struct MotionTracker {
    /// Slower than this counts as standing still.
    static let walkingSpeed: Float = 0.3
    /// Velocity is measured over this much time, which smooths out the phone swaying.
    var velocityWindow: TimeInterval = 0.6
    /// Turning faster than this (radians per second, about 115°/s) is a sudden movement.
    var suddenTurnRate: Float = 2.0
    /// Speeding up by this much (m/s) within half a second is a sudden movement.
    var suddenSpeedGain: Float = 0.7
    /// How long `suddenMovement` stays true afterwards.
    var suddenHold: TimeInterval = 1.0

    private struct Sample {
        var time: TimeInterval
        var position: FloorVector
        var facing: FloorVector?
        var speed: Float
    }
    private var samples: [Sample] = []
    private var suddenUntil: TimeInterval = -.infinity
    private(set) var state = MotionState()

    mutating func reset() {
        samples = []
        suddenUntil = -.infinity
        state = MotionState()
    }

    mutating func update(position: WorldPoint, facing: FloorVector?, time: TimeInterval) -> MotionState {
        let flat = position.flat
        samples.removeAll { time - $0.time > 1.5 || $0.time > time }

        var velocity = FloorVector.zero
        if let oldest = samples.first(where: { time - $0.time <= velocityWindow }), time - oldest.time >= 0.2 {
            velocity = (flat - oldest.position) * Float(1 / (time - oldest.time))
        }
        let speed = velocity.length
        samples.append(Sample(time: time, position: flat, facing: facing, speed: speed))

        if suddenlyTurned(time: time, facing: facing) || suddenlySpedUp(time: time, speed: speed) {
            suddenUntil = time + suddenHold
        }

        let walking = speed >= Self.walkingSpeed
        let heading = walking ? velocity.normalized : (facing ?? state.heading)
        state = MotionState(velocity: velocity, speed: speed, heading: heading,
                            isWalking: walking, suddenMovement: time < suddenUntil)
        return state
    }

    private func suddenlyTurned(time: TimeInterval, facing: FloorVector?) -> Bool {
        guard let facing,
              let earlier = samples.first(where: { time - $0.time <= 0.35 && time - $0.time >= 0.15 }),
              let before = earlier.facing else { return false }
        let angle = acos(min(max(facing.dot(before), -1), 1))
        return angle / Float(time - earlier.time) >= suddenTurnRate
    }

    private func suddenlySpedUp(time: TimeInterval, speed: Float) -> Bool {
        let recent = samples.filter { time - $0.time <= 0.5 }
        guard let slowest = recent.map(\.speed).min(), recent.count >= 2 else { return false }
        return speed - slowest >= suddenSpeedGain
    }
}

// MARK: Obstacle map

/// A floor-plan grid of what LiDAR has recently seen at body height. Each cell remembers
/// how high things in it reach, and is forgotten a few seconds after it was last seen.
struct ObstacleMap {
    struct Key: Hashable {
        var x: Int32
        var z: Int32
    }

    struct Cell: Equatable {
        var lastSeen: TimeInterval
        /// Points seen in this cell since it was last forgotten.
        var hits: Int
        /// Lowest and highest point, in meters above the floor.
        var bottom: Float
        var top: Float
    }

    /// Above this height (meters above the floor) things are out of reach: ceilings.
    static let maximumHeight: Float = 2.0
    /// Below this height, points are the floor itself (or LiDAR noise on it).
    static let floorTolerance: Float = 0.08

    var cellSize: Float = 0.1
    /// Seconds a cell stays on the map after it was last seen.
    var memory: TimeInterval = 3.0
    private(set) var cells: [Key: Cell] = [:]

    mutating func reset() { cells = [:] }

    func key(for point: FloorVector) -> Key {
        Key(x: Int32((point.x / cellSize).rounded(.down)), z: Int32((point.z / cellSize).rounded(.down)))
    }

    func center(of key: Key) -> FloorVector {
        FloorVector(x: (Float(key.x) + 0.5) * cellSize, z: (Float(key.z) + 0.5) * cellSize)
    }

    /// Adds points, keeping those between `minimumHeight` and `maximumHeight` above the floor.
    mutating func add(_ points: [WorldPoint], floorHeight: Float, minimumHeight: Float = floorTolerance,
                      time: TimeInterval) {
        for point in points {
            let height = point.y - floorHeight
            guard height >= minimumHeight, height <= Self.maximumHeight else { continue }
            let key = key(for: point.flat)
            if var cell = cells[key], time - cell.lastSeen <= memory {
                cell.hits += 1
                cell.bottom = min(cell.bottom, height)
                cell.top = max(cell.top, height)
                cell.lastSeen = time
                cells[key] = cell
            } else {
                cells[key] = Cell(lastSeen: time, hits: 1, bottom: height, top: height)
            }
        }
    }

    mutating func forget(olderThan time: TimeInterval) {
        cells = cells.filter { time - $0.value.lastSeen <= memory }
    }
}

// MARK: Hazards in the path

struct PathHazard: Equatable {
    enum Kind: CaseIterable, Equatable {
        case wall
        case pole
        case step
        case floorObject
        case obstacle
        case person

        /// How the kind is spoken and shown, e.g. "Wall".
        var name: String {
            switch self {
            case .wall: "Wall"
            case .pole: "Pole"
            case .step: "Step"
            case .floorObject: "Something on the floor"
            case .obstacle: "Obstacle"
            case .person: "Person"
            }
        }
    }

    var kind: Kind
    /// Meters along the walking direction to the nearest part of it.
    var distance: Double
}

enum PathHazardFinder {
    /// Half the width of the corridor someone walks through: shoulders plus a margin.
    static let halfWidth: Float = 0.35
    /// A cell needs this many points before it counts, which ignores stray LiDAR noise.
    static let minimumHits = 3

    /// The nearest thing on the map in the corridor ahead, within `lookAhead` meters.
    static func nearest(in map: ObstacleMap, from origin: FloorVector, heading: FloorVector,
                        lookAhead: Float) -> PathHazard? {
        let right = heading.right
        let margin = map.cellSize / 2
        var nearest: (along: Float, lateral: Float)?
        for (key, cell) in map.cells where cell.hits >= minimumHits {
            let offset = map.center(of: key) - origin
            let along = offset.dot(heading)
            let lateral = offset.dot(right)
            guard along > 0.15, along - margin <= lookAhead, abs(lateral) <= halfWidth + margin else { continue }
            if nearest == nil || along < nearest!.along { nearest = (along, lateral) }
        }
        guard let nearest else { return nil }
        let kind = classify(map: map, origin: origin, heading: heading, along: nearest.along, lateral: nearest.lateral)
        return PathHazard(kind: kind, distance: Double(max(0, nearest.along - margin)))
    }

    /// Judges the kind from the shape around the nearest point: how wide the thing is
    /// across the path and how high it reaches.
    static func classify(map: ObstacleMap, origin: FloorVector, heading: FloorVector,
                         along: Float, lateral: Float) -> PathHazard.Kind {
        let right = heading.right
        let binSize: Float = 0.1
        var topByBin: [Int: Float] = [:]
        for (key, cell) in map.cells where cell.hits >= minimumHits {
            let offset = map.center(of: key) - origin
            let cellAlong = offset.dot(heading)
            let cellLateral = offset.dot(right)
            guard cellAlong >= along - map.cellSize, cellAlong <= along + 0.5, abs(cellLateral - lateral) <= 1.5 else { continue }
            let bin = Int((cellLateral / binSize).rounded(.down))
            topByBin[bin] = max(topByBin[bin] ?? 0, cell.top)
        }

        // Grow the span sideways from the nearest point, stepping over single-bin gaps.
        let start = Int((lateral / binSize).rounded(.down))
        func edge(_ step: Int) -> Int {
            var last = start
            var bin = start + step
            while topByBin[bin] != nil || topByBin[bin + step] != nil {
                if topByBin[bin] != nil { last = bin }
                bin += step
                if abs(bin - start) > 30 { break }
            }
            return last
        }
        let low = edge(-1)
        let high = edge(1)
        let width = Float(high - low + 1) * binSize
        let top = (low...high).compactMap { topByBin[$0] }.max() ?? 0

        if top <= 0.3 && width >= 0.9 { return .step }
        if top <= 0.5 { return .floorObject }
        if width >= 1.0 && top >= 1.0 { return .wall }
        if width <= 0.35 && top >= 1.0 { return .pole }
        return .obstacle
    }
}

// MARK: People

struct TrackedPerson: Equatable {
    var id: Int
    var position: FloorVector
    /// m/s, smoothed over a few detections.
    var velocity: FloorVector
    var lastSeen: TimeInterval
}

/// Someone whose predicted path comes within arm's reach of the person's.
struct PersonThreat: Equatable {
    /// Meters to the near side of them now.
    var distance: Double
    /// Whether they are walking toward the person (rather than standing in the way).
    var approaching: Bool
}

/// Keeps track of people between detections, so their walking speed and direction are known.
struct PersonTracker {
    /// A detection this close to a known person is the same person.
    var matchDistance: Float = 0.8
    /// Seconds before someone who isn't detected any more is dropped.
    var memory: TimeInterval = 1.0
    private(set) var people: [TrackedPerson] = []
    private var nextID = 1

    mutating func reset() {
        people = []
        nextID = 1
    }

    mutating func forget(olderThan time: TimeInterval) {
        people.removeAll { time - $0.lastSeen > memory }
    }

    mutating func update(detections: [FloorVector], time: TimeInterval) {
        forget(olderThan: time)
        var unmatched = Array(people.indices)
        for detection in detections {
            let closest = unmatched.min { (people[$0].position - detection).length < (people[$1].position - detection).length }
            if let index = closest, (people[index].position - detection).length <= matchDistance {
                unmatched.removeAll { $0 == index }
                let elapsed = Float(time - people[index].lastSeen)
                if elapsed > 0.05 {
                    let measured = (detection - people[index].position) * (1 / elapsed)
                    people[index].velocity = people[index].velocity * 0.5 + measured * 0.5
                }
                people[index].position = detection
                people[index].lastSeen = time
            } else {
                people.append(TrackedPerson(id: nextID, position: detection, velocity: .zero, lastSeen: time))
                nextID += 1
            }
        }
    }

    /// Roughly half a person's width: distances are to their near side.
    static let bodyRadius: Float = 0.25

    /// Whether `person` and the user, both keeping their current velocity, come within
    /// `clearance` meters of each other in the next `horizon` seconds.
    static func threat(from person: TrackedPerson, userPosition: FloorVector, userVelocity: FloorVector,
                       horizon: Float = 3.0, clearance: Float = 0.7, range: Float = 4.0) -> PersonThreat? {
        let offset = person.position - userPosition
        guard offset.length <= range else { return nil }
        let relative = person.velocity - userVelocity
        let speedSquared = relative.dot(relative)
        let time = speedSquared < 1e-4 ? 0 : min(max(-offset.dot(relative) / speedSquared, 0), horizon)
        let closest = (offset + relative * time).length
        guard closest < clearance else { return nil }
        let towardUser = offset.normalized.map { person.velocity.dot($0 * -1) } ?? 0
        return PersonThreat(distance: Double(max(0, offset.length - bodyRadius)), approaching: towardUser > 0.3)
    }
}

// MARK: Scene

/// What the path-aware mode knows after a frame.
struct PathSnapshot: Equatable {
    var time: TimeInterval
    var motion: MotionState
    /// Nearest thing in the walking direction, within `PathScene.lookAhead`. People are
    /// handled separately, through `personThreat`.
    var hazard: PathHazard?
    var personThreat: PersonThreat?
    var peopleTracked: Int
    /// False until a floor plane or enough floor points have been seen. Until then, low
    /// things on the floor can't be told apart from the floor and aren't reported.
    var floorKnown: Bool
}

/// Combines the map, motion and people into a snapshot for each depth frame.
struct PathScene {
    /// Sample every 4th depth pixel in each direction: about 3,000 points per frame.
    static let pointStep = 4
    /// How far ahead the snapshot looks. Warnings use their own, shorter distance.
    static let lookAhead: Float = 4.0
    /// Person boxes are reused for frames without a new detection, for at most this long.
    static let personBoxLifetime: TimeInterval = 0.5

    private(set) var motion = MotionTracker()
    private(set) var obstacles = ObstacleMap()
    private(set) var people = PersonTracker()
    private var floorHeight: Float?
    private var personBoxes: [PixelRect] = []
    private var personBoxesTime: TimeInterval = -.infinity

    mutating func reset() {
        motion.reset()
        obstacles.reset()
        people.reset()
        floorHeight = nil
        personBoxes = []
        personBoxesTime = -.infinity
    }

    /// - Parameters:
    ///   - detectedFloorHeight: world y of the floor plane ARKit found, if any.
    ///   - detectedPeople: boxes around people Vision found in this frame (depth-map
    ///     pixels), or nil when people detection didn't run on this frame.
    mutating func process(_ frame: DepthFrame, detectedFloorHeight: Float?, detectedPeople: [PixelRect]?) -> PathSnapshot {
        let time = frame.timestamp
        let camera = frame.pose.position

        if let detectedPeople {
            personBoxes = detectedPeople
            personBoxesTime = time
        } else if time - personBoxesTime > Self.personBoxLifetime {
            personBoxes = []
        }

        // People are left out of the map: they move, and are tracked separately.
        let points = frame.worldPoints(step: Self.pointStep, excluding: personBoxes)

        if let detected = detectedFloorHeight, detected < camera.y - 0.5, detected > camera.y - 2.3 {
            floorHeight = detected
        } else if let estimate = FloorEstimate.fromPoints(points, cameraHeight: camera.y) {
            floorHeight = floorHeight.map { $0 * 0.8 + estimate * 0.2 } ?? estimate
        }
        let floorKnown = floorHeight != nil
        // Without a known floor, assume the phone is held at chest height and only map
        // things well above the floor, so the floor itself is never reported.
        let floor = floorHeight ?? camera.y - 1.3

        obstacles.forget(olderThan: time)
        obstacles.add(points, floorHeight: floor,
                      minimumHeight: floorKnown ? ObstacleMap.floorTolerance : 0.5, time: time)

        let motionState = motion.update(position: camera, facing: frame.pose.facing, time: time)

        if let detectedPeople {
            let positions = detectedPeople.compactMap { box -> FloorVector? in
                guard let depth = frame.medianDepth(in: box.central(0.5)) else { return nil }
                let center = box.center
                return frame.worldPoint(x: center.x, y: center.y, depth: depth).flat
            }
            people.update(detections: positions, time: time)
        } else {
            people.forget(olderThan: time)
        }

        let hazard = motionState.heading.flatMap {
            PathHazardFinder.nearest(in: obstacles, from: camera.flat, heading: $0, lookAhead: Self.lookAhead)
        }
        let threat = people.people
            .compactMap { PersonTracker.threat(from: $0, userPosition: camera.flat, userVelocity: motionState.velocity) }
            .min { $0.distance < $1.distance }

        return PathSnapshot(time: time, motion: motionState, hazard: hazard, personThreat: threat,
                            peopleTracked: people.people.count, floorKnown: floorKnown)
    }
}
