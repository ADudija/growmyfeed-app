import SwiftUI
import AppKit

/// One spacing scale for the whole app.
enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    static let huge: CGFloat = 48
}

/// One type scale: largeTitle 34 heavy, title 24 bold, headline 17 semibold, body 15, callout 13, caption 11 mono.
extension Font {
    static let gmfLargeTitle = Font.system(size: 34, weight: .heavy, design: .rounded)
    static let gmfTitle = Font.system(size: 24, weight: .bold, design: .rounded)
    static let gmfHeadline = Font.system(size: 17, weight: .semibold)
    static let gmfBody = Font.system(size: 15)
    static let gmfCallout = Font.system(size: 13)
    static let gmfCaption = Font.system(size: 11, weight: .medium, design: .monospaced)
}

/// Control heights: 32 regular, 40 large. Cards use radius 14.
enum Metric {
    static let regular: CGFloat = 32
    static let large: CGFloat = 40
    static let cardRadius: CGFloat = 14
    static let windowMin = CGSize(width: 1200, height: 780)
    static let windowDefault = CGSize(width: 1360, height: 860)
}

/// Website palette, dark only.
enum Brand {
    static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    static let black = hex(0x000000)
    static let surface0 = hex(0x0A0A0A)
    static let surface1 = hex(0x121212)
    static let surface2 = hex(0x1C1C1C)
    static let text = hex(0xFAFAFA)
    static let muted = hex(0x8A8A8A)
    static let green = hex(0x4ADE80)
    static let onGreen = hex(0x04140B)
    static let violet = hex(0xA78BFA)
    static let sky = hex(0x60A5FA)
    static let coral = hex(0xFF5A6E)
    static let amber = hex(0xFBBF24)
    static let line = Color.white.opacity(0.09)
    static let hover = Color.white.opacity(0.06)

    // Window and card grounds from the mockups.
    static let win = hex(0x0B0B0B)
    static let paper = hex(0x141414)
    static let soft = hex(0x181818)
}

/// The mark on a 64 grid: two slides and the leaf. `part` picks which piece to draw.
struct MarkShape: Shape {
    enum Part { case slide1, slide2, leaf }
    var part: Part

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 64
        let ox = rect.minX + (rect.width - 64 * s) / 2
        let oy = rect.minY + (rect.height - 64 * s) / 2
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        var path = Path()
        switch part {
        case .slide1:
            path.addRoundedRect(in: CGRect(x: ox + 6 * s, y: oy + 34 * s, width: 14 * s, height: 22 * s),
                                cornerSize: CGSize(width: 4 * s, height: 4 * s))
        case .slide2:
            path.addRoundedRect(in: CGRect(x: ox + 25 * s, y: oy + 23 * s, width: 14 * s, height: 33 * s),
                                cornerSize: CGSize(width: 4 * s, height: 4 * s))
        case .leaf:
            let k: CGFloat = 4 * 0.5523
            path.move(to: p(44, 56))
            path.addCurve(to: p(40, 52), control1: p(44 - k, 56), control2: p(40, 52 + k))
            path.addLine(to: p(40, 24))
            path.addCurve(to: p(56, 8), control1: p(40, 15.2), control2: p(47.2, 8))
            path.addLine(to: p(58, 8))
            path.addLine(to: p(58, 52))
            path.addCurve(to: p(54, 56), control1: p(58, 52 + k), control2: p(54 + k, 56))
            path.closeSubpath()
        }
        return path
    }
}

/// The full mark: slides in `slides` color, leaf in `leaf` color.
struct BrandMark: View {
    var size: CGFloat = 22
    var slides: Color = Brand.text
    var leaf: Color = Brand.green

    var body: some View {
        ZStack {
            MarkShape(part: .slide1).fill(slides.opacity(0.45))
            MarkShape(part: .slide2).fill(slides.opacity(0.72))
            MarkShape(part: .leaf).fill(leaf)
        }
        .frame(width: size, height: size)
    }
}

