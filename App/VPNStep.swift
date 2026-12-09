import SwiftUI

/// Onboarding step: results follow your internet location, so a US VPN shows US trends. Export only.
struct VPNStep: View {
    var step = 4
    @State private var region: RegionCheck?
    @State private var checking = false
    @Environment(AppModel.self) private var model

    var body: some View {
        StepLayout(eyebrow: OnboardingView.eyebrow(step), title: "We advise using a US VPN",
                   lede: "Trends follow your internet location. With a US VPN on, you see what is working in the US, where most of your audience scrolls.") {
            VStack(alignment: .leading, spacing: Space.m) {
                status
                Button(checking ? "Checking..." : "Check again") { Task { await check() } }
                    .buttonStyle(.gmf(.secondary)).disabled(checking)
                Text("You can skip this. GrowMyFeed works without it, with trends from where you are.")
                    .font(.gmfCallout).foregroundStyle(Brand.muted)
            }
        } visual: {
            HStack(alignment: .top, spacing: Space.l) {
                feed(title: "Without a VPN", tag: region?.isUS == false ? region?.country ?? "Local" : "Local",
                     lines: ["Local memes", "Shops near you", "Posts in another language"], tone: .warn)
                feed(title: "With a US VPN", tag: "US",
                     lines: ["Your niche's top hooks", "Photo posts that go viral", "Posts in English"], tone: .ok)
            }
            .padding(Space.l)
        }
        .task { await check() }
    }

    private var status: some View {
        HStack(spacing: Space.s) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.gmfBody)
        }
        .card()
    }

    private var text: String {
        guard let r = region else { return checking ? "Checking your region..." : "Could not tell where you are." }
        guard let c = r.country else { return "Could not tell where you are." }
        return r.isUS ? "Your results come from the US." : "Your results come from \(Locale.current.localizedString(forRegionCode: c) ?? c)."
    }

    private var color: Color {
        guard let r = region, r.country != nil else { return Brand.muted }
        return r.isUS ? Brand.green : Brand.amber
    }

    private func feed(title: String, tag: String, lines: [String], tone: Pill.Tone) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack { Text(title).font(.gmfHeadline); Spacer(); Pill(text: tag, tone: tone) }
            ForEach(lines, id: \.self) { l in
                Text(l).font(.gmfCallout).frame(maxWidth: .infinity, alignment: .leading).padding(Space.m)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Brand.soft))
            }
            Text("Example").font(.gmfCaption).foregroundStyle(Brand.muted)
        }
        .frame(maxWidth: .infinity)
    }

    private func check() async {
        checking = true
        let root = model.store.root
        region = await Task.detached { try? TrendSource(storeRoot: root).find("aesthetic", platform: "pinterest", limit: 1).region }.value
        checking = false
    }
}
