import SwiftUI

struct SwipeView: View {
    @Environment(AppModel.self) private var model
    @State private var offset: CGFloat = 0
    @State private var flying = false
    @State private var caption = ""
    @State private var captionFor: String?
    @FocusState private var stageFocused: Bool
    @FocusState private var captionFocused: Bool

    @AppStorage("swipeInspectorOpen") private var inspectorOpen = true
    @State private var swiped = 0
    @State private var scheduling = false

    private var current: Draft? { model.queue.first }

    var body: some View {
        VStack(spacing: 0) {
            PageHead(title: "To swipe", subtitle: subtitle) {
                if current != nil {
                    IconButton(symbol: "sidebar.right", tip: inspectorOpen ? "Hide caption panel" : "Show caption panel", active: inspectorOpen) {
                        withAnimation(.easeOut(duration: 0.2)) { inspectorOpen.toggle() }
                    }
                }
            }
            if let draft = current {
                progress
                HStack(spacing: 0) {
                    stage(draft)
                    if inspectorOpen {
                        Rectangle().fill(Brand.line).frame(width: 1)
                        inspector(draft).frame(width: 300).transition(.move(edge: .trailing))
                    }
                }
            } else if model.scopedDrafts.isEmpty {
                EmptyState(title: "Nothing to swipe yet", text: "No posts yet. Ask your agent for some in Magic.", button: "Go to Magic") {
                    model.screen = .ask
                }
            } else {
                EmptyState(title: "All swiped", text: model.approved.count == 1 ? "1 post is in Ready." : "\(model.approved.count) posts are in Ready.", button: "See ready posts", tint: Brand.violet) {
                    model.screen = .library
                }
            }
        }
        .onChange(of: model.undoTick) { swiped = max(0, swiped - 1) }
        .onAppear { stageFocused = true; syncCaption() }
        .onChange(of: current?.id) { syncCaption() }
        .onChange(of: captionFocused) { if !captionFocused { commitCaption() } }
    }

