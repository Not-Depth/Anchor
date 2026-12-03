import SwiftUI

/// A box around something LiDAR or Vision found, in camera-view points.
struct ObjectBox: Identifiable, Equatable {
    /// Stays the same while the object is followed, so the box moves instead of popping.
    var id: Int
    /// e.g. "Pole · 1.8 m"
    var label: String
    var rect: CGRect
    /// In the walking path (or a person about to cross it).
    var highlighted: Bool
}

/// Draws labeled boxes over the camera, like hit boxes in a game: orange for things in
/// your path, cyan for everything else nearby. Visual only; warnings are spoken.
struct ObjectBoxesOverlay: View {
    let boxes: [ObjectBox]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(boxes) { box in
                let color = box.highlighted ? Color.orange : AnchorBrand.cyan
                RoundedRectangle(cornerRadius: 6)
                    .stroke(color, lineWidth: 3)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .frame(width: box.rect.width, height: box.rect.height)
                    .overlay(alignment: .topLeading) {
                        Text(box.label)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(color, in: RoundedRectangle(cornerRadius: 4))
                            .fixedSize()
                            // Above the box, or just inside it when the box reaches the top.
                            .offset(y: box.rect.minY >= 24 ? -24 : 4)
                    }
                    .position(x: box.rect.midX, y: box.rect.midY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.linear(duration: 0.15), value: boxes)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
