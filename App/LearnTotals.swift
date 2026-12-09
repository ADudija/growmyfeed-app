import SwiftUI

/// The shown account's totals and a sparkline of its latest posts' views.
struct LearnTotals: View {
    let insights: Insights
    let account: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Eyebrow("\(account), all posts")
            HStack(spacing: Space.l) {
                tile(insights.totalViews, "views")
                tile(insights.totalLikes, "likes")
                tile(insights.totalSaves, "saves")
                if insights.trend.count > 1 {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Sparkline(values: insights.trend).frame(height: 34)
                        Text("views, last \(insights.trend.count) posts").font(.gmfCallout).foregroundStyle(Brand.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).card()
                }
            }
        }
    }

    private func tile(_ n: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(n.formatted()).font(.gmfTitle).monospacedDigit()
            Text(label).font(.gmfCallout).foregroundStyle(Brand.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading).card()
    }
}

struct Sparkline: View {
    let values: [Int]

    var body: some View {
        GeometryReader { geo in
            let top = CGFloat(max(1, values.max() ?? 1))
            let step = geo.size.width / CGFloat(max(1, values.count - 1))
            Path { p in
                for (i, v) in values.enumerated() {
                    let pt = CGPoint(x: CGFloat(i) * step, y: geo.size.height * (1 - CGFloat(v) / top))
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
            }
            .stroke(Brand.green, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Shown when a platform's sign-in cannot read numbers yet.
struct ReconnectNote: View {
    let platforms: [PostPlatform]

    var body: some View {
        if !platforms.isEmpty {
            Text(platforms.map { "Reconnect \($0.label) to see views" }.joined(separator: ". ") + ". Until then, type your numbers below.")
                .font(.gmfCallout).foregroundStyle(Brand.amber)
        }
    }
}
