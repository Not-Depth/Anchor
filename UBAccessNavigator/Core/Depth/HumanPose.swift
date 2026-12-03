import Foundation

// Stick figures for people, and boxes for what the camera view shows.
//
// Vision finds body joints (a stick figure) and hand joints in the camera picture. A
// person counts as a person only if enough of a stick figure is found, which keeps a
// lone hand, a coat on a chair or a poster from being called a person. The whole stick
// figure (arms and hands included) and every hand are kept off the obstacle map.
// Plain Swift, so the rules are unit-tested; the Vision calls live in
// DepthSessionController.

/// The body joints Vision's body-pose request reports.
enum BodyJoint: CaseIterable {
    case nose, leftEye, rightEye, leftEar, rightEar, neck
    case leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case root, leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle
}

/// A point in Vision's coordinates for the upright camera picture: 0...1 across and up,
/// with the origin at the bottom left (Vision runs with orientation `.right` for a
/// portrait iPhone).
struct VisionPoint: Equatable {
    var x: Float
    var y: Float

    /// The same point in ARKit's camera-image coordinates (0...1, origin top left, in the
    /// camera's landscape orientation), which `ARFrame.displayTransform` expects. The
    /// portrait picture is the landscape image turned 90° clockwise.
    var imagePoint: (x: Float, y: Float) { (1 - y, 1 - x) }
}

/// A rectangle in Vision's coordinates (see `VisionPoint`).
struct VisionRect: Equatable {
    var minX: Float
    var minY: Float
    var maxX: Float
    var maxY: Float

    var width: Float { maxX - minX }
    var height: Float { maxY - minY }

    /// Grown by `margin` on every side and kept inside the picture.
    func expanded(by margin: Float, top extraTop: Float = 0) -> VisionRect {
        VisionRect(minX: max(0, minX - margin), minY: max(0, minY - margin),
                   maxX: min(1, maxX + margin), maxY: min(1, maxY + margin + extraTop))
    }

    /// The smallest rectangle around some points, or nil if there are none.
    static func around(_ points: [VisionPoint]) -> VisionRect? {
        guard let first = points.first else { return nil }
        return points.dropFirst().reduce(VisionRect(minX: first.x, minY: first.y, maxX: first.x, maxY: first.y)) {
            VisionRect(minX: min($0.minX, $1.x), minY: min($0.minY, $1.y), maxX: max($0.maxX, $1.x), maxY: max($0.maxY, $1.y))
        }
    }

    /// In depth-map pixels.
    func depthPixels(width: Int, height: Int) -> PixelRect? {
        PixelRect.fromPortraitVisionBox(minX: minX, minY: minY, maxX: maxX, maxY: maxY,
                                        depthWidth: width, depthHeight: height)
    }
}

/// A body pose from Vision: the joints it found with enough confidence.
struct HumanSkeleton: Equatable {
    /// Joints below this confidence are ignored.
    static let minimumConfidence: Float = 0.3

    /// The lines of the stick figure.
    static let bones: [(BodyJoint, BodyJoint)] = [
        (.nose, .neck),
        (.neck, .leftShoulder), (.neck, .rightShoulder),
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
        (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.neck, .root), (.root, .leftHip), (.root, .rightHip),
        (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
        (.rightHip, .rightKnee), (.rightKnee, .rightAnkle),
    ]

    var joints: [BodyJoint: VisionPoint]

    /// Builds a skeleton from Vision's joints, keeping only the confident ones.
    init(joints: [BodyJoint: (point: VisionPoint, confidence: Float)]) {
        self.joints = joints.filter { $0.value.confidence >= Self.minimumConfidence }.mapValues(\.point)
    }

    /// Enough of a stick figure to be a person: at least 5 joints, shoulders (or a neck),
    /// and a head or hips. A hand or an arm on its own never qualifies.
    var isConfirmedHuman: Bool {
        let shoulders = joints[.neck] != nil || (joints[.leftShoulder] != nil && joints[.rightShoulder] != nil)
        let headOrHips = [.nose, .leftEye, .rightEye, .leftEar, .rightEar, .root, .leftHip, .rightHip]
            .contains { joints[$0] != nil }
        return joints.count >= 5 && shoulders && headOrHips
    }

    /// The lines to draw, for the joints that were found.
    var visibleBones: [(VisionPoint, VisionPoint)] {
        Self.bones.compactMap { a, b in
            guard let from = joints[a], let to = joints[b] else { return nil }
            return (from, to)
        }
    }

    /// The head: a circle around the nose, sized from the nose-to-neck distance.
    var head: (center: VisionPoint, radius: Float)? {
        guard let nose = joints[.nose], let neck = joints[.neck] else { return nil }
        let distance = ((nose.x - neck.x) * (nose.x - neck.x) + (nose.y - neck.y) * (nose.y - neck.y)).squareRoot()
        return (nose, max(distance * 0.8, 0.01))
    }

    /// The whole person: around every joint, with room for the top of the head, fingers
    /// past the wrists and feet past the ankles.
    var bounds: VisionRect? {
        guard let around = VisionRect.around(Array(joints.values)) else { return nil }
        let margin = max(around.width, around.height) * 0.12
        return around.expanded(by: margin, top: head.map { $0.radius } ?? margin)
    }
}

/// A hand pose from Vision: just where the hand is.
enum HandPose {
    /// The box around a hand's confident joints, grown to cover the whole hand.
    static func bounds(of joints: [(point: VisionPoint, confidence: Float)]) -> VisionRect? {
        let points = joints.filter { $0.confidence >= HumanSkeleton.minimumConfidence }.map(\.point)
        guard points.count >= 3, let around = VisionRect.around(points) else { return nil }
        return around.expanded(by: max(around.width, around.height) * 0.3)
    }
}

// MARK: Boxes on the camera view

/// A line of a stick figure, in camera-view points.
struct BoneLine: Equatable {
    var from: CGPoint
    var to: CGPoint
}

/// A box around something LiDAR or Vision found, in camera-view points.
struct ObjectBox: Identifiable, Equatable {
    /// Stays the same while the object is followed, so the box moves instead of popping.
    var id: Int
    /// e.g. "Obstacle · 1.8 m"
    var label: String
    var rect: CGRect
    /// In the walking path (or a person about to cross it).
    var highlighted: Bool
    var isPerson = false
    /// The stick figure drawn on a person.
    var bones: [BoneLine] = []
    var head: CGRect?
}

enum BoxLayout {
    /// People's boxes always win: any other box touching a person's box is dropped, so
    /// nothing is drawn over a person (an outstretched arm is part of them, not an
    /// obstacle).
    static func removingOverlapsWithPeople(_ boxes: [ObjectBox]) -> [ObjectBox] {
        let people = boxes.filter(\.isPerson).map(\.rect)
        return boxes.filter { box in box.isPerson || !people.contains { $0.intersects(box.rect) } }
    }
}
