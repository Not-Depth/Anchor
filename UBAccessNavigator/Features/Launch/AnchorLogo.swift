import SwiftUI
import UIKit

// The Anchor logo, redrawn as vector shapes so each part can be animated on launch.
//
// Coordinates are in the 1254 × 1254 canvas of the original artwork and scaled to
// whatever square the shapes are drawn in. The navy parts turn white in Dark Mode so
// they stay visible on a black background; the cyan parts are the same in both.

enum AnchorBrand {
    /// Navy (#001E70) in Light Mode, white in Dark Mode.
    static let navy = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .white
            : UIColor(red: 0, green: 30 / 255, blue: 112 / 255, alpha: 1)
    })
    /// Cyan (#00D4FF).
    static let cyan = Color(red: 0, green: 212 / 255, blue: 1)
}

/// Maps points from the artwork's 1254-unit canvas into a drawing rectangle.
private struct LogoCanvas {
    static let size: CGFloat = 1254
    let rect: CGRect

    var scale: CGFloat { min(rect.width, rect.height) / Self.size }

    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let origin = CGPoint(x: rect.midX - Self.size * scale / 2, y: rect.midY - Self.size * scale / 2)
        return CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
    }

    /// Points along a circle from `start` to `end` degrees (0° = right, 90° = down).
    func arcPoints(center: CGPoint, radius: CGFloat, from start: Double, to end: Double, steps: Int = 72) -> [CGPoint] {
        (0...steps).map { i in
            let angle = (start + (end - start) * Double(i) / Double(steps)) * .pi / 180
            return point(center.x + radius * CGFloat(cos(angle)), center.y + radius * CGFloat(sin(angle)))
        }
    }
}

/// The ring at the top, as a circle to be stroked (so it can be drawn in with `trim`).
struct LogoRing: Shape {
    static let lineWidth: CGFloat = 80

    func path(in rect: CGRect) -> Path {
        let canvas = LogoCanvas(rect: rect)
        var path = Path()
        // Start at the bottom, where the ring meets the shank, and go all the way round.
        path.addLines(canvas.arcPoints(center: CGPoint(x: 624, y: 357), radius: 114, from: 90, to: 450, steps: 120))
        path.closeSubpath()
        return path
    }
}

/// The tapered neck under the ring and the straight bar below it.
struct LogoShank: Shape {
    func path(in rect: CGRect) -> Path {
        let c = LogoCanvas(rect: rect)
        var path = Path()
        path.move(to: c.point(549, 470))
        path.addLine(to: c.point(703, 470))
        path.addLine(to: c.point(754, 668))
        path.addQuadCurve(to: c.point(713, 722), control: c.point(759, 722))
        path.addLine(to: c.point(541, 722))
        path.addQuadCurve(to: c.point(500, 668), control: c.point(495, 722))
        path.closeSubpath()
        path.addRect(CGRect(origin: c.point(561, 700), size: CGSize(width: 131 * c.scale, height: 300 * c.scale)))
        return path
    }
}

/// The curved bottom of the anchor, between its two arms.
struct LogoCrown: Shape {
    func path(in rect: CGRect) -> Path {
        let c = LogoCanvas(rect: rect)
        var path = Path()
        // Outer edge from the left arm, under the bottom, to the right arm...
        path.addLines(c.arcPoints(center: CGPoint(x: 626.5, y: 736), radius: 375, from: 176.33, to: 3.67, steps: 96))
        // ...then back along the inner edge.
        let inner = c.arcPoints(center: CGPoint(x: 626.5, y: 715), radius: 268, from: 9.67, to: 170.33, steps: 96)
        for point in inner { path.addLine(to: point) }
        path.closeSubpath()
        return path
    }
}

/// A wedge opening from the bottom of the crown, used to reveal it from the middle outward.
struct CrownReveal: Shape {
    /// 0 shows nothing, 1 shows the whole crown.
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let c = LogoCanvas(rect: rect)
        let spread = 100 * Double(progress)
        var path = Path()
        path.move(to: c.point(626.5, 600))
        path.addLines([c.point(626.5, 600)] + c.arcPoints(center: CGPoint(x: 626.5, y: 600), radius: 700,
                                                          from: 90 - spread, to: 90 + spread, steps: 48))
        path.closeSubpath()
        return path
    }
}

/// One of the arrowheads at the ends of the arms.
struct LogoFluke: Shape {
    var mirrored = false

    /// Where the arrowhead sits on the arm, as a unit point of the logo's square (for
    /// scaling it in from there).
    static func anchor(mirrored: Bool) -> UnitPoint {
        UnitPoint(x: (mirrored ? 939 : 314) / LogoCanvas.size, y: 790 / LogoCanvas.size)
    }

