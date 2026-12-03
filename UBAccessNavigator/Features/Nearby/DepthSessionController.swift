// ARKit isn't usable in the Simulator, so this whole file is compiled only for devices.
// NearbyViewModel reports "not available in the Simulator" instead.
#if !targetEnvironment(simulator)

import ARKit
import Foundation
import UIKit
import Vision

/// Which depth stream to request, decided once by checking the device.
enum DepthSemantic {
    /// Temporally smoothed LiDAR depth: fewer holes and less flicker, slightly more lag.
    case smoothedSceneDepth
    /// Per-frame LiDAR depth.
    case sceneDepth

    var frameSemantics: ARConfiguration.FrameSemantics {
        switch self {
        case .smoothedSceneDepth: return .smoothedSceneDepth
        case .sceneDepth: return .sceneDepth
        }
    }

    /// Checks `supportsFrameSemantics` before anything is enabled. Returns nil on devices
    /// without LiDAR (or without world tracking).
    static func bestSupported() -> DepthSemantic? {
        guard ARWorldTrackingConfiguration.isSupported else { return nil }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) { return .smoothedSceneDepth }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { return .sceneDepth }
        return nil
    }
}

/// The size and orientation of the camera view, for placing boxes on it.
struct CameraViewport {
    var size: CGSize
    var orientation: UIInterfaceOrientation
}

/// Set on the main actor when the camera view's size changes, read on the frame queue.
final class CameraViewportStore: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: CameraViewport?

    var value: CameraViewport? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

enum DepthSessionEvent {
    case interrupted
    case interruptionEnded
    case cameraAccessDenied
    case failed(String)
}

/// Starts and stops the ARKit session. Lives on the main actor.
///
/// Frame handling happens in `DepthFrameDelegate` on a background queue; results come
/// back here through `onReading` / `onSnapshot` / `onEvent`, always on the main actor.
@MainActor
final class DepthSessionController {
    /// Roughly 10 readings per second while running: the nearest surface in the center.
    var onReading: ((DepthReading) -> Void)?
    /// Roughly 10 per second while running: what is in the walking path.
    var onSnapshot: ((PathSnapshot) -> Void)?
    /// With each snapshot: boxes around what was seen, in camera-view points.
    var onBoxes: (([ObjectBox]) -> Void)?
    /// Where the camera view is, so boxes line up with the picture.
    let viewport = CameraViewportStore()
    var onEvent: ((DepthSessionEvent) -> Void)?

    private weak var session: ARSession?
    /// ARSession only keeps a weak reference to its delegate, so we keep the strong one.
    private var frameDelegate: DepthFrameDelegate?
    private let frameQueue = DispatchQueue(label: "UBAccessNavigator.depthFrames", qos: .userInitiated)

    /// Starts depth capture on the session that belongs to the camera preview view.
    func start(on session: ARSession, semantic: DepthSemantic) {
        let delegate = DepthFrameDelegate(
            semantic: semantic,
            onReading: { [weak self] reading in
                Task { @MainActor in self?.onReading?(reading) }
            },
            onSnapshot: { [weak self] snapshot in
                Task { @MainActor in self?.onSnapshot?(snapshot) }
            },
            onBoxes: { [weak self] boxes in
                Task { @MainActor in self?.onBoxes?(boxes) }
            },
            viewport: viewport,
            onEvent: { [weak self] event in
                Task { @MainActor in self?.onEvent?(event) }
            }
        )
        frameDelegate = delegate
        self.session = session

        let configuration = ARWorldTrackingConfiguration()
        configuration.frameSemantics = semantic.frameSemantics
        configuration.isLightEstimationEnabled = false
        // Horizontal planes give the floor's height, so low things on it (a step, a rock)
        // can be told apart from the floor itself.
        configuration.planeDetection = [.horizontal]

        session.delegateQueue = frameQueue
        session.delegate = delegate
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }

    func stop() {
        session?.pause()
        session?.delegate = nil
        session = nil
        frameDelegate = nil
    }
}

/// Receives ARKit callbacks on the frame queue and turns depth frames into readings
/// (nearest surface in the center) and path snapshots (what is in the walking path).
final class DepthFrameDelegate: NSObject, ARSessionDelegate {
    /// Fraction of the depth map's width and height to analyze, centered.
    static let centerFraction = 0.3
    /// Process at most ~10 frames per second; ARKit delivers up to 60.
    static let minimumInterval: TimeInterval = 0.1
    /// Look for people on every 2nd processed frame (about 5 times a second).
    static let peopleEveryNthFrame = 2

