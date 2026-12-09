import SwiftUI

/// The look that follows the platform being used: a soft accent for highlights, borders and the window glow.
/// Main buttons stay brand green.
struct PlatformTheme: Equatable {
    let platform: PostPlatform
    let accent: Color
    let secondary: Color

    init(_ p: PostPlatform) {
        platform = p
        accent = p.tint
        secondary = p == .instagram ? Brand.hex(0x8134AF) : Brand.hex(0xFE2C55)
    }

    /// Two soft pools of colour in the top corners of the window.
    var glow: some View {
        ZStack {
            RadialGradient(colors: [accent.opacity(0.13), .clear], center: .topLeading, startRadius: 0, endRadius: 520)
            RadialGradient(colors: [secondary.opacity(0.07), .clear], center: .topTrailing, startRadius: 0, endRadius: 420)
        }
        .allowsHitTesting(false)
    }
}

private struct PlatformThemeKey: EnvironmentKey { static let defaultValue = PlatformTheme(.instagram) }
extension EnvironmentValues {
    var platformTheme: PlatformTheme {
        get { self[PlatformThemeKey.self] }
        set { self[PlatformThemeKey.self] = newValue }
    }
}

extension View {
    /// Animates theme changes over 0.35 s; none with Reduce Motion or in static renders.
    func themeAnimation(_ p: PostPlatform) -> some View { modifier(ThemeAnimation(platform: p)) }
}

private struct ThemeAnimation: ViewModifier {
    let platform: PostPlatform
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    func body(content: Content) -> some View {
        content.animation(reduce || still ? nil : .easeInOut(duration: 0.35), value: platform)
    }
}