/// Like the landing page: "gmf" with the mark at rest; on hover the mark tips and
/// grows and the letters slide out into "growmyfeed".
/// The mark, alive: the three parts grow up from the bottom one after another when it
/// appears, ripple like an equalizer while `working`, and settle when it stops.
struct AnimatedMark: View {
    var size: CGFloat = 28
    var working = false
    var slides: Color = Brand.text
    var leaf: Color = Brand.green
    @State private var grown = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !working)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            ZStack {
                part(.slide1, slides.opacity(0.45), 0, t)
                part(.slide2, slides.opacity(0.72), 1, t)
                part(.leaf, leaf, 2, t)
            }
        }
        .frame(width: size, height: size)
        .onAppear { withAnimation(.spring(response: 0.6, dampingFraction: 0.6)) { grown = true } }
    }

    private func part(_ p: MarkShape.Part, _ color: Color, _ i: Int, _ t: Double) -> some View {
        let wave = working ? 0.72 + 0.28 * (0.5 + 0.5 * sin(t * 5 - Double(i) * 0.9)) : 1
        return MarkShape(part: p).fill(color)
            .scaleEffect(x: 1, y: grown ? wave : 0.05, anchor: .bottom)
            .rotationEffect(.degrees(p == .leaf && working ? 6 * sin(t * 3) : 0), anchor: .bottom)
            .animation(.spring(response: 0.6, dampingFraction: 0.6).delay(Double(i) * 0.09), value: grown)
    }
}

struct Wordmark: View {
    var size: CGFloat = 17
    @State private var hover = false

    var body: some View {
        HStack(spacing: Space.s) {
            BrandMark(size: size + 3)
                .rotationEffect(.degrees(hover ? -12 : 0))
                .scaleEffect(hover ? 1.1 : 1)
            HStack(spacing: 0) {
                part("g", .heavy); hidden("row", .heavy)
                part("m", .medium, dim: true); hidden("y", .medium, dim: true)
                part("f", .heavy); hidden("eed", .heavy)
            }
            .font(.system(size: size, design: .rounded))
            .foregroundStyle(Brand.text)
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.spring(response: 0.45, dampingFraction: 0.62)) { hover = h } }
        .accessibilityElement(children: .ignore).accessibilityLabel("growmyfeed")
    }

    private func part(_ t: String, _ w: Font.Weight, dim: Bool = false) -> some View {
        Text(t).fontWeight(w).opacity(dim ? 0.6 : 1)
    }

    @ViewBuilder private func hidden(_ t: String, _ w: Font.Weight, dim: Bool = false) -> some View {
        if hover {
            part(t, w, dim: dim).transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .leading)), removal: .opacity))
        }
    }
}

// MARK: Shared small controls

/// Hover highlight for any clickable row or card.
struct HoverFill: ViewModifier {
    var radius: CGFloat = 10
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius).fill(hovering ? Brand.hover : .clear))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    func hoverFill(radius: CGFloat = 10) -> some View { modifier(HoverFill(radius: radius)) }

    /// Card look: radius 14, 1 px line, surface fill.
    func card(padding: CGFloat = Space.l) -> some View {
        self.padding(padding)
            .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(Brand.paper))
            .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(Brand.line))
    }

    func inputField() -> some View {
        self.textFieldStyle(.plain)
            .font(.gmfBody)
            .padding(.horizontal, Space.m)
            .frame(minHeight: Metric.large)
            .background(RoundedRectangle(cornerRadius: 10).fill(Brand.paper))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Brand.line))
    }

    /// A multi-line editor on the card surface.
    func editorField(height: CGFloat) -> some View {
        self.font(.gmfBody)
            .scrollContentBackground(.hidden)
            .frame(height: height)
            .padding(Space.s)
            .background(RoundedRectangle(cornerRadius: 10).fill(Brand.paper))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Brand.line))
    }
}

struct GMFButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, plain }
    var kind: Kind = .secondary
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        ButtonBody(configuration: configuration, kind: kind, large: large)
    }

    struct ButtonBody: View {
        let configuration: Configuration
        let kind: Kind
        let large: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: large ? 15 : 13, weight: .semibold))
                .padding(.horizontal, large ? Space.xl : Space.l)
                .frame(minHeight: large ? Metric.large : Metric.regular)
                .foregroundStyle(fg)
                .background(RoundedRectangle(cornerRadius: 9).fill(bg))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(kind == .secondary ? Brand.line : .clear))
                .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
                .contentShape(RoundedRectangle(cornerRadius: 9))
                .onHover { hovering = $0 }
        }

        private var fg: Color {
            switch kind {
            case .primary: Brand.onGreen
            case .secondary: Brand.text
            case .plain: hovering ? Brand.text : Brand.muted
            }
        }
        private var bg: Color {
            switch kind {
            case .primary: hovering ? Brand.green.opacity(0.88) : Brand.green
            case .secondary: hovering ? Brand.surface2 : Brand.soft
            case .plain: hovering ? Brand.hover : .clear
            }
        }
    }
}

extension ButtonStyle where Self == GMFButtonStyle {
    static var gmf: GMFButtonStyle { GMFButtonStyle() }
    static func gmf(_ kind: GMFButtonStyle.Kind, large: Bool = false) -> GMFButtonStyle { GMFButtonStyle(kind: kind, large: large) }
}

