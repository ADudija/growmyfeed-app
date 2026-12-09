import SwiftUI

struct LearnView: View {
    @Environment(AppModel.self) private var model

    private var needNumbers: [Draft] { model.posted.filter { $0.stats == nil } }
    private var recorded: [Draft] { model.posted.filter { $0.stats != nil } }
    private var insights: Insights { Insights.compute(model.scopedDrafts) }

    var body: some View {
        VStack(spacing: 0) {
            PageHead(title: "Results", subtitle: "Views, likes and saves come from TikTok and Instagram. Type them when they can't. GrowMyFeed shows what works, and your agent learns from it.")
            if model.posted.isEmpty {
                EmptyState(title: "Nothing posted yet", text: "Mark a kept post as posted, then add its numbers here.",
                           button: "See ready posts") { model.screen = .library }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xl) {
                        ReconnectNote(platforms: model.statsReconnect)
                        if insights.count > 0 { LearnTotals(insights: insights, account: model.accountStore.activeAccount()?.name ?? "All accounts") }
                        if !needNumbers.isEmpty { needs }
                        InsightsSection(insights: insights)
                        if !recorded.isEmpty { recordedList }
                    }
                    .padding(.horizontal, Space.xxl).padding(.vertical, Space.xl)
                }
            }
        }
        .task { model.refreshStats(onOpen: true) }
    }

    private var needs: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Eyebrow("Needs numbers")
            ForEach(needNumbers) { StatsRow(draft: $0) }
        }
    }

    /// Posts that have numbers: change them any time, e.g. when views keep growing.
    private var recordedList: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Eyebrow("Your numbers")
            ForEach(recorded) { RecordedRow(draft: $0) }
        }
    }
}

/// One post with numbers: a summary line and Edit, which opens the same fields as a new post.
private struct RecordedRow: View {
    let draft: Draft
    @State private var editing = false

    var body: some View {
        if editing {
            StatsRow(draft: draft, onDone: { editing = false })
        } else {
            CardBox {
                HStack(spacing: Space.m) {
                    if !draft.slides.isEmpty { SlideFace(draft: draft, index: 0, radius: 6).frame(width: 34) }
                    Text(draft.title).font(.gmfBody.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if let s = draft.stats {
                        Text("\(s.views) views · \(s.likes) likes · \(s.saves) saves · \(s.shares) shares")
                            .font(.gmfCallout).foregroundStyle(Brand.muted).monospacedDigit()
                        Text(s.typed ? "typed" : "from the platform" + (s.fetchedAt.map { ", " + $0.formatted(.relative(presentation: .named)) } ?? ""))
                            .font(.gmfCaption).foregroundStyle(Brand.muted)
                    }
                    Button("Edit") { editing = true }.buttonStyle(.gmf(.secondary))
                }
            }
        }
    }
}

private struct StatsRow: View {
    @Environment(AppModel.self) private var model
    let draft: Draft
    var onDone: (() -> Void)?
    @State private var views: String
    @State private var likes: String
    @State private var saves: String
    @State private var shares: String

    init(draft: Draft, onDone: (() -> Void)? = nil) {
        self.draft = draft
        self.onDone = onDone
        let st = draft.stats
        _views = State(initialValue: st.map { String($0.views) } ?? "")
        _likes = State(initialValue: st.map { String($0.likes) } ?? "")
        _saves = State(initialValue: st.map { String($0.saves) } ?? "")
        _shares = State(initialValue: st.map { String($0.shares) } ?? "")
    }

    /// A field is fine when empty (counts as 0, except Views) or when it reads as a whole number.
    private func bad(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespaces).isEmpty && Insights.parseCount(text) == nil
    }
    private var anyBad: Bool { [views, likes, saves, shares].contains(where: bad) }
    private var canSave: Bool { Insights.parseCount(views) != nil && !anyBad }