    private let semantic: DepthSemantic
    private let onReading: @Sendable (DepthReading) -> Void
    private let onSnapshot: @Sendable (PathSnapshot) -> Void
    private let onBoxes: @Sendable ([ObjectBox]) -> Void
    private let viewport: CameraViewportStore
    private let onEvent: @Sendable (DepthSessionEvent) -> Void
    // Only touched on the frame queue.
    private var lastProcessed: TimeInterval = 0
    private var processedFrames = 0
    private var pathScene = PathScene()
    private let peopleRequest: VNDetectHumanRectanglesRequest = {
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false
        return request
    }()

    init(semantic: DepthSemantic,
         onReading: @escaping @Sendable (DepthReading) -> Void,
         onSnapshot: @escaping @Sendable (PathSnapshot) -> Void,
         onBoxes: @escaping @Sendable ([ObjectBox]) -> Void,
         viewport: CameraViewportStore,
         onEvent: @escaping @Sendable (DepthSessionEvent) -> Void) {
        self.semantic = semantic
        self.onReading = onReading
        self.onSnapshot = onSnapshot
        self.onBoxes = onBoxes
        self.viewport = viewport
        self.onEvent = onEvent
    }

    // MARK: ARSessionDelegate

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard frame.timestamp - lastProcessed >= Self.minimumInterval else { return }
        lastProcessed = frame.timestamp

        // Read what we need from the frame here and don't keep it:
        // holding on to ARFrames starves ARKit of camera buffers.
        let depthData: ARDepthData?
        switch semantic {
        case .smoothedSceneDepth: depthData = frame.smoothedSceneDepth
        case .sceneDepth: depthData = frame.sceneDepth
        }

        guard let depthData else {
            // Depth missing from this frame (common for a moment after starting).
            onReading(DepthReading(status: .insufficientData, usableFraction: 0, timestamp: frame.timestamp))
            return
        }
        let sample = Self.centerSample(of: depthData, timestamp: frame.timestamp)
        onReading(DepthAnalyzer.analyze(sample))

