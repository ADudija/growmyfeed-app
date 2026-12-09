import SwiftUI

/// "Trending": what is performing now in the user's niche, as cards. Export only; the sidebar opens it.
struct TrendsView: View {
    @Environment(AppModel.self) private var model
    @State private var topic = ""
    @State private var result: TrendResult?
    @State private var loading = false
    /// Beside the Magic chat: smaller header, a list of compact rows instead of big cards.
    var compact = false
    @State private var note: String?
    @State private var showBlueprints = false

    private var defaultTopic: String { String(model.brief.about.split(separator: ".").first ?? "").trimmingCharacters(in: .whitespaces) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                tabs
                if showBlueprints {
                    BlueprintsView(compact: compact)
                } else {
                    trendsBody
                }
            }
            .padding(compact ? Space.l : Space.xxl)
        }
        .onAppear { if topic.isEmpty { topic = defaultTopic } }
        .task { if result == nil, !topic.isEmpty { await load() } }
    }

    private var tabs: some View {
        Picker("", selection: $showBlueprints) {
            Text("Trending").tag(false)
            Text("Blueprints").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 260)
    }


    @ViewBuilder private var trendsBody: some View {
        header
        if let note { Text(note).font(.gmfCallout).foregroundStyle(Brand.muted) }
        if loading, result != nil { VStack(spacing: Space.s) { ForEach(0..<3, id: \.self) { _ in ShimmerRow() } } }
        if let r = result, !loading {
            if !r.region.isUS, let c = r.region.country { VPNBanner(country: Locale.current.localizedString(forRegionCode: c) ?? c) { Task { await load() } } }
            if r.items.isEmpty { Text(r.notes.first ?? "Nothing found.").font(.gmfBody).foregroundStyle(Brand.muted) }
            if compact {
                let top = Double(max(r.items.map(\.engagement).max() ?? 1, 1))
                VStack(spacing: Space.s) {
                    ForEach(Array(r.items.enumerated()), id: \.element.id) { i, item in
                        TrendRow(item: item, rank: i + 1, heat: Double(item.engagement) / top)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                            .animation(.spring(duration: 0.45).delay(Double(min(i, 10)) * 0.04), value: r.items.count)
                    }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: Space.l, alignment: .top)], spacing: Space.l) {
                    ForEach(r.items) { TrendCard(item: $0) }
                }
            }
        } else if loading {
            VStack(spacing: Space.s) { ForEach(0..<6, id: \.self) { _ in ShimmerRow() } }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if compact {
                HStack(spacing: Space.s) {
                    Image(systemName: "flame.fill").font(.system(size: 18, weight: .bold))
                        .foregroundStyle(LinearGradient(colors: [Brand.amber, Brand.coral], startPoint: .top, endPoint: .bottom))
                        .symbolEffect(.pulse, isActive: loading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Going viral now").font(.gmfHeadline)
                        Text(result.map { "\($0.items.count) ideas for \(topic)" } ?? "What's working in your niche")
                            .font(.gmfCaption).foregroundStyle(Brand.muted).lineLimit(1)
                    }
                }
            } else {
                Eyebrow("Ideas", color: Brand.green)
                Text("What is working now").font(.gmfLargeTitle)
            }
            HStack(spacing: Space.s) {
                TextField("Your topic, like skincare routine", text: $topic)
                    .textFieldStyle(.plain).padding(.horizontal, Space.m).frame(height: Metric.regular)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Brand.soft))
                    .onSubmit { Task { await load() } }
                Button("Find ideas") { Task { await load() } }.buttonStyle(.gmf(.primary)).fixedSize().disabled(topic.isEmpty || loading)
            }
            .frame(maxWidth: 520)
        }
    }

    private func load() async {
        loading = true
        let root = model.store.root, q = topic
        if model.accountStore.isSignedIn(.tiktok) { note = await model.research.refreshTikTok(q) } else { note = nil }
        if let igNote = await model.research.refreshInstagram(q) { note = note ?? igNote }
        result = await Task.detached { try? TrendSource(storeRoot: root).find(q, limit: 24) }.value
        loading = false
    }
}

