import Foundation

// Geometry for path-aware warnings: turning a LiDAR depth frame into points in the
// world. Plain Swift (no ARKit or simd), so it runs in the unit tests on any platform.
// The ARKit layer copies each frame's depth map, camera intrinsics and camera pose into
// a `DepthFrame`.

/// A point in ARKit world space, in meters. y is up (ARKit aligns the world with
/// gravity); x and z are horizontal.
struct WorldPoint: Equatable {
    var x: Float
    var y: Float
    var z: Float

    /// The point's position on the floor plan (dropping its height).
    var flat: FloorVector { FloorVector(x: x, z: z) }
}

/// A horizontal position or direction (ARKit world x and z), in meters.
struct FloorVector: Equatable {
    var x: Float
    var z: Float

    static let zero = FloorVector(x: 0, z: 0)

    static func + (a: FloorVector, b: FloorVector) -> FloorVector { FloorVector(x: a.x + b.x, z: a.z + b.z) }
    static func - (a: FloorVector, b: FloorVector) -> FloorVector { FloorVector(x: a.x - b.x, z: a.z - b.z) }
    static func * (a: FloorVector, scale: Float) -> FloorVector { FloorVector(x: a.x * scale, z: a.z * scale) }

    func dot(_ other: FloorVector) -> Float { x * other.x + z * other.z }
    var length: Float { (x * x + z * z).squareRoot() }

    /// Unit vector in the same direction, or nil for a (nearly) zero vector.
    var normalized: FloorVector? {
        let length = self.length
        guard length > 1e-4 else { return nil }
        return FloorVector(x: x / length, z: z / length)
    }

    /// The direction 90° to the right of someone facing along this vector (y is up).
    var right: FloorVector { FloorVector(x: -z, z: x) }
}

/// Pinhole camera intrinsics, in pixels of the image they describe.
struct CameraIntrinsics: Equatable {
    var fx: Float
    var fy: Float
    var cx: Float
    var cy: Float

    /// ARKit's intrinsics describe the full camera image; the depth map is a smaller
    /// image of the same view, so they scale by the ratio of the widths.
    func scaled(by factor: Float) -> CameraIntrinsics {
        CameraIntrinsics(fx: fx * factor, fy: fy * factor, cx: cx * factor, cy: cy * factor)
    }
}

/// The camera's position and orientation in the world: a 4×4 matrix stored column by
/// column, like simd_float4x4. Columns 0–2 are the camera's x, y and z axes; column 3 is
/// its position. ARKit's camera looks along its own −z axis.
struct CameraPose: Equatable {
    private(set) var columns: [Float]

    init(columns: [Float]) {
        precondition(columns.count == 16, "A camera pose needs 16 values")
        self.columns = columns
    }

    static let identity = CameraPose(columns: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])

    var position: WorldPoint { WorldPoint(x: columns[12], y: columns[13], z: columns[14]) }

    /// The direction the camera looks, flattened onto the floor. nil when it points
    /// almost straight up or down.
    var facing: FloorVector? {
        let flat = FloorVector(x: -columns[8], z: -columns[10])
        return flat.length > 0.2 ? flat.normalized : nil
    }

    /// Converts a world point into camera coordinates (the inverse of `toWorld`). A point
    /// in front of the camera has a negative z.
    func toCamera(_ point: WorldPoint) -> (x: Float, y: Float, z: Float) {
        let c = columns
        let dx = point.x - c[12], dy = point.y - c[13], dz = point.z - c[14]
        return (c[0] * dx + c[1] * dy + c[2] * dz,
                c[4] * dx + c[5] * dy + c[6] * dz,
                c[8] * dx + c[9] * dy + c[10] * dz)
    }

    /// Converts a point from camera coordinates to world coordinates.
    func toWorld(x: Float, y: Float, z: Float) -> WorldPoint {
        let c = columns
        return WorldPoint(
            x: c[0] * x + c[4] * y + c[8] * z + c[12],
            y: c[1] * x + c[5] * y + c[9] * z + c[13],
            z: c[2] * x + c[6] * y + c[10] * z + c[14]
        )
    }
}

/// A rectangle of depth-map pixels (column range × row range).
struct PixelRect: Equatable {
    var x: Range<Int>
    var y: Range<Int>

    func contains(x px: Int, y py: Int) -> Bool { x.contains(px) && y.contains(py) }

    var center: (x: Float, y: Float) {
        (Float(x.lowerBound + x.upperBound) / 2, Float(y.lowerBound + y.upperBound) / 2)
    }

    /// The centered part covering `fraction` of each side: the middle of a person's
    /// body, which is less likely to include the wall behind them.
    func central(_ fraction: Float) -> PixelRect {
        func shrink(_ range: Range<Int>) -> Range<Int> {
            let keep = max(1, Int((Float(range.count) * fraction).rounded()))
            let start = range.lowerBound + (range.count - keep) / 2
            return start..<(start + keep)
        }
        return PixelRect(x: shrink(x), y: shrink(y))
    }