    /// Thin gradient bar: how far through today's pile you are.
    private var progress: some View {
        let total = Double(swiped + model.waiting.count), done = Double(swiped)
        return GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Brand.line)
                Capsule().fill(LinearGradient(colors: [Brand.green, Brand.violet], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(8, g.size.width * (total > 0 ? (done + 0.5) / total : 0)))
                    .shadow(color: Brand.green.opacity(0.5), radius: 6)
            }
        }
        .frame(height: 4).padding(.horizontal, Space.xxl).padding(.bottom, Space.s)
        .animation(.spring(duration: 0.5), value: swiped)
    }

    private var subtitle: String {
        guard current != nil else { return "Nothing to swipe" }
        return "\(swiped + 1) of \(swiped + model.waiting.count)"
    }

    // MARK: Stage

    private func stage(_ draft: Draft) -> some View {
        VStack(spacing: 14) {
            HStack {
                Text(draft.title).font(.gmfHeadline).lineLimit(1)
                Spacer()
                Pill(text: "to swipe", tone: .wait)
            }
            GeometryReader { geo in
              let layout = DeckLayout.best(in: geo.size, count: draft.slides.count, maxWidth: 420)
              let slideW = layout.width
              ZStack {
                if let third = model.queue.dropFirst(2).first {
                    card(third, slideW: slideW, cols: layout.cols).scaleEffect(0.92).offset(y: 28).opacity(0.25).allowsHitTesting(false)
                }
                if let next = model.queue.dropFirst().first {
                    card(next, slideW: slideW, cols: layout.cols).scaleEffect(0.96).offset(y: 14).opacity(0.5).allowsHitTesting(false)
                }
                card(draft, slideW: slideW, cols: layout.cols)
                    .offset(x: offset)
                    .rotationEffect(.degrees(Double(offset) / 40))
                    .shadow(color: (offset >= 0 ? Brand.green : Brand.coral).opacity(min(0.6, abs(offset) / 250)), radius: 30)
                    .opacity(1 - min(0.6, abs(offset) / 1400))
                    .overlay(alignment: .topTrailing) { stamp("KEEP", Brand.green, show: offset > 30).padding(18) }
                    .overlay(alignment: .topLeading) { stamp("SKIP", Brand.coral, show: offset < -30).padding(18) }
                    .gesture(
                        DragGesture(minimumDistance: 12)
                            .onChanged { if !flying { offset = $0.translation.width } }
                            .onEnded { v in
                                if v.translation.width > 140 { decide(draft, keep: true) }
                                else if v.translation.width < -140 { decide(draft, keep: false) }
                                else { withAnimation(.spring) { offset = 0 } }
                            }
                    )
                    .id(draft.id)
              }
              .frame(width: geo.size.width, height: geo.size.height)
            }
            .clipped()
            .frame(maxHeight: .infinity)
            controls(draft)
        }
        .padding(.horizontal, Space.xl).padding(.vertical, Space.xl)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                Brand.soft
                RadialGradient(colors: [Brand.violet.opacity(0.16), .clear], center: .top, startRadius: 0, endRadius: 520)
                RadialGradient(colors: [Brand.coral.opacity(0.10), .clear], center: .bottomLeading, startRadius: 0, endRadius: 460)
                RadialGradient(colors: [(offset >= 0 ? Brand.green : Brand.coral).opacity(min(0.35, abs(offset) / 500)), .clear],
                               center: offset >= 0 ? .trailing : .leading, startRadius: 0, endRadius: 600)
            }
        }
        .focusable()
        .focused($stageFocused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { if let d = current { decide(d, keep: false) }; return .handled }
        .onKeyPress(.rightArrow) { if let d = current { decide(d, keep: true) }; return .handled }
        .onKeyPress("e") { if let d = current { commitCaption(); model.openEditor(d) }; return .handled }
    }

    private func card(_ draft: Draft, slideW: CGFloat, cols: Int) -> some View {
        SlideGrid(draft: draft, columns: cols, spacing: DeckLayout.gap)
            .frame(width: slideW * CGFloat(cols) + DeckLayout.gap * CGFloat(cols - 1))
            .padding(DeckLayout.pad)
            .background(RoundedRectangle(cornerRadius: 16).fill(Brand.win))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line))
            .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
    }

    private func stamp(_ text: String, _ color: Color, show: Bool) -> some View {
        Text(text).font(.gmfTitle)
            .foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(color, lineWidth: 3))
            .opacity(show ? 1 : 0)
    }

    private func controls(_ draft: Draft) -> some View {
        VStack(spacing: Space.m) {
            HStack(alignment: .top, spacing: Space.xl) {
                circle("xmark", "Skip", fill: Brand.win, fg: Brand.text) { decide(draft, keep: false) }
                VStack(spacing: Space.xs) {
                    Spacer().frame(height: Space.s)
                    Button { commitCaption(); model.openEditor(draft) } label: { Label("Edit", systemImage: "pencil") }
                        .buttonStyle(.gmf(.secondary))
                    Button { scheduling = true } label: { Label("Schedule…", systemImage: "calendar.badge.clock") }
                        .buttonStyle(.gmf(.plain))
                        .sheet(isPresented: $scheduling) { ScheduleSheet(draft: draft) { scheduling = false } }
                }
                circle("checkmark", "Keep", fill: Brand.green, fg: Brand.onGreen) { decide(draft, keep: true) }
            }
            HStack(spacing: Space.xl) {
                KeyHint(key: "←", label: "Skip")
                KeyHint(key: "E", label: "Edit")
                KeyHint(key: "→", label: "Keep")
            }
        }
    }

    private func circle(_ symbol: String, _ label: String, fill: Color, fg: Color, action: @escaping () -> Void) -> some View {
        VStack(spacing: Space.s) {
            Button(action: action) {
                Image(systemName: symbol).font(.system(size: 20, weight: .bold))
                    .foregroundStyle(fg)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(fill))
                    .overlay(Circle().stroke(Brand.line))
                    .hoverFill(radius: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).accessibilityLabel(label)
            Text(label).font(.gmfCallout.weight(.medium)).foregroundStyle(Brand.muted)
        }
    }

    // MARK: Inspector

    private func inspector(_ draft: Draft) -> some View {
        let style = draft.slides.first?.style ?? .outline
        let platforms = draft.platforms ?? model.brief.platforms
        return ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                if let why = draft.why, !why.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Why this post").font(.gmfCallout.weight(.semibold))
                        Text(why).font(.gmfCallout).foregroundStyle(Brand.muted)
                    }
                    .padding(.vertical, 6).padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Brand.violet.opacity(0.08))
                    .overlay(alignment: .leading) { Rectangle().fill(Brand.violet).frame(width: 3) }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                field("Caption") {
                    TextEditor(text: $caption)
                        .editorField(height: 140)
                        .focused($captionFocused)
                }
                field("Text style") {
                    Seg(options: SlideStyle.allCases, selection: Binding(get: { style }, set: { model.setStyle(draft, $0) })) { $0.label }
                }
                field("For") {
                    HStack(spacing: Space.s) {
                        ForEach(["Instagram", "TikTok"], id: \.self) { p in
                            ChipToggle(title: p, on: Binding(
                                get: { platforms.contains(p) },
                                set: { on in model.setPlatforms(draft, on ? platforms + [p] : platforms.filter { $0 != p }) }))
                        }
                    }
                }
                Text("Your agent can see what you skip.").font(.gmfCallout).foregroundStyle(Brand.muted)
            }
            .padding(Space.l)
        }
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(label).font(.gmfCallout.weight(.semibold))
            content()
        }
    }

    // MARK: Actions

    private func syncCaption() {
        guard let d = current, captionFor != d.id else { return }
        captionFor = d.id
        caption = d.caption
        stageFocused = true
    }

    private func commitCaption() {
        if let d = current, captionFor == d.id { model.setCaption(d, caption) }
    }

    private func decide(_ draft: Draft, keep: Bool) {
        guard !flying else { return }
        commitCaption()
        flying = true
        withAnimation(.easeIn(duration: 0.28)) { offset = keep ? 1200 : -1200 }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            if keep { model.approve(draft) } else { model.skip(draft) }
            swiped += 1
            offset = 0
            flying = false
            stageFocused = true
        }
    }
}

/// "Kept / Skipped ... Undo" for a few seconds after a decision. ⌘Z does the same.
struct UndoToast: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let u = model.undo {
            HStack(spacing: Space.m) {
                Text(u.message).font(.gmfCallout).lineLimit(1)
                Button("Undo") { withAnimation { model.undoLast() } }
                    .buttonStyle(.gmf(.secondary)).keyboardShortcut("z", modifiers: .command)
            }
            .padding(.leading, Space.l).padding(.trailing, Space.s).padding(.vertical, Space.s)
            .background(Capsule().fill(Brand.paper))
            .overlay(Capsule().stroke(Brand.line))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(u.id)
        }
    }
}