    var body: some View {
        CardBox {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.m) {
                    if !draft.slides.isEmpty { SlideFace(draft: draft, index: 0, radius: 6).frame(width: 34) }
                    Text(draft.title).font(.gmfBody.weight(.semibold)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    field("Views", $views)
                    field("Likes", $likes)
                    field("Saves", $saves)
                    field("Shares", $shares)
                    if onDone != nil { Button("Cancel") { onDone?() }.buttonStyle(.gmf(.plain)) }
                    Button(draft.stats == nil ? "Save" : "Update", action: save).buttonStyle(.gmf(.primary)).disabled(!canSave)
                }
                if anyBad {
                    Text("Use whole numbers like 1200, 1,200 or 12k.").font(.gmfCaption).foregroundStyle(Brand.amber)
                }
            }
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text).textFieldStyle(.plain).font(.gmfCallout).inputField().frame(width: 76)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(bad(text.wrappedValue) ? Brand.amber : .clear))
    }

    private func save() {
        guard let v = Insights.parseCount(views), !anyBad else { return }
        model.setStats(draft, PostStats(views: v, likes: Insights.parseCount(likes) ?? 0, saves: Insights.parseCount(saves) ?? 0,
                                        shares: Insights.parseCount(shares) ?? 0, recorded: draft.stats?.recorded ?? Date(), fetchedAt: nil))
        onDone?()
    }
}

private struct InsightsSection: View {
    let insights: Insights

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Eyebrow("What works")
            if !insights.hasPatterns {
                let more = Insights.minPosts - insights.count
                Text("Add numbers for \(more) more post\(more == 1 ? "" : "s") to see patterns").font(.gmfBody).foregroundStyle(Brand.muted)
            }
            if insights.count > 0 {
                if insights.isEarly && insights.hasPatterns {
                    Text("Early signal, based on \(insights.count) posts").font(.gmfCallout).foregroundStyle(Brand.amber)
                }
                top
                averages
                if insights.hasPatterns {
                    barCard("Day of the week", insights.byWeekday)
                    barCard("Time of day", insights.byTime)
                    barCard("Slides per post", insights.bySlides)
                    barCard("Hook style", insights.byHook)
                    if insights.byHour.count > 1 { barCard("Hour of the day", insights.byHour) }
                }
            }
        }
    }

    private var top: some View {
        CardBox {
            VStack(alignment: .leading, spacing: Space.m) {
                Eyebrow("Top posts by views")
                ForEach(insights.top) { d in
                    HStack(spacing: Space.m) {
                        if !d.slides.isEmpty { SlideFace(draft: d, index: 0, radius: 6).frame(width: 34) }
                        Text(d.title).font(.gmfBody).lineLimit(1)
                        Spacer()
                        Text("\(d.stats?.views ?? 0) views").font(.gmfCallout).monospacedDigit()
                        Text("\(d.stats?.saves ?? 0) saves").font(.gmfCallout).foregroundStyle(Brand.muted).monospacedDigit()
                    }
                }
            }
        }
    }

    private var averages: some View {
        HStack(spacing: Space.l) {
            tile("\(insights.averageViews)", "average views")
            tile("\(String(format: "%.1f", insights.saveRate * 100))%", "save rate (saves / views)")
        }
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(value).font(.gmfTitle).monospacedDigit()
            Text(label).font(.gmfCallout).foregroundStyle(Brand.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func barCard(_ title: String, _ groups: [Insights.Group]) -> some View {
        let most = max(1, groups.map(\.averageViews).max() ?? 1)
        return CardBox {
            VStack(alignment: .leading, spacing: Space.m) {
                Eyebrow("\(title), average views")
                ForEach(groups, id: \.label) { g in
                    HStack(spacing: Space.m) {
                        Text(g.label).font(.gmfCallout).frame(width: 130, alignment: .leading)
                        GeometryReader { geo in
                            RoundedRectangle(cornerRadius: 4).fill(Brand.green)
                                .frame(width: max(4, geo.size.width * CGFloat(g.averageViews) / CGFloat(most)))
                        }
                        .frame(height: 10)
                        Text("\(g.averageViews)").font(.gmfCallout).monospacedDigit().frame(width: 60, alignment: .trailing)
                        Text("\(g.posts) post\(g.posts == 1 ? "" : "s")").font(.gmfCaption).foregroundStyle(Brand.muted).frame(width: 64, alignment: .trailing)
                    }
                }
            }
        }
    }
}