/// Square icon button with a tooltip.
struct IconButton: View {
    let symbol: String
    let tip: String
    var active = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: Metric.regular, height: Metric.regular)
                .foregroundStyle(active ? Brand.green : hovering ? Brand.text : Brand.muted)
                .background(RoundedRectangle(cornerRadius: 9).fill(hovering ? Brand.hover : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(tip)
        .accessibilityLabel(tip)
    }
}

struct Eyebrow: View {
    let text: String
    var color: Color = Brand.muted
    init(_ text: String, color: Color = Brand.muted) { self.text = text; self.color = color }

    var body: some View {
        Text(text.uppercased()).font(.gmfCaption).tracking(1.2).foregroundStyle(color)
    }
}

struct Pill: View {
    enum Tone { case ok, wait, mute, warn }
    let text: String
    var tone: Tone = .mute

    var body: some View {
        Text(text)
            .font(.gmfCaption)
            .padding(.horizontal, Space.s).padding(.vertical, 3)
            .foregroundStyle(fg)
            .background(Capsule().fill(bg))
    }
    private var fg: Color {
        switch tone {
        case .ok: Brand.green
        case .wait: Color(red: 0.77, green: 0.71, blue: 0.99)
        case .warn: Brand.amber
        case .mute: Brand.muted
        }
    }
    private var bg: Color {
        switch tone {
        case .ok: Brand.green.opacity(0.14)
        case .wait: Brand.violet.opacity(0.16)
        case .warn: Brand.amber.opacity(0.14)
        case .mute: Brand.soft
        }
    }
}

struct CardBox<Content: View>: View {
    var padding: CGFloat = Space.l
    @ViewBuilder var content: Content
    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: padding)
    }
}

/// Segmented control in the mockup's look.
struct Seg<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    let label: (T) -> String

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { o in
                Button { selection = o } label: {
                    Text(label(o))
                        .font(.system(size: 13, weight: selection == o ? .semibold : .regular))
                        .frame(maxWidth: .infinity, minHeight: Metric.regular - 6)
                        .background(RoundedRectangle(cornerRadius: 7).fill(selection == o ? Brand.win : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverFill(radius: 7)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10).fill(Brand.soft))
    }
}

struct ChipToggle: View {
    let title: String
    @Binding var on: Bool
    @State private var hovering = false
    var body: some View {
        Button { on.toggle() } label: {
            Text(title)
                .font(.gmfCallout.weight(.medium))
                .foregroundStyle(on ? Color.black : Brand.text)
                .padding(.horizontal, Space.m).frame(height: Metric.regular)
                .background(Capsule().fill(on ? Brand.text : hovering ? Brand.surface2 : Brand.paper))
                .overlay(Capsule().stroke(Brand.line))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct ChipButton: View {
    let title: String
    var symbol: String?
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.xs + 2) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11)) }
                Text(title).font(.gmfCallout).lineLimit(1)
            }
            .fixedSize()
            .padding(.horizontal, Space.m).frame(height: Metric.regular)
            .background(Capsule().fill(hovering ? Brand.surface2 : Brand.win))
            .overlay(Capsule().stroke(Brand.line))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A small keyboard key, for hints like  ←  Skip.
struct KeyHint: View {
    let key: String
    let label: String
    var body: some View {
        HStack(spacing: Space.s - 2) {
            Text(key).font(.gmfCaption)
                .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(Brand.soft))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Brand.line))
            Text(label).font(.gmfCaption).foregroundStyle(Brand.muted)
        }
    }
}

/// Mark illustration, one sentence, one button.
struct EmptyState: View {
    let title: String
    let text: String
    var button: String?
    var tint: Color = Brand.green
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: Space.m) {
            BrandMark(size: 56, slides: Brand.text, leaf: tint).opacity(0.9)
            Text(title).font(.gmfTitle)
            Text(text).font(.gmfBody).foregroundStyle(Brand.muted).multilineTextAlignment(.center).frame(maxWidth: 380)
            if let button { Button(button, action: action).buttonStyle(.gmf(.primary, large: true)).padding(.top, Space.xs) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Space.xl)
    }
}

struct PageHead<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).font(.gmfTitle)
                if let subtitle { Text(subtitle).font(.gmfCallout).foregroundStyle(Brand.muted) }
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, Space.xxl).padding(.vertical, Space.l)
        .frame(minHeight: 72)
        .overlay(alignment: .bottom) { Rectangle().fill(Brand.line).frame(height: 1) }
    }
}

extension PageHead where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}
