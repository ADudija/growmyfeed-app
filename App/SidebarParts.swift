import SwiftUI

/// Top of the sidebar: the mark on a soft platform glow, the full wordmark and a tagline.
struct SidebarLogo: View {
    @Environment(\.platformTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    @State private var grown = false
    @State private var glow = false
    private var calm: Bool { reduce || still }

    var body: some View {
        HStack(spacing: Space.m) {
            ZStack {
                Circle().fill(RadialGradient(colors: [theme.accent.opacity(0.5), .clear], center: .center, startRadius: 0, endRadius: 28))
                    .frame(width: 56, height: 56)
                    .opacity(calm ? 0.7 : glow ? 0.95 : 0.45)
                    .scaleEffect(calm ? 1 : glow ? 1.08 : 0.92)
                markView
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                wordmark
                Text("posts that grow").font(.system(size: 10, design: .monospaced)).foregroundStyle(Brand.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.xs)
        .themeAnimation(theme.platform)
        .accessibilityElement(children: .ignore).accessibilityLabel("growmyfeed, posts that grow")
        .onAppear {
            if calm { grown = true; return }
            withAnimation(.spring(response: 0.6, dampingFraction: 0.6)) { grown = true }
            withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) { glow = true }
        }
    }

    private var markView: some View {
        ZStack {
            piece(.slide1, Brand.text.opacity(0.45), 0)
            piece(.slide2, Brand.text.opacity(0.72), 1)
            piece(.leaf, Brand.green, 2)
        }
        .frame(width: 34, height: 34)
    }

    private func piece(_ p: MarkShape.Part, _ color: Color, _ i: Int) -> some View {
        MarkShape(part: p).fill(color)
            .scaleEffect(x: 1, y: grown ? 1 : 0.05, anchor: .bottom)
            .opacity(calm ? 1 : grown ? 1 : 0)
            .animation(calm ? nil : .spring(response: 0.6, dampingFraction: 0.6).delay(Double(i) * 0.09), value: grown)
    }

    private var wordmark: some View {
        HStack(spacing: 0) {
            Text("grow").fontWeight(.heavy)
            Text("my").fontWeight(.light).opacity(0.6)
            Text("feed").fontWeight(.heavy)
        }
        .font(.system(size: 19, design: .rounded)).foregroundStyle(Brand.text)
        .lineLimit(1).minimumScaleFactor(0.8)
    }
}

/// One nav row: icon tile, title, optional badge. The selected pill slides between rows.
struct SidebarRow: View {
    let title: String
    let icon: String
    let selected: Bool
    var badge: Int = 0
    var dot = false
    let slide: Namespace.ID
    let action: () -> Void
    @Environment(\.platformTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    @State private var hover = false
    @State private var pulse = false
    private var calm: Bool { reduce || still }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.m) {
                Image(systemName: icon).font(.system(size: 13, weight: .medium))
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? theme.accent.opacity(0.22) : Color.white.opacity(hover ? 0.1 : 0.05)))
                Text(title).font(.gmfBody.weight(.medium))
                Spacer()
                if badge > 0 {
                    Text("\(badge)")
                        .font(.gmfCaption.weight(.semibold))
                        .foregroundStyle(Brand.hex(0x120A2A))
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .background(Capsule().fill(Brand.violet))
                        .scaleEffect(pulse ? 1.14 : 1)
                        .shadow(color: Brand.violet.opacity(pulse ? 0.7 : 0), radius: 6)
                }
                if dot {
                    Circle().fill(Brand.coral).frame(width: 8, height: 8).accessibilityLabel("An account needs attention")
                }
            }
            .padding(.horizontal, Space.s).frame(height: Metric.regular + 6)
            .foregroundStyle(selected ? Brand.text : hover ? Brand.hex(0xE0E0E0) : Brand.hex(0xB0B0B0))
            .background { if selected { selectedPill } }
            .offset(y: hover && !selected && !calm ? -1 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(calm ? nil : .easeOut(duration: 0.14), value: hover)
        .onChange(of: badge) { old, new in
            guard new > old, !calm else { return }
            withAnimation(.easeOut(duration: 0.35)) { pulse = true }
            withAnimation(.easeIn(duration: 0.6).delay(0.35)) { pulse = false }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var selectedPill: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(LinearGradient(colors: [theme.accent.opacity(0.2), theme.accent.opacity(0.04)], startPoint: .leading, endPoint: .trailing))
            .overlay(alignment: .leading) {
                Capsule().fill(theme.accent).frame(width: 3).padding(.vertical, 7).padding(.leading, 1)
            }
            .matchedGeometryEffect(id: "navpill", in: slide)
    }
}

/// Small "Today" card above Settings: streak, how many posts wait, and a progress ring.
struct SidebarTodayCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.platformTheme) private var theme
    @State private var hover = false

    var body: some View {
        let waiting = model.waiting.count
        let streak = Self.streak(model.posted.compactMap(\.postedAt))
        let done = model.approved.count + model.posted.count
        if waiting > 0 || streak > 0 {
            Button { model.screen = .swipe } label: {
                HStack(spacing: Space.s) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Image(systemName: "flame.fill").font(.system(size: 11)).foregroundStyle(streak > 0 ? Brand.amber : Brand.muted)
                            Text(streak > 0 ? "\(streak) day streak" : "No streak yet")
                                .font(.gmfCaption).foregroundStyle(Brand.muted).lineLimit(1)
                        }
                        Text(waiting > 0 ? "\(waiting) to swipe" : "All swiped")
                            .font(.gmfCallout.weight(.semibold)).foregroundStyle(Brand.text).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    ProgressRing(done: done, total: done + waiting).frame(width: 28, height: 28)
                }
                .padding(Space.s + 2)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.accent.opacity(hover ? 0.12 : 0.07)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.accent.opacity(0.22)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help("Open To swipe")
            .accessibilityLabel("\(waiting) to swipe, \(streak) day streak")
        }
    }

    /// Consecutive days with a post, counting back from today (or yesterday, so the streak survives until you post).
    static func streak(_ dates: [Date], now: Date = Date(), calendar: Calendar = .current) -> Int {
        let days = Set(dates.map { calendar.startOfDay(for: $0) })
        var day = calendar.startOfDay(for: now)
        if !days.contains(day) { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        var n = 0
        while days.contains(day) { n += 1; day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        return n
    }
}

private struct ProgressRing: View {
    let done: Int
    let total: Int

    var body: some View {
        let f = total > 0 ? Double(done) / Double(total) : 0
        ZStack {
            Circle().stroke(Color.white.opacity(0.1), lineWidth: 3)
            Circle().trim(from: 0, to: f).stroke(Brand.green, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
            Text("\(done)").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(Brand.text)
        }
    }
}

/// Bottom chip: breathing dot when ready, spinner while a run goes, batch progress inline.
struct SidebarAgentChip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    @State private var breathe = false
    @State private var hover = false
    private var calm: Bool { reduce || still }

    var body: some View {
        Button {
            model.settingsPane = .agent
            model.screen = .settings
        } label: {
            HStack(spacing: Space.s) {
                Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(Brand.muted)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.activeAgent?.name ?? "No agent")
                        .font(.gmfCallout.weight(.medium)).foregroundStyle(Brand.text.opacity(0.9)).lineLimit(1)
                    Text(model.batchProgress ?? model.chipDetail)
                        .font(.gmfCaption).foregroundStyle(Brand.muted).lineLimit(1).monospacedDigit()
                }
                Spacer(minLength: 0)
                status
            }
            .padding(.horizontal, Space.m).frame(height: Metric.large + 4)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(hover ? 0.09 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Open agent settings")
        .onAppear {
            guard !calm else { return }
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { breathe = true }
        }
    }

    @ViewBuilder private var status: some View {
        if model.isRunning {
            if calm {
                Circle().fill(Brand.violet).frame(width: 9, height: 9)
            } else {
                ProgressView().controlSize(.mini).frame(width: 12, height: 12)
            }
        } else {
            Circle().fill(color).frame(width: 8, height: 8)
                .shadow(color: color.opacity(readyGlow ? 0.8 : 0), radius: 5)
                .scaleEffect(readyGlow && breathe ? 1.25 : 1)
                .opacity(readyGlow && breathe ? 0.8 : 1)
        }
    }

    private var readyGlow: Bool { model.chipDetail == "ready" && !calm }

    private var color: Color {
        switch model.chipDetail {
        case "ready": return Brand.green
        case "needs sign-in", "check failed": return Brand.amber
        default: return Brand.muted
        }
    }
}