        processedFrames += 1
        // Path awareness needs ARKit to know where the phone is; while tracking is
        // limited (just started, covered camera) positions jump, so skip those frames.
        guard case .normal = frame.camera.trackingState,
              let depthFrame = Self.depthFrame(from: frame, depthData: depthData) else { return }
        let people = processedFrames % Self.peopleEveryNthFrame == 0
            ? detectPeople(in: frame, depthWidth: depthFrame.width, depthHeight: depthFrame.height)
            : nil
        let snapshot = pathScene.process(depthFrame, detectedFloorHeight: Self.floorHeight(in: frame), detectedPeople: people)
        onSnapshot(snapshot)
        onBoxes(Self.screenBoxes(for: snapshot.objects, camera: frame.camera, pose: depthFrame.pose, viewport: viewport.value))
    }

    /// Projects each object's 3D box onto the camera view and takes the rectangle around
    /// it. Corners behind the camera are left out; boxes off screen or tiny are dropped.
    static func screenBoxes(for objects: [SeenObject], camera: ARCamera, pose: CameraPose,
                            viewport: CameraViewport?) -> [ObjectBox] {
        guard let viewport, viewport.size.width > 0, viewport.size.height > 0 else { return [] }
        let screen = CGRect(origin: .zero, size: viewport.size)
        var boxes: [ObjectBox] = []
        for object in objects {
            let inFront = object.corners.filter { pose.toCamera($0).z < -0.15 }
            guard inFront.count >= 2 else { continue }
            let points = inFront.map {
                camera.projectPoint(simd_float3($0.x, $0.y, $0.z), orientation: viewport.orientation,
                                    viewportSize: viewport.size)
            }
            let xs = points.map(\.x), ys = points.map(\.y)
            let rect = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            guard rect.intersects(screen) else { continue }
            let visible = rect.intersection(screen)
            guard visible.width >= 12, visible.height >= 12 else { continue }
            boxes.append(ObjectBox(id: object.id,
                                   label: "\(object.kind.boxLabel) · \(String(format: "%.1f", object.distance)) m",
                                   rect: visible, highlighted: object.inPath))
        }
        return boxes
    }

    // MARK: Path awareness

    /// Copies the whole depth map, plus the camera's intrinsics and pose, into a DepthFrame.
    static func depthFrame(from frame: ARFrame, depthData: ARDepthData) -> DepthFrame? {
        let depthMap = depthData.depthMap
        guard CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32 else { return nil }
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        let all = PixelRect(x: 0..<width, y: 0..<height)

        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(depthMap)
        var depths: [Float] = []
        depths.reserveCapacity(width * height)
        for y in 0..<height {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float32.self)
            for x in 0..<width { depths.append(row[x]) }
        }
        let confidences = confidenceValues(depthData.confidenceMap, width: width, height: height, region: (all.x, all.y))

        // ARKit's intrinsics are for the full camera image; scale them to the depth map.
        let k = frame.camera.intrinsics
        let scale = Float(width) / Float(frame.camera.imageResolution.width)
        let intrinsics = CameraIntrinsics(fx: k.columns.0.x, fy: k.columns.1.y,
                                          cx: k.columns.2.x, cy: k.columns.2.y).scaled(by: scale)
        let t = frame.camera.transform
        let pose = CameraPose(columns: [t.columns.0.x, t.columns.0.y, t.columns.0.z, t.columns.0.w,
                                        t.columns.1.x, t.columns.1.y, t.columns.1.z, t.columns.1.w,
                                        t.columns.2.x, t.columns.2.y, t.columns.2.z, t.columns.2.w,
                                        t.columns.3.x, t.columns.3.y, t.columns.3.z, t.columns.3.w])
        return DepthFrame(width: width, height: height, depths: depths, confidences: confidences,
                          intrinsics: intrinsics, pose: pose, timestamp: frame.timestamp)
    }

    /// Height of the floor plane ARKit has found below the camera, if any.
    static func floorHeight(in frame: ARFrame) -> Float? {
        let cameraHeight = frame.camera.transform.columns.3.y
        let floors = frame.anchors.compactMap { anchor -> Float? in
            guard let plane = anchor as? ARPlaneAnchor, case .floor = plane.classification else { return nil }
            let height = plane.transform.columns.3.y
            return height < cameraHeight - 0.5 ? height : nil
        }
        return floors.max()  // the closest floor below the camera
    }

    /// Finds people in the camera image with Vision and returns their boxes in depth-map
    /// pixels. Vision gets the image upright (`.right` for a portrait iPhone).
    private func detectPeople(in frame: ARFrame, depthWidth: Int, depthHeight: Int) -> [PixelRect] {
        let handler = VNImageRequestHandler(cvPixelBuffer: frame.capturedImage, orientation: .right, options: [:])
        do {
            try handler.perform([peopleRequest])
        } catch {
            return []
        }
        return (peopleRequest.results ?? []).compactMap { person in
            guard person.confidence >= 0.5 else { return nil }
            let box = person.boundingBox
            return PixelRect.fromPortraitVisionBox(minX: Float(box.minX), minY: Float(box.minY),
                                                   maxX: Float(box.maxX), maxY: Float(box.maxY),
                                                   depthWidth: depthWidth, depthHeight: depthHeight)
        }
    }

    func sessionWasInterrupted(_ session: ARSession) {
        pathScene.reset()  // positions after an interruption don't line up with the old map
        onEvent(.interrupted)
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        onEvent(.interruptionEnded)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        if (error as? ARError)?.code == .cameraUnauthorized {
            onEvent(.cameraAccessDenied)
        } else {
            onEvent(.failed(error.localizedDescription))
        }
    }

    // MARK: Reading the depth buffer

    /// Copies the centered region of the depth map (Float32 meters) and confidence map
    /// (UInt8 ARConfidenceLevel raw values) into plain arrays for DepthAnalyzer.
    static func centerSample(of depthData: ARDepthData, timestamp: TimeInterval) -> DepthSample {
        let depthMap = depthData.depthMap
        let empty = DepthSample(depths: [], confidences: nil, timestamp: timestamp)

        guard CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32 else { return empty }
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        let region = DepthAnalyzer.centerRegion(width: width, height: height, fraction: centerFraction)

        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return empty }
        let rowBytes = CVPixelBufferGetBytesPerRow(depthMap)

        var depths: [Float] = []
        depths.reserveCapacity(region.x.count * region.y.count)
        for y in region.y {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float32.self)
            for x in region.x { depths.append(row[x]) }
        }

        let confidences = confidenceValues(depthData.confidenceMap, width: width, height: height, region: region)
        return DepthSample(depths: depths, confidences: confidences, timestamp: timestamp)
    }

    private static func confidenceValues(
        _ map: CVPixelBuffer?,
        width: Int,
        height: Int,
        region: (x: Range<Int>, y: Range<Int>)
    ) -> [UInt8]? {
        guard let map,
              CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferGetWidth(map) == width,
              CVPixelBufferGetHeight(map) == height else { return nil }

        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(map)

        var values: [UInt8] = []
        values.reserveCapacity(region.x.count * region.y.count)
        for y in region.y {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in region.x { values.append(row[x]) }
        }
        return values
    }
}

#endif