private struct TrendCard: View {
    @Environment(AppModel.self) private var model
    let item: TrendItem

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            thumb
            HStack {
                Pill(text: item.platform.capitalized, tone: .mute)
                Spacer()
                Text(numbers).font(.gmfCaption).foregroundStyle(Brand.muted)
            }
            Text(item.hook.isEmpty ? "No caption" : item.hook).font(.gmfCallout).lineLimit(3)
            Button("Make one like this") {
                model.send(TrendRow.prompt(item))
            }
            .buttonStyle(.gmf(.secondary))
        }
        .card()
    }

    private var thumb: some View {
        Color.clear.aspectRatio(3.0 / 4.0, contentMode: .fit)
            .overlay {
                AsyncImage(url: item.thumbnail.flatMap(URL.init(string:))) { img in
                    img.resizable().aspectRatio(contentMode: .fill)
                } placeholder: { Brand.surface2 }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var numbers: String {
        if let v = item.views { return "\(Self.short(v)) views" }
        if let l = item.likes { return "\(Self.short(l)) likes" }
        return ""
    }

    static func short(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1_000 ? String(format: "%.1fK", Double(n) / 1e3) : "\(n)"
    }
}


/// One trend in the Ideas panel: rank, picture, hook, how hot it is, and one action with clear feedback.
struct TrendRow: View {
    @Environment(AppModel.self) private var model
    let item: TrendItem
    var rank = 0
    var heat = 0.0
    @State private var hovering = false
    @State private var sent = false

    /// The agent can't open Pinterest or TikTok links, so describe the trend instead of sending only the URL.
    static func prompt(_ i: TrendItem) -> String {
        var parts = ["Make a post modelled on this trending \(i.platform.capitalized) post"]
        if !i.hook.isEmpty { parts.append("Its hook: \"\(i.hook)\"") }
        if let v = i.views { parts.append("\(v) views") } else if let l = i.likes { parts.append("\(l) likes") }
        if let s = i.slides { parts.append("\(s) slides") }
        return parts.joined(separator: ". ") + ". You can't open the link, so work from this. Keep what makes it work (hook shape, format, tone), write new words for my brand, find fitting pictures, and say in why that it follows this trend (\(i.url))."
    }

    private var hot: Bool { rank > 0 && rank <= 3 }
    private var tint: Color { hot ? Brand.coral : Brand.violet }

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            ZStack(alignment: .topLeading) {
                AsyncImage(url: item.thumbnail.flatMap(URL.init(string:))) { img in
                    img.resizable().aspectRatio(contentMode: .fill)
                } placeholder: { Brand.surface2 }
                .frame(width: 66, height: 88).clipShape(RoundedRectangle(cornerRadius: 9))
                .scaleEffect(hovering ? 1.04 : 1)
                if rank > 0 {
                    Text("\(rank)").font(.system(size: 11, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(hot ? AnyShapeStyle(LinearGradient(colors: [Brand.amber, Brand.coral], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Color.black.opacity(0.7))))
                        .offset(x: -5, y: -5)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text(item.platform.capitalized).font(.system(size: 10, weight: .bold)).foregroundStyle(tint)
                    if hot { Text("HOT").font(.system(size: 9, weight: .heavy)).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Brand.coral.opacity(0.18))).foregroundStyle(Brand.coral) }
                    if let sl = item.slides { Text("\(sl) slides").font(.system(size: 10)).foregroundStyle(Brand.muted) }
                    Spacer(minLength: 0)
                    Text(numbers).font(.gmfCaption).foregroundStyle(Brand.text.opacity(0.8))
                }
                Text(item.hook.isEmpty ? "No caption" : item.hook).font(.gmfCallout.weight(.medium)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Brand.line)
                        Capsule().fill(LinearGradient(colors: [Brand.violet, hot ? Brand.coral : Brand.sky], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(6, g.size.width * heat))
                    }
                }.frame(height: 4)
                Button { model.send(Self.prompt(item)); withAnimation(.spring(duration: 0.35)) { sent = true } } label: {
                    Label(sent ? "Sent to Magic" : "Make one like this", systemImage: sent ? "checkmark.circle.fill" : "wand.and.stars")
                        .font(.gmfCaption.weight(.semibold)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 9).frame(height: 22)
                        .background(Capsule().fill(sent ? Brand.green.opacity(0.15) : (hovering ? Brand.green : Brand.green.opacity(0.12))))
                        .foregroundStyle(sent ? Brand.green : (hovering ? Brand.onGreen : Brand.green))
                }
                .buttonStyle(.plain)
                .disabled(sent || model.isRunning || !model.canRunAgent)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s + 2)
        .background(RoundedRectangle(cornerRadius: 12).fill(hovering ? Brand.surface2 : Brand.surface1))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(hot ? Brand.coral.opacity(hovering ? 0.5 : 0.25) : Brand.line))
        .shadow(color: hot && hovering ? Brand.coral.opacity(0.25) : .clear, radius: 12)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
    }

    private var numbers: String {
        func short(_ n: Int) -> String { n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1_000 ? "\(n / 1000)K" : "\(n)" }
        if let v = item.views { return "▶ \(short(v))" }
        if let l = item.likes { return "♥ \(short(l))" }
        return ""
    }
}

/// Placeholder row that shimmers while ideas load.
private struct ShimmerRow: View {
    @State private var on = false
    var body: some View {
        HStack(spacing: Space.m) {
            RoundedRectangle(cornerRadius: 9).frame(width: 66, height: 88)
            VStack(alignment: .leading, spacing: 8) {
                Capsule().frame(width: 70, height: 8)
                Capsule().frame(height: 10)
                Capsule().frame(width: 140, height: 10)
                Capsule().frame(width: 110, height: 18)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Brand.surface2)
        .padding(Space.s + 2)
        .background(RoundedRectangle(cornerRadius: 12).fill(Brand.surface1))
        .opacity(on ? 1 : 0.45)
        .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { on = true } }
    }
}

/// Loud, clear note when results are not from the US: posts that go viral in the US are the goal.
private struct VPNBanner: View {
    let country: String
    var retry: () -> Void
    @State private var glow = false
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Image(systemName: "globe.americas.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(Brand.amber)
                Text("Turn on a US VPN").font(.gmfHeadline)
            }
            Text("These ideas are from \(country). Viral US trends show up only through a US VPN.")
                .font(.gmfCallout).foregroundStyle(Brand.text.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            Button { retry() } label: {
                Label("I turned it on, refresh", systemImage: "arrow.clockwise").font(.gmfCaption.weight(.semibold))
                    .padding(.horizontal, 10).frame(height: 24).background(Capsule().fill(Brand.amber)).foregroundStyle(Color.black)
            }.buttonStyle(.plain).fixedSize()
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Brand.amber.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Brand.amber.opacity(glow ? 0.8 : 0.35), lineWidth: 1.5))
        .onAppear { withAnimation(.easeInOut(duration: 1.4).repeatForever()) { glow = true } }
    }
}
