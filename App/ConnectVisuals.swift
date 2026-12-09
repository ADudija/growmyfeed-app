import SwiftUI

/// Brand colours and copy per platform, matching PLAT in the mockups.
extension PostPlatform {
    var tint: Color { self == .instagram ? Brand.hex(0xE1306C) : Brand.hex(0x25F4EE) }
    var gradient: LinearGradient {
        let colors: [Color] = self == .instagram
            ? [Brand.hex(0xF58529), Brand.hex(0xDD2A7B), Brand.hex(0x8134AF)]
            : [Brand.hex(0x25F4EE), .black, Brand.hex(0xFE2C55)]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    var blurb: String { self == .instagram ? "Photos and Reels" : "Videos and slideshows" }
}

/// Set true to draw every screen in its final state with no motion (offline rendering).
private struct StaticMotionKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var gmfStaticMotion: Bool {
        get { self[StaticMotionKey.self] }
        set { self[StaticMotionKey.self] = newValue }
    }
}

// MARK: Glyphs (24 grid)

struct InstagramGlyph: View {
    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height) / 24
            ZStack {
                RoundedRectangle(cornerRadius: 5 * s).stroke(lineWidth: 2 * s).frame(width: 18 * s, height: 18 * s)
                Circle().stroke(lineWidth: 2 * s).frame(width: 8 * s, height: 8 * s)
                Circle().frame(width: 2 * s, height: 2 * s).offset(x: 5.5 * s, y: -5.5 * s)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

struct TikTokGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        let ox = rect.midX - 12 * s, oy = rect.midY - 12 * s
        var cur = CGPoint.zero
        var p = Path()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        func move(_ x: CGFloat, _ y: CGFloat) { cur = CGPoint(x: x, y: y); p.move(to: pt(x, y)) }
        func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ e: CGFloat, _ f: CGFloat) {
            p.addCurve(to: pt(cur.x + e, cur.y + f), control1: pt(cur.x + a, cur.y + b), control2: pt(cur.x + c, cur.y + d))
            cur = CGPoint(x: cur.x + e, y: cur.y + f)
        }
        func line(_ dx: CGFloat, _ dy: CGFloat) { cur = CGPoint(x: cur.x + dx, y: cur.y + dy); p.addLine(to: pt(cur.x, cur.y)) }
        move(16.6, 3)
        curve(0.3, 2.2, 1.6, 3.6, 3.9, 3.8)
        line(0, 3.1)
        curve(-1.4, 0.1, -2.6, -0.3, -3.9, -1.1)
        line(0, 5.9)
        curve(0, 3.9, -3.3, 6.5, -7, 5.6)
        curve(-4.4, -1.1, -5.3, -7, -1.2, -8.9)
        curve(1, -0.5, 2.2, -0.6, 3.3, -0.4)
        line(0, 3.2)
        curve(-0.4, -0.1, -0.9, -0.2, -1.3, -0.1)
        curve(-1.6, 0.2, -2.4, 2, -1.4, 3.3)
        curve(1, 1.3, 3.3, 0.9, 3.6, -0.9)
        curve(0.1, -0.4, 0.1, -0.8, 0.1, -1.2)
        p.addLine(to: pt(cur.x, 3))
        p.closeSubpath()
        return p
    }
}

struct PlatformGlyph: View {
    let platform: PostPlatform
    var body: some View {
        if platform == .instagram { InstagramGlyph() } else { TikTokGlyph().fill() }
    }
}

struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + rect.width * 0.12, y: rect.midY + rect.height * 0.05))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.4, y: rect.maxY - rect.height * 0.12))
        p.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.1, y: rect.minY + rect.height * 0.15))
        return p
    }
}

// MARK: Chip

/// Rounded square with the platform glyph in white on its brand gradient. `busy` spins a ring around it.
struct PlatformChip: View {
    let platform: PostPlatform
    var size: CGFloat = 40
    var busy = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    @State private var spin = false

    var body: some View {
        RoundedRectangle(cornerRadius: size / 4, style: .continuous)
            .fill(platform.gradient)
            .frame(width: size, height: size)
            .overlay(PlatformGlyph(platform: platform).foregroundStyle(.white).frame(width: size * 0.5, height: size * 0.5))
            .overlay(RoundedRectangle(cornerRadius: size / 4, style: .continuous).stroke(Color.white.opacity(0.12)))
            .overlay {
                if busy {
                    RoundedRectangle(cornerRadius: size / 4 + 4, style: .continuous)
                        .inset(by: -4)
                        .trim(from: 0, to: 0.28)
                        .stroke(platform.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(spin && !reduce ? 360 : 0))
                        .opacity(reduce || still ? 0.6 : 1)
                }
            }
            .onChange(of: busy, initial: true) { _, on in
                guard on, !reduce, !still else { spin = false; return }
                withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { spin = true }
            }
    }
}

// MARK: Motion helpers

private struct RiseIn: ViewModifier {
    let delay: Double
    var distance: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || still ? 1 : 0)
            .offset(y: shown || still || reduce ? 0 : distance)
            .onAppear {
                withAnimation(reduce ? .easeOut(duration: 0.3).delay(delay) : .spring(response: 0.55, dampingFraction: 0.78).delay(delay)) { shown = true }
            }
    }
}

extension View {
    /// Fades and springs up after `delay` seconds. Reduce Motion: fade only.
    func riseIn(_ delay: Double = 0, distance: CGFloat = 14) -> some View { modifier(RiseIn(delay: delay, distance: distance)) }
}

/// A chip that floats in (spring, staggered) and then bobs gently.
struct FloatingChip: View {
    let platform: PostPlatform
    var size: CGFloat
    var delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    @State private var bob = false

    var body: some View {
        PlatformChip(platform: platform, size: size)
            .shadow(color: platform.tint.opacity(0.35), radius: size / 4)
            .offset(y: bob ? -4 : 3)
            .riseIn(delay, distance: 28)
            .onAppear {
                guard !reduce, !still else { return }
                withAnimation(.easeInOut(duration: 2.6 + delay).repeatForever(autoreverses: true).delay(delay + 0.5)) { bob = true }
            }
    }
}

/// Both chips side by side over a slow, soft glow.
struct ConnectHero: View {
    var size: CGFloat = 64
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    @State private var pulse = false

    var body: some View {
        HStack(spacing: size / 3) {
            FloatingChip(platform: .instagram, size: size, delay: 0)
            FloatingChip(platform: .tiktok, size: size, delay: 0.12)
        }
        .padding(size * 0.7)
        .background {
            ZStack {
                Circle().fill(RadialGradient(colors: [PostPlatform.instagram.tint.opacity(0.28), .clear], center: .center, startRadius: 0, endRadius: size * 1.5))
                    .offset(x: -size * 0.5)
                Circle().fill(RadialGradient(colors: [PostPlatform.tiktok.tint.opacity(0.22), .clear], center: .center, startRadius: 0, endRadius: size * 1.5))
                    .offset(x: size * 0.5)
            }
            .scaleEffect(pulse ? 1.12 : 0.92)
            .opacity(pulse ? 1 : 0.7)
        }
        .onAppear {
            guard !reduce, !still else { return }
            withAnimation(.easeInOut(duration: 3.4).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}
