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
//   kind (wall, step, something on the floor, other obstacle) from their shape;
// - follows people found by Vision (confirmed by a stick-figure body pose) and predicts
//   whether they will cross the person's path. People and hands are kept off the map, so
//   an arm or a hand is never reported as an obstacle.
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
        /// Separate frames this cell was seen in. A real rock stays put from frame to
        /// frame; a glint on a shiny floor moves with the viewing angle, so it lands in a
        /// cell for a frame or two and then elsewhere.
        var frames: Int = 1

        /// Whether this cell counts as something solid: enough points, and for anything
        /// low to the ground, seen in enough frames that it isn't a reflection.
        var isSolid: Bool {
            hits >= ObstacleMap.minimumHits && (top > ObstacleMap.lowObjectHeight || frames >= ObstacleMap.lowObjectFrames)
        }
    }

    /// A cell needs this many points before it counts, which ignores stray LiDAR noise.
    static let minimumHits = 3
    /// Things no taller than this (meters above the floor) are "low": on a polished floor,
    /// reflections of lights and windows show up at this height.
    static let lowObjectHeight: Float = 0.3
    /// Low things must be seen in this many frames (about half a second) to count.
    static let lowObjectFrames = 5
    /// Points this low must have ARKit's high depth confidence; glare and reflections on
    /// shiny floors usually come back with medium or low confidence.
    static let lowPointConfidence = DepthConfidence.high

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
                if time > cell.lastSeen { cell.frames += 1 }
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

    /// Removes everything within `radius` of a point: where a person or a hand is now,
    /// so what was mapped of them a moment ago doesn't linger as an obstacle.
    mutating func clear(around point: FloorVector, radius: Float) {
        cells = cells.filter { (center(of: $0.key) - point).length > radius }
    }
}

// MARK: Hazards in the path

struct PathHazard: Equatable {
    enum Kind: CaseIterable, Equatable {
        case wall
        case step
        case floorObject
        case obstacle
        case person

        /// Short label for the box drawn around it on the camera view.
        var boxLabel: String {
            self == .floorObject ? "Floor object" : name
        }

