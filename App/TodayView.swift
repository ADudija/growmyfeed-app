import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @State private var ask = ""
    @State private var count = 1
    @State private var shown = 0
    @State private var drift = false
    @State private var fanned = false

    private var agentName: String { model.activeAgent?.name ?? "your agent" }

    var body: some View {
        VStack(spacing: 0) {
            PageHead(title: greeting, subtitle: Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    setupNotices
                    hero.rise(shown > 0)
                    askCard.rise(shown > 1)
                    HStack(alignment: .top, spacing: Space.l) {
                        weekCard.frame(maxWidth: .infinity)
                        statTiles.frame(width: 360)
                    }
                    .rise(shown > 2)
                    ready.rise(shown > 3)
                }
                .padding(.horizontal, Space.xxl).padding(.vertical, Space.xl)
            }
        }
        .task {
            for i in 1...4 {
                try? await Task.sleep(for: .milliseconds(90))
                withAnimation(.spring(response: 0.55, dampingFraction: 0.8)) { shown = i }
            }
            withAnimation(.easeInOut(duration: 6).repeatForever(autoreverses: true)) { drift = true }
        }
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening"
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? part : "\(part), \(first)"
    }

    // MARK: Setup notices

    /// No agent that works yet, and none connected from its own app.
    private var noAgent: Bool {
        model.readyAgents.isEmpty
            && !model.runnableAgents.contains { [.checking, .unchecked].contains(model.agentState($0)) }
            && !Agent.allCases.contains { $0.canRunHeadless && model.isConnectedToOwn($0) }
    }

    @ViewBuilder private var setupNotices: some View {
        if noAgent {
            notice("sparkles", "Pick your agent", "GrowMyFeed has no AI of its own. Pick an agent and sign in. It writes your posts for you.", "Pick an agent") {
                model.settingsPane = .agent
                model.screen = .settings
            }
        }
        if model.brief.about.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notice("text.alignleft", "Tell GrowMyFeed about your business", "Your agent reads this before every post. Without it, posts come out generic.", "Write two lines") {
                model.settingsPane = .feed
                model.screen = .settings
            }
        }
    }

    private func notice(_ icon: String, _ title: String, _ text: String, _ button: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: Space.m) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Brand.amber)
                .frame(width: 34, height: 34).background(RoundedRectangle(cornerRadius: 9).fill(Brand.amber.opacity(0.14)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.gmfBody.weight(.semibold))
                Text(text).font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.m)
            Button(button, action: action).buttonStyle(.gmf(.primary))
        }
        .padding(Space.m)
        .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(Brand.amber.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(Brand.amber.opacity(0.4)))
    }

    // MARK: Hero

    @ViewBuilder private var hero: some View {
        let n = model.waiting.count
        if let next = model.queue.first {
            HStack(spacing: Space.xl) {
                VStack(alignment: .leading, spacing: Space.m) {
                    HStack(spacing: 6) {
                        Circle().fill(Brand.violet).frame(width: 6, height: 6).opacity(drift ? 1 : 0.3)
                        Eyebrow("Waiting for you", color: Brand.violet)
                    }
                    (Text("\(n) ").foregroundColor(Brand.green) + Text("post\(n == 1 ? "" : "s") to swipe"))
                        .font(.system(size: 40, weight: .heavy, design: .rounded))
                    Text("Next up: \(next.title). About \(max(1, n / 2)) minute\(n > 3 ? "s" : ""). Right keeps, left skips.")
                        .font(.gmfBody).foregroundStyle(Brand.hex(0xA3A3A3)).lineLimit(2)
                    Button("Start swiping (\(n))") { model.screen = .swipe }
                        .buttonStyle(.gmf(.primary, large: true)).padding(.top, Space.xs)
                }
                Spacer(minLength: Space.l)
                let count = min(3, next.slides.count)
                ZStack {
                    ForEach((0..<count).reversed(), id: \.self) { i in
                        let k = CGFloat(i) - CGFloat(count - 1) / 2
                        SlideFace(draft: next, index: i, radius: 12).frame(width: 120)
                            .shadow(color: .black.opacity(0.45), radius: 14, y: 8)
                            .rotationEffect(.degrees(Double(k) * (fanned ? 12 : 6)), anchor: .bottom)
                            .offset(x: k * (fanned ? 78 : 46), y: abs(k) * (fanned ? 14 : 6))
                    }
                }
                .frame(width: 330, height: 230)
                .onHover { h in withAnimation(.spring(response: 0.45, dampingFraction: 0.65)) { fanned = h } }
                .onTapGesture { model.screen = .swipe }
            }
            .padding(Space.xl)
            .background(heroGround)
            .clipShape(RoundedRectangle(cornerRadius: Metric.cardRadius + 4))
            .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius + 4).stroke(Brand.line))
        } else {
            VStack(spacing: Space.m) {
                BrandMark(size: 48, slides: Brand.text, leaf: Brand.green)
                Text("Nothing to swipe yet").font(.gmfTitle)
                Text("Ask \(agentName) in Magic. New posts show up here.").font(.gmfBody).foregroundStyle(Brand.muted)
                Button("Open Magic") { model.screen = .ask }.buttonStyle(.gmf(.primary, large: true))
            }
            .frame(maxWidth: .infinity)
            .padding(Space.xl)
            .background(heroGround)
            .clipShape(RoundedRectangle(cornerRadius: Metric.cardRadius + 4))
            .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius + 4).stroke(Brand.line))
        }
    }

    private var heroGround: some View {
        ZStack {
            Brand.hex(0x0F0F0F)
            RadialGradient(colors: [Brand.green.opacity(0.26), .clear], center: drift ? UnitPoint(x: 0.85, y: 0) : UnitPoint(x: 1, y: 0.2), startRadius: 0, endRadius: 460)
            RadialGradient(colors: [Brand.violet.opacity(0.18), .clear], center: drift ? UnitPoint(x: 0.1, y: 1) : .bottomLeading, startRadius: 0, endRadius: 360)
            RadialGradient(colors: [Brand.sky.opacity(0.08), .clear], center: .center, startRadius: 0, endRadius: 300)
        }
    }

    // MARK: Ask

    private var askCard: some View {
        HStack(spacing: Space.m) {
            AnimatedMark(size: 16)
                .frame(width: 30, height: 30).background(Circle().fill(Brand.surface2))
                .overlay(Circle().stroke(model.askAgent.color.opacity(0.35)))
            TextField("Magic: make 3 posts about…", text: $ask).textFieldStyle(.plain).font(.gmfBody)
                .onSubmit(send)
            CountChips(count: $count, label: "")
            ChipButton(title: "3 ideas from my best post") { ask = "Give me 3 ideas based on my best post" }
            Button("Send to \(agentName)", action: send)
                .buttonStyle(.gmf(.primary))
                .disabled(ask.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, Space.m).frame(height: 60)
        .background(RoundedRectangle(cornerRadius: 16).fill(Brand.paper))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(LinearGradient(colors: [model.askAgent.color.opacity(0.45), Brand.line, Brand.line], startPoint: .leading, endPoint: .trailing)))
        .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
    }

    private func send() {
        guard !ask.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.askPrompt = ask
        model.screen = .ask
        if model.canRunAgent { model.runAgent(ask, count: count); count = 1 }
    }

    // MARK: Week and stats

    private var weekCard: some View {
        let days = weekDays()
        return CardBox {
            VStack(alignment: .leading, spacing: Space.m) {
                Eyebrow("This week")
                let top = max(1, days.map(\.count).max() ?? 1)
                HStack(alignment: .bottom, spacing: Space.s) {
                    ForEach(days, id: \.date) { day in
                        VStack(spacing: Space.s) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 8).fill(Brand.soft).frame(height: 84)
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(LinearGradient(colors: [Brand.green, Brand.green.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                                    .frame(height: shown > 2 && day.count > 0 ? max(22, 84 * CGFloat(day.count) / CGFloat(top)) : 0)
                                    .overlay(alignment: .top) { if day.count > 0 { Text("\(day.count)").font(.gmfCallout.weight(.bold)).foregroundStyle(Brand.onGreen).padding(.top, 4) } }
                                    .animation(.spring(response: 0.6, dampingFraction: 0.75).delay(0.15), value: shown)
                            }
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(day.isToday ? Brand.violet : .clear, lineWidth: 2))
                            Text(day.label).font(.gmfCaption).foregroundStyle(day.isToday ? Brand.text : Brand.muted)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                Text("Posts you kept each day").font(.gmfCallout).foregroundStyle(Brand.muted)
            }
        }
    }

    private var statTiles: some View {
        HStack(spacing: Space.s) {
            tile(weekDays().reduce(0) { $0 + $1.count }, "kept this week", "checkmark.seal.fill", Brand.green)
            tile(model.waiting.count, "to swipe", "hand.draw.fill", Brand.violet)
            tile(model.scopedDrafts.count, "made so far", "sparkles", Brand.sky)
        }
    }

    private func tile(_ n: Int, _ label: String, _ icon: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 26, height: 26).background(RoundedRectangle(cornerRadius: 7).fill(tint.opacity(0.15)))
            Spacer(minLength: 0)
            Text("\(shown > 2 ? n : 0)").font(.system(size: 30, weight: .heavy, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText())
            Text(label).font(.gmfCallout).foregroundStyle(Brand.muted)
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(
            LinearGradient(colors: [tint.opacity(0.10), Brand.paper], startPoint: .topLeading, endPoint: .bottomTrailing)))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(Brand.line))
    }

    // MARK: Ready

    private var ready: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack {
                Eyebrow("Ready to post")
                Spacer()
                if !model.approved.isEmpty { Button("See ready posts") { model.screen = .library }.buttonStyle(.gmf(.plain)) }
            }
            if model.approved.isEmpty {
                Text("Posts you keep land here, ready to post.").foregroundStyle(Brand.muted).font(.gmfCallout)
            } else {
                PostGrid(items: Array(model.approved.prefix(4)))
            }
        }
    }

    private struct Day { let date: Date; let label: String; let count: Int; let isToday: Bool }

    /// Approved (or posted) drafts per day, Monday to Sunday of this week.
    private func weekDays() -> [Day] {
        var cal = Calendar.current
        cal.firstWeekday = 2
        guard let start = cal.dateInterval(of: .weekOfYear, for: Date())?.start else { return [] }
        let kept = model.scopedDrafts.filter { $0.status == .approved || $0.status == .posted }
        return (0..<7).compactMap { i in
            guard let date = cal.date(byAdding: .day, value: i, to: start) else { return nil }
            let n = kept.filter { ($0.approvedAt ?? $0.decided).map { cal.isDate($0, inSameDayAs: date) } ?? false }.count
            let label = date.formatted(.dateTime.weekday(.abbreviated))
            return Day(date: date, label: label, count: n, isToday: cal.isDateInToday(date))
        }
    }
}


private extension View {
    func rise(_ on: Bool) -> some View {
        opacity(on ? 1 : 0).offset(y: on ? 0 : 16)
    }
}
