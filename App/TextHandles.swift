import SwiftUI

/// A frame around the slide's text with corner handles. Dragging a corner scales the text;
/// the renderer keeps it inside the safe area, so the frame snaps to the edge of the striped zones.
struct TextHandles: View {
    let slide: Slide
    @Binding var scale: Double
    @State private var drag: (start: Double, dist: CGFloat)?

    var body: some View {
        GeometryReader { geo in
            let k = geo.size.width / SlideRenderer.size.width
            if let lay = SlideRenderer.textLayout(slide.text, style: slide.style, position: slide.position, scale: CGFloat(scale)) {
                let frame = CGRect(x: lay.rect.minX * k, y: (SlideRenderer.size.height - lay.rect.maxY) * k,
                                   width: lay.rect.width * k, height: lay.rect.height * k).insetBy(dx: -4, dy: -4)
                ZStack(alignment: .topLeading) {
                    Rectangle().strokeBorder(Brand.green.opacity(0.9), style: StrokeStyle(lineWidth: 1.2, dash: [5, 3]))
                        .frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                        .allowsHitTesting(false)
                    ForEach(0..<4, id: \.self) { c in
                        let p = CGPoint(x: c % 2 == 0 ? frame.minX : frame.maxX, y: c < 2 ? frame.minY : frame.maxY)
                        Circle().fill(Brand.green).overlay(Circle().stroke(.white, lineWidth: 1.5))
                            .frame(width: 12, height: 12)
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                            .position(p)
                            .gesture(resize(center: CGPoint(x: frame.midX, y: frame.midY)))
                            .help("Drag to resize the text")
                    }
                }
                .coordinateSpace(name: "textHandles")
            }
        }
    }

    private func resize(center: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("textHandles"))
            .onChanged { v in
                if drag == nil {
                    drag = (scale, max(1, hypot(v.startLocation.x - center.x, v.startLocation.y - center.y)))
                }
                guard let g = drag else { return }
                let now = hypot(v.location.x - center.x, v.location.y - center.y)
                let wanted = max(0.3, min(2, g.start * Double(now / g.dist)))
                // Store what actually fits, so the value never runs past the safe area.
                if let lay = SlideRenderer.textLayout(slide.text, style: slide.style, position: slide.position, scale: CGFloat(wanted)) {
                    scale = Double(lay.pt / SlideRenderer.basePt)
                } else {
                    scale = wanted
                }
            }
            .onEnded { _ in drag = nil }
    }
}
