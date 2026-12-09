import SwiftUI

/// Loads the PNG from disk; reloads when the slide changes.
struct AsyncSlideImage: View {
    let url: URL
    let stamp: Slide

    var body: some View {
        // Read bytes each time: NSImage(contentsOf:) can hand back a stale image after a re-render.
        if let data = try? Data(contentsOf: url), let img = NSImage(data: data) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
        } else {
            Brand.surface2
        }
    }
}

/// One rendered slide at 9:16 with rounded corners.
struct SlideFace: View {
    @Environment(AppModel.self) private var model
    let draft: Draft
    let index: Int
    var radius: CGFloat = 10

    var body: some View {
        Color.clear
            .aspectRatio(9.0 / 16.0, contentMode: .fit)
            .overlay {
                AsyncSlideImage(url: model.slideURL(draft, index), stamp: draft.slides[index])
                    .id("\(draft.id)-\(index)-\(draft.slides[index].text)-\(draft.slides[index].style)-\(draft.slides[index].position)-\(draft.slides[index].textScale)-\(draft.slides[index].imagePath)")
            }
            .clipShape(RoundedRectangle(cornerRadius: radius))
    }
}

/// Four slides side by side. A plain grid, not a scroll view, so swipe gestures on the card never fight a scroller.
struct SlideGrid: View {
    let draft: Draft
    var columns = 4
    var spacing: CGFloat = 8

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns), spacing: spacing) {
            ForEach(draft.slides.indices, id: \.self) { i in
                SlideFace(draft: draft, index: i)
                    .overlay(alignment: .topLeading) {
                        Text("\(i + 1)").font(.gmfCaption)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(.black.opacity(0.35)))
                            .foregroundStyle(.white).padding(6)
                    }
            }
        }
    }
}

/// The areas Instagram and TikTok cover with their buttons, drawn as stripes over a 9:16 preview.
struct SafeAreaStripes: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let top = h * SlideRenderer.safeTop / SlideRenderer.size.height
            let bottom = h * SlideRenderer.safeBottom / SlideRenderer.size.height
            let right = w * SlideRenderer.safeRight / SlideRenderer.size.width
            ZStack(alignment: .topLeading) {
                Stripes().frame(width: w, height: top)
                Stripes().frame(width: w, height: bottom).offset(y: h - bottom)
                Stripes().frame(width: right, height: h - top - bottom).offset(x: w - right, y: top)
            }
        }
        .allowsHitTesting(false)
    }

    private struct Stripes: View {
        var body: some View {
            Canvas { ctx, size in
                var path = Path()
                var x: CGFloat = -size.height
                while x < size.width {
                    path.move(to: CGPoint(x: x, y: size.height))
                    path.addLine(to: CGPoint(x: x + size.height, y: 0))
                    x += 12
                }
                ctx.stroke(path, with: .color(Brand.coral.opacity(0.35)), lineWidth: 3)
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Brand.coral.opacity(0.08)))
            }
        }
    }
}

/// Picks the column count (all in one row, or two rows) that gives the biggest 9:16 slides in a stage.
enum DeckLayout {
    static let gap: CGFloat = Space.m
    static let pad: CGFloat = Space.m + 2

    static func best(in size: CGSize, count: Int, maxWidth: CGFloat = 340) -> (cols: Int, width: CGFloat) {
        let n = max(1, count)
        var best = (cols: n, width: CGFloat(40))
        for cols in Set([n, (n + 1) / 2]) where cols >= 1 {
            let rows = CGFloat((n + cols - 1) / cols)
            let c = CGFloat(cols)
            let byWidth = (size.width - 2 * pad - (c - 1) * gap - Space.s) / c
            let byHeight = ((size.height - 2 * pad - Space.l - (rows - 1) * gap) / rows) * 9.0 / 16.0
            let w = max(40, min(maxWidth, byWidth, byHeight))
            if w > best.width { best = (cols, w) }
        }
        return best
    }
}