        /// How the kind is spoken and shown, e.g. "Wall".
        var name: String {
            switch self {
            case .wall: "Wall"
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
    /// The nearest thing on the map in the corridor ahead, within `lookAhead` meters.
    static func nearest(in map: ObstacleMap, from origin: FloorVector, heading: FloorVector,
                        lookAhead: Float) -> PathHazard? {
        let right = heading.right
        let margin = map.cellSize / 2
        var nearest: (along: Float, lateral: Float)?
        for (key, cell) in map.cells where cell.isSolid {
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

    /// The kind for a given width and height (meters): the same rules for things in the
    /// path and for the boxes drawn around everything seen.
    static func kind(width: Float, top: Float) -> PathHazard.Kind {
        if top <= 0.3 && width >= 0.9 { return .step }
        if top <= 0.5 { return .floorObject }
        if width >= 1.0 && top >= 1.0 { return .wall }
        // Everything else, including posts and poles, is an obstacle.
        return .obstacle
    }

    /// Judges the kind from the shape around the nearest point: how wide the thing is
    /// across the path and how high it reaches.
    static func classify(map: ObstacleMap, origin: FloorVector, heading: FloorVector,
                         along: Float, lateral: Float) -> PathHazard.Kind {
        let right = heading.right
        let binSize: Float = 0.1
        var topByBin: [Int: Float] = [:]
        for (key, cell) in map.cells where cell.isSolid {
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

        return kind(width: width, top: top)
    }
}

// MARK: Everything seen (for boxes on the camera view)

/// Something LiDAR or Vision has found near the person, with a box around it in the world.
struct SeenObject: Equatable, Identifiable {
    /// Stays the same while the object is followed from frame to frame.
    var id: Int
    var kind: PathHazard.Kind
    /// Meters, along the floor, from the person to its nearest part.
    var distance: Double
    /// Opposite corners of the box around it, in world space.
    var minimum: WorldPoint
    var maximum: WorldPoint
    /// In the walking path (or, for a person, about to cross it).
    var inPath: Bool

    /// The 8 corners of the box.
    var corners: [WorldPoint] {
        [minimum.x, maximum.x].flatMap { x in
            [minimum.y, maximum.y].flatMap { y in
                [minimum.z, maximum.z].map { z in WorldPoint(x: x, y: y, z: z) }
            }
        }
    }
}

enum ObjectFinder {
    /// Only things within this many meters get a box.
    static let range: Float = 5.0

    struct Found: Equatable {
        var kind: PathHazard.Kind
        var distance: Float
        var center: FloorVector
        var minimum: WorldPoint
        var maximum: WorldPoint
        var inPath: Bool
    }

    /// Groups touching map cells into objects and gives each a kind from its size.
    static func objects(in map: ObstacleMap, floorHeight: Float, origin: FloorVector,
                        heading: FloorVector?, lookAhead: Float) -> [Found] {
        let solid = map.cells.filter { $0.value.isSolid }
        var unvisited = Set(solid.keys.filter { (map.center(of: $0) - origin).length <= range })
        var found: [Found] = []
        while let seed = unvisited.first {
            unvisited.remove(seed)
            var group = [seed]
            var queue = [seed]
            while let key = queue.popLast() {
                for dx in -1...1 {
                    for dz in -1...1 where dx != 0 || dz != 0 {
                        let next = ObstacleMap.Key(x: key.x + Int32(dx), z: key.z + Int32(dz))
                        if unvisited.remove(next) != nil {
                            group.append(next)
                            queue.append(next)
                        }
                    }
                }
            }
            guard group.count >= 2 else { continue }  // a single cell is usually noise

            let centers = group.map { map.center(of: $0) }
            let cells = group.compactMap { solid[$0] }
            let half = map.cellSize / 2
            let minX = centers.map(\.x).min()! - half, maxX = centers.map(\.x).max()! + half
            let minZ = centers.map(\.z).min()! - half, maxZ = centers.map(\.z).max()! + half
            let bottom = cells.map(\.bottom).min() ?? 0
            let top = cells.map(\.top).max() ?? 0
            let width = max(maxX - minX, maxZ - minZ)
            let distance = max(0, (centers.map { ($0 - origin).length }.min() ?? 0) - half)

            var inPath = false
            if let heading {
                let right = heading.right
                inPath = centers.contains { center in
                    let offset = center - origin
                    let along = offset.dot(heading)
                    return along > 0.15 && along - half <= lookAhead && abs(offset.dot(right)) <= PathHazardFinder.halfWidth + half
                }
            }
            found.append(Found(
                kind: PathHazardFinder.kind(width: width, top: top),
                distance: distance,
                center: FloorVector(x: (minX + maxX) / 2, z: (minZ + maxZ) / 2),
                minimum: WorldPoint(x: minX, y: floorHeight + bottom, z: minZ),
                maximum: WorldPoint(x: maxX, y: floorHeight + top, z: maxZ),
                inPath: inPath))
        }
        return found.sorted { $0.distance < $1.distance }
    }
}

/// Gives objects found in each frame the same id as the matching object in the frame
/// before, so their boxes move smoothly instead of popping.
struct ObjectTracker {
    /// An object whose center moved less than this since the last frame is the same object.
    var matchDistance: Float = 0.6
    private var previous: [(id: Int, center: FloorVector, kind: PathHazard.Kind)] = []
    private var nextID = 1

    mutating func reset() {
        previous = []
        nextID = 1
    }

    mutating func assignIDs(_ objects: [ObjectFinder.Found]) -> [Int] {
        var available = previous
        var ids: [Int] = []
        var current: [(id: Int, center: FloorVector, kind: PathHazard.Kind)] = []
        for object in objects {
            let match = available.indices.min {
                (available[$0].center - object.center).length < (available[$1].center - object.center).length
            }
            let id: Int
            if let match, (available[match].center - object.center).length <= matchDistance {
                id = available[match].id
                available.remove(at: match)
            } else {
                id = nextID
                nextID += 1
            }
            ids.append(id)
            current.append((id, object.center, object.kind))
        }
        previous = current
        return ids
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

/// A side, from the user's point of view.
enum Side: Equatable {
    case left, right
    var name: String { self == .left ? "left" : "right" }
}

/// How someone nearby is moving relative to the user, so the warning can say what to do.
enum PersonMovement: Equatable {
    /// Standing (or barely moving) in the user's way.
    case standingInPath
    /// Walking straight at the user: they'd bump into each other. Stop.
    case headOn
    /// Walking toward the user but will go by on one side. Keep going.
    case passing(Side)
    /// Walking across in front of the user, coming from one side. Wait.
    case crossing(from: Side)
    /// Ahead, walking the same way, and the user is catching up. Slow down.
    case sameDirection

    /// Whether the user needs to change what they're doing (stop, wait, slow down).
    var needsAction: Bool {
        if case .passing = self { return false }
        return true
    }

    /// For choosing between people: lower is more urgent.
    var urgency: Int {
        switch self {
        case .headOn: 0
        case .crossing: 1
        case .sameDirection: 2
        case .standingInPath: 3
        case .passing: 4
        }
    }

    /// Short label for the box on the camera view.
    var boxLabel: String {
        switch self {
        case .standingInPath: "Person in path"
        case .headOn: "Coming at you"
        case .passing(let side): "Passing \(side.name)"
        case .crossing: "Crossing"
        case .sameDirection: "Same way"
        }
    }
}

/// Someone worth telling the user about: in the way, heading for them, crossing in front,
/// or going by close on one side.
struct PersonThreat: Equatable {
    /// Meters to the near side of them now.
    var distance: Double
    var movement: PersonMovement
    /// The tracked person's id.
    var personID: Int = 0

    /// Whether they are walking toward the user (rather than standing in the way).
    var approaching: Bool {
        switch movement {
        case .headOn, .passing: true
        default: false
        }
    }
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

    /// Slower than this, a person counts as standing.
    static let movingSpeed: Float = 0.3
    /// Predicted to come closer than this (center to center): they'd walk into the user.
    static let collisionClearance: Float = 0.6
    /// Once someone is head-on, they stay head-on until they'd clear by this much, so a
    /// noisy reading doesn't flip "walking toward you" and "passing" back and forth.
    static let headOnRelease: Float = 0.8
    /// Going by closer than this is worth a "passing" message.
    static let passingClearance: Float = 1.5

    /// How `person` is moving relative to the user, if it matters: both are assumed to
    /// keep their current velocity for the next `horizon` seconds.
    ///
    /// - Parameters:
    ///   - userHeading: the way the user is walking or facing; left and right are from it.
    ///   - previous: what this person was doing last time, for hysteresis.
    static func threat(from person: TrackedPerson, userPosition: FloorVector, userVelocity: FloorVector,
                       userHeading: FloorVector? = nil, previous: PersonMovement? = nil,
                       horizon: Float = 3.0, clearance: Float = 0.7, range: Float = 4.0) -> PersonThreat? {
        let offset = person.position - userPosition
        guard offset.length <= range else { return nil }
        let relative = person.velocity - userVelocity
        let speedSquared = relative.dot(relative)
        let time = speedSquared < 1e-4 ? 0 : min(max(-offset.dot(relative) / speedSquared, 0), horizon)
        let closestOffset = offset + relative * time
        let closest = closestOffset.length
        let distance = Double(max(0, offset.length - bodyRadius))
        let forward = userHeading?.normalized ?? userVelocity.normalized ?? offset.normalized ?? FloorVector(x: 0, z: -1)
        let right = forward.right
        func side(of vector: FloorVector) -> Side { vector.dot(right) >= 0 ? .right : .left }
        func make(_ movement: PersonMovement) -> PersonThreat {
            PersonThreat(distance: distance, movement: movement, personID: person.id)
        }

        guard let direction = person.velocity.normalized, person.velocity.length >= movingSpeed else {
            return closest < clearance ? make(.standingInPath) : nil
        }

        // 1 when they walk straight at the user's front, -1 when they walk the same way.
        let oncoming = direction.dot(forward * -1)
        if oncoming > 0.7 {
            let release = previous == .headOn ? headOnRelease : collisionClearance
            if closest < release { return make(.headOn) }
            // Already level with or behind the user: they've gone by.
            guard closest < passingClearance, offset.dot(forward) > 0.2 else { return nil }
            if case .passing(let earlier)? = previous { return make(.passing(earlier)) }
            return make(.passing(side(of: closestOffset)))
        }
        guard closest < clearance else { return nil }
        if oncoming < -0.7 {
            // Same way: only if the user is catching up with them.
            return relative.dot(offset) < 0 ? make(.sameDirection) : nil
        }
        if case .crossing(let from)? = previous { return make(.crossing(from: from)) }
        // Walking toward the user's right means they come from the left.
        return make(.crossing(from: direction.dot(right) >= 0 ? .left : .right))
    }
}

// MARK: Scene

/// A person Vision found in the current picture, matched to the people being tracked.
struct PersonInView: Equatable {
    /// The tracked person's id (the same from frame to frame).
    var id: Int
    /// Meters, along the floor, to the near side of them.
    var distance: Double
    /// About to cross the user's path (or walk into them).
    var inPath: Bool
    /// How they're moving relative to the user, if it matters.
    var movement: PersonMovement? = nil
}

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
    /// Everything within a few meters, for the boxes on the camera view. People first.
    var objects: [SeenObject] = []
    /// One entry per person box passed to `PathScene.process` (nil where their distance
    /// couldn't be measured), in the same order. Kept for frames without a new detection.
    var peopleInView: [PersonInView?] = []
    /// Where the phone is in ARKit's world (meters), for measuring how far the person has
    /// walked on hands-free routes.
    var cameraPosition: WorldPoint? = nil
    /// Which way the phone points along the floor, for noticing turns on hands-free routes.
    var cameraFacing: FloorVector? = nil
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
    private var objectIDs = ObjectTracker()
    private var floorHeight: Float?
    private var personBoxes: [PixelRect] = []
    private var handBoxes: [PixelRect] = []
    private var personBoxesTime: TimeInterval = -.infinity
    private var peopleInView: [PersonInView?] = []
    /// What each tracked person was doing last frame (by id), so classifications don't flicker.
    private var personMovements: [Int: PersonMovement] = [:]

    /// Map cells this close to a person, or to a hand, are cleared when they are seen.
    static let personClearance: Float = 0.7
    static let handClearance: Float = 0.3

    mutating func reset() {
        motion.reset()
        obstacles.reset()
        people.reset()
        objectIDs.reset()
        floorHeight = nil
        personBoxes = []
        handBoxes = []
        personBoxesTime = -.infinity
        peopleInView = []
        personMovements = [:]
    }

    /// - Parameters:
    ///   - detectedFloorHeight: world y of the floor plane ARKit found, if any.
    ///   - detectedPeople: boxes around people Vision found in this frame (depth-map
    ///     pixels, covering their whole stick figure including arms and hands), or nil
    ///     when people detection didn't run on this frame.
    ///   - detectedHands: boxes around hands found in this frame (anyone's, including the
    ///     user's own), or nil when hand detection didn't run.
    mutating func process(_ frame: DepthFrame, detectedFloorHeight: Float?, detectedPeople: [PixelRect]?,
                          detectedHands: [PixelRect]? = nil) -> PathSnapshot {
        let time = frame.timestamp
        let camera = frame.pose.position

        if let detectedPeople {
            personBoxes = detectedPeople
            handBoxes = detectedHands ?? []
            personBoxesTime = time
        } else if time - personBoxesTime > Self.personBoxLifetime {
            personBoxes = []
            handBoxes = []
            peopleInView = []
        }

        // People and hands are left out of the map: they move, and people are tracked
        // separately.
        let ranked = frame.rankedWorldPoints(step: Self.pointStep, excluding: personBoxes + handBoxes)
        let points = ranked.points

        if let detected = detectedFloorHeight, detected < camera.y - 0.5, detected > camera.y - 2.3 {
            floorHeight = detected
        } else if let estimate = FloorEstimate.fromPoints(points, cameraHeight: camera.y) {
            floorHeight = floorHeight.map { $0 * 0.8 + estimate * 0.2 } ?? estimate
        }
        let floorKnown = floorHeight != nil
        // Without a known floor, assume the phone is held at chest height and only map
        // things well above the floor, so the floor itself is never reported.
        let floor = floorHeight ?? camera.y - 1.3

        // Low points only count with high confidence: reflections on shiny floors come back
        // as medium- or low-confidence points just above the floor.
        let mapPoints = zip(points, ranked.highConfidence).compactMap { point, high in
            high || point.y - floor > ObstacleMap.lowObjectHeight ? point : nil
        }
        obstacles.forget(olderThan: time)
        obstacles.add(mapPoints, floorHeight: floor,
                      minimumHeight: floorKnown ? ObstacleMap.floorTolerance : 0.5, time: time)

        let motionState = motion.update(position: camera, facing: frame.pose.facing, time: time)

        var detectedPositions: [FloorVector?] = []
        if let detectedPeople {
            detectedPositions = detectedPeople.map { box -> FloorVector? in
                guard let depth = frame.medianDepth(in: box.central(0.5)) else { return nil }
                let center = box.center
                return frame.worldPoint(x: center.x, y: center.y, depth: depth).flat
            }
            people.update(detections: detectedPositions.compactMap { $0 }, time: time)
            // Whatever was mapped where people and hands are now was them, not an obstacle.
            for position in detectedPositions.compactMap({ $0 }) {
                obstacles.clear(around: position, radius: Self.personClearance)
            }
            for hand in detectedHands ?? [] {
                guard let depth = frame.medianDepth(in: hand) else { continue }
                let center = hand.center
                obstacles.clear(around: frame.worldPoint(x: center.x, y: center.y, depth: depth).flat,
                                radius: Self.handClearance)
            }
        } else {
            people.forget(olderThan: time)
        }

        let hazard = motionState.heading.flatMap {
            PathHazardFinder.nearest(in: obstacles, from: camera.flat, heading: $0, lookAhead: Self.lookAhead)
        }
        let threats = people.people.map {
            PersonTracker.threat(from: $0, userPosition: camera.flat, userVelocity: motionState.velocity,
                                 userHeading: motionState.heading, previous: personMovements[$0.id])
        }
        personMovements = Dictionary(uniqueKeysWithValues: zip(people.people, threats).compactMap { person, threat in
            threat.map { (person.id, $0.movement) }
        })
        // The most urgent person first (walking into the user beats passing by), then the nearest.
        let threat = threats.compactMap { $0 }.min {
            ($0.movement.urgency, $0.distance) < ($1.movement.urgency, $1.distance)
        }

        if detectedPeople != nil {
            // Match each detection to the tracked person now at its position.
            peopleInView = detectedPositions.map { position in
                guard let position,
                      let index = people.people.indices.min(by: {
                          (people.people[$0].position - position).length < (people.people[$1].position - position).length
                      }) else { return nil }
                let person = people.people[index]
                return PersonInView(id: person.id,
                                    distance: Double(max(0, (position - camera.flat).length - PersonTracker.bodyRadius)),
                                    inPath: threats[index]?.movement.needsAction ?? false,
                                    movement: threats[index]?.movement)
            }
        }

        // Boxes: people (a standing-height box around each), then everything on the map.
        var objects: [SeenObject] = []
        for (person, personThreat) in zip(people.people, threats) {
            let r = PersonTracker.bodyRadius
            objects.append(SeenObject(
                id: -person.id, kind: .person,
                distance: Double(max(0, (person.position - camera.flat).length - r)),
                minimum: WorldPoint(x: person.position.x - r, y: floor, z: person.position.z - r),
                maximum: WorldPoint(x: person.position.x + r, y: floor + 1.75, z: person.position.z + r),
                inPath: personThreat?.movement.needsAction ?? false))
        }
        let found = ObjectFinder.objects(in: obstacles, floorHeight: floor, origin: camera.flat,
                                         heading: motionState.heading, lookAhead: Self.lookAhead)
        for (object, id) in zip(found, objectIDs.assignIDs(found)) {
            objects.append(SeenObject(id: id, kind: object.kind, distance: Double(object.distance),
                                      minimum: object.minimum, maximum: object.maximum, inPath: object.inPath))
        }

        return PathSnapshot(time: time, motion: motionState, hazard: hazard, personThreat: threat,
                            peopleTracked: people.people.count, floorKnown: floorKnown, objects: objects,
                            peopleInView: peopleInView, cameraPosition: camera,
                            cameraFacing: frame.pose.facing)
    }
}