    /// Converts a Vision bounding box into depth-map pixels.
    ///
    /// Vision runs on ARKit's camera image with orientation `.right`, so it sees the
    /// upright portrait picture and reports boxes in it, normalized to 0...1 with the
    /// origin at the bottom left. The depth map is in the camera's own landscape
    /// orientation: the portrait picture is the landscape image turned 90° clockwise.
    /// So portrait x runs down the landscape image (inverted) and portrait y runs across it.
    static func fromPortraitVisionBox(minX: Float, minY: Float, maxX: Float, maxY: Float,
                                      depthWidth: Int, depthHeight: Int) -> PixelRect? {
        func clamp(_ value: Float) -> Float { min(max(value, 0), 1) }
        let x0 = Int((clamp(1 - maxY) * Float(depthWidth)).rounded(.down))
        let x1 = Int((clamp(1 - minY) * Float(depthWidth)).rounded(.up))
        let y0 = Int((clamp(1 - maxX) * Float(depthHeight)).rounded(.down))
        let y1 = Int((clamp(1 - minX) * Float(depthHeight)).rounded(.up))
        guard x1 > x0, y1 > y0 else { return nil }
        return PixelRect(x: x0..<x1, y: y0..<y1)
    }
}

/// One LiDAR depth frame with what's needed to place its pixels in the world.
struct DepthFrame {
    var width: Int
    var height: Int
    /// Row by row, in meters along the camera's viewing direction.
    var depths: [Float]
    /// ARKit confidence per pixel (0 low, 1 medium, 2 high), or nil if the frame had none.
    var confidences: [UInt8]?
    /// In depth-map pixels.
    var intrinsics: CameraIntrinsics
    var pose: CameraPose
    var timestamp: TimeInterval

    /// The depth at a pixel, if it is confident enough and inside `range`.
    func depth(x: Int, y: Int, minimumConfidence: DepthConfidence = .medium,
               range: ClosedRange<Float> = 0.2...5.0) -> Float? {
        guard x >= 0, x < width, y >= 0, y < height else { return nil }
        let index = y * width + x
        guard index < depths.count, let confidences, index < confidences.count else { return nil }
        let value = depths[index]
        guard value.isFinite, range.contains(value),
              (DepthConfidence(rawValue: confidences[index]) ?? .low) >= minimumConfidence else { return nil }
        return value
    }

    /// Places a depth-map pixel in the world. Image rows grow downward and the camera
    /// looks along its −z axis, hence the sign flips (as in Apple's point-cloud sample).
    func worldPoint(x: Float, y: Float, depth: Float) -> WorldPoint {
        let cameraX = (x - intrinsics.cx) / intrinsics.fx * depth
        let cameraY = (y - intrinsics.cy) / intrinsics.fy * depth
        return pose.toWorld(x: cameraX, y: -cameraY, z: -depth)
    }

    /// Every `step`-th pixel in each direction that has a usable depth, as world points.
    /// Pixels inside `excluded` (people) are left out.
    func worldPoints(step: Int, excluding excluded: [PixelRect] = []) -> [WorldPoint] {
        rankedWorldPoints(step: step, excluding: excluded).points
    }

    /// Like `worldPoints`, plus whether each point had ARKit's high confidence.
    func rankedWorldPoints(step: Int, excluding excluded: [PixelRect] = []) -> (points: [WorldPoint], highConfidence: [Bool]) {
        var points: [WorldPoint] = []
        var high: [Bool] = []
        points.reserveCapacity((width / step + 1) * (height / step + 1))
        high.reserveCapacity(points.capacity)
        for y in stride(from: step / 2, to: height, by: step) {
            for x in stride(from: step / 2, to: width, by: step) {
                guard !excluded.contains(where: { $0.contains(x: x, y: y) }),
                      let depth = depth(x: x, y: y) else { continue }
                points.append(worldPoint(x: Float(x), y: Float(y), depth: depth))
                high.append(confidences.map { (DepthConfidence(rawValue: $0[y * width + x]) ?? .low) >= .high } ?? false)
            }
        }
        return (points, high)
    }

    /// The median usable depth inside a rectangle, or nil if fewer than a few pixels
    /// are usable.
    func medianDepth(in rect: PixelRect) -> Float? {
        var values: [Float] = []
        for y in rect.y where y >= 0 && y < height {
            for x in rect.x where x >= 0 && x < width {
                if let depth = depth(x: x, y: y) { values.append(depth) }
            }
        }
        guard values.count >= 4 else { return nil }
        values.sort()
        return values[values.count / 2]
    }
}