    func path(in rect: CGRect) -> Path {
        let c = LogoCanvas(rect: rect)
        // The left arrowhead; the right one is its mirror image.
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { mirrored ? c.point(1250 - x, y) : c.point(x + 3, y) }
        var path = Path()
        path.move(to: p(296, 636))
        path.addQuadCurve(to: p(326, 636), control: p(311, 620))
        path.addLine(to: p(426, 736))
        path.addCurve(to: p(398, 799), control1: p(442, 752), control2: p(437, 797))
        path.addQuadCurve(to: p(372, 788), control: p(385, 788))
        path.addLine(to: p(250, 788))
        path.addQuadCurve(to: p(227, 799), control: p(237, 799))
        path.addCurve(to: p(196, 736), control1: p(185, 797), control2: p(180, 752))
        path.closeSubpath()
        return path
    }
}

/// The cyan navigation arrow inside the neck.
struct LogoArrow: Shape {
    func path(in rect: CGRect) -> Path {
        let c = LogoCanvas(rect: rect)
        var path = Path()
        path.move(to: c.point(637.9, 517.3))
        path.addLine(to: c.point(709.3, 662.9))
        path.addQuadCurve(to: c.point(699.3, 672.9), control: c.point(719.0, 682.7))
        path.addLine(to: c.point(633.7, 640.1))
        path.addQuadCurve(to: c.point(619.3, 640.1), control: c.point(626.5, 636.5))
        path.addLine(to: c.point(553.7, 672.9))
        path.addQuadCurve(to: c.point(543.7, 662.9), control: c.point(534.0, 682.7))
        path.addLine(to: c.point(615.1, 517.3))
        path.addQuadCurve(to: c.point(637.9, 517.3), control: c.point(626.5, 494.0))
        path.closeSubpath()
        return path
    }
}

/// One of the two cyan signal arcs, as a line to be stroked with round ends.
struct LogoSignal: Shape {
    /// 0 is the small inner arc, 1 the large outer arc.
    var index: Int

    static func lineWidth(index: Int) -> CGFloat { index == 0 ? 58 : 60 }

    func path(in rect: CGRect) -> Path {
        let c = LogoCanvas(rect: rect)
        var path = Path()
        if index == 0 {
            path.addLines(c.arcPoints(center: CGPoint(x: 781.7, y: 431.4), radius: 136.6, from: -77.5, to: 6.5, steps: 48))
        } else {
            path.addLines(c.arcPoints(center: CGPoint(x: 769.1, y: 440), radius: 251.4, from: -87.0, to: 4.1, steps: 64))
        }
        return path
    }
}

/// The whole logo, with each part's animation progress (0 hidden, 1 fully drawn).
struct AnchorLogo: View {
    var ring: CGFloat = 1
    var shank: CGFloat = 1
    var crown: CGFloat = 1
    var flukes: CGFloat = 1
    var arrow: CGFloat = 1
    var innerSignal: CGFloat = 1
    var outerSignal: CGFloat = 1

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let scale = side / LogoCanvas.size
            ZStack {
                LogoRing()
                    .trim(from: 0, to: ring)
                    .stroke(AnchorBrand.navy, style: StrokeStyle(lineWidth: LogoRing.lineWidth * scale, lineCap: .butt))
                LogoShank()
                    .fill(AnchorBrand.navy)
                    .scaleEffect(x: 1, y: max(shank, 0.001), anchor: UnitPoint(x: 0.5, y: 470 / LogoCanvas.size))
                LogoCrown()
                    .fill(AnchorBrand.navy)
                    .mask { CrownReveal(progress: crown) }
                LogoFluke(mirrored: false)
                    .fill(AnchorBrand.navy)
                    .scaleEffect(max(flukes, 0.001), anchor: LogoFluke.anchor(mirrored: false))
                LogoFluke(mirrored: true)
                    .fill(AnchorBrand.navy)
                    .scaleEffect(max(flukes, 0.001), anchor: LogoFluke.anchor(mirrored: true))
                LogoArrow()
                    .fill(AnchorBrand.cyan)
                    .offset(y: (1 - arrow) * 60 * scale)
                    .opacity(Double(arrow))
                LogoSignal(index: 0)
                    .trim(from: 0, to: innerSignal)
                    .stroke(AnchorBrand.cyan, style: StrokeStyle(lineWidth: LogoSignal.lineWidth(index: 0) * scale, lineCap: .round))
                    .opacity(innerSignal > 0 ? 1 : 0)
                LogoSignal(index: 1)
                    .trim(from: 0, to: outerSignal)
                    .stroke(AnchorBrand.cyan, style: StrokeStyle(lineWidth: LogoSignal.lineWidth(index: 1) * scale, lineCap: .round))
                    .opacity(outerSignal > 0 ? 1 : 0)
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Anchor")
        .accessibilityAddTraits(.isImage)
    }
}
