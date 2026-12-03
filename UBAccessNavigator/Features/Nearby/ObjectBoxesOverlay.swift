import SwiftUI

/// Draws labeled boxes over the camera, like hit boxes in a game: orange for things in
/// your path, cyan for everything else nearby. People also get their stick figure drawn
/// on them, and no other box is ever drawn over a person. Visual only; warnings are spoken.
struct ObjectBoxesOverlay: View {
    let boxes: [ObjectBox]

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Stick figures first, so boxes and labels stay on top.
            ForEach(boxes.filter(\.isPerson)) { box in
                stickFigure(box)
                    .stroke(color(for: box), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .shadow(color: .black.opacity(0.6), radius: 2)
            }
            ForEach(boxes) { box in
                let color = color(for: box)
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

    private func color(for box: ObjectBox) -> Color {
        box.highlighted ? Color.orange : AnchorBrand.cyan
    }

    /// The bones and head of a person's stick figure, in the overlay's coordinates.
    private func stickFigure(_ box: ObjectBox) -> Path {
        var path = Path()
        for bone in box.bones {
            path.move(to: bone.from)
            path.addLine(to: bone.to)
        }
        if let head = box.head {
            path.addEllipse(in: head)
        }
        return path
    }
}
