import SwiftUI

/// Ask: feels like sitting inside the agent's session. A transcript on top
/// (your message, the agent's live tool calls, drafts as they land) and a
/// composer pinned to the bottom.
struct EditTarget: Identifiable { let id: String }

struct AskView: View {
    @State private var farFromBottom = false
    @FocusState private var composerFocused: Bool
    @Environment(AppModel.self) private var model
    @State private var copied = false
    @State private var glow = false
    @State private var captions: [String: String] = [:]
    @State private var confirmDelete: Draft?
    @State private var confirmStop = false
    /// The draft open in the editor panel; editing stays inside Magic.
    @State private var editing: EditTarget?
    @State private var confirmApproveAll = false
    @State private var showChats = false

    private var agent: Agent { model.askAgent }
    private var pickerAgents: [Agent] { model.runnableAgents.isEmpty ? [.claudeCode] : model.runnableAgents }
    private var running: Bool { if case .running = model.runState { true } else { false } }

    var body: some View {
        HStack(spacing: 0) {
            chat
            if model.showIdeas {
                Rectangle().fill(Brand.line).frame(width: 1)
                TrendsView(compact: true).frame(width: 330).transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private var chat: some View {
        @Bindable var m = model
        return VStack(spacing: 0) {
            sessionBar
            Divider().overlay(Brand.line)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.l) {
                        if !model.canRunAgent && !model.askPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { copyCard }
                        if model.runPrompt.isEmpty && model.runLog.isEmpty { welcome }
                        else { transcript }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .frame(maxWidth: 820).frame(maxWidth: .infinity)
                    .padding(.horizontal, Space.xxl).padding(.vertical, Space.xl)
                }
                .scrollIndicators(.automatic)
                // Open at the latest message, like any chat (content may lay out a beat later, so scroll again after it).
                .defaultScrollAnchor(.bottom)
                .onAppear {
                    proxy.scrollTo("bottom", anchor: .bottom)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onScrollGeometryChange(for: Bool.self) { g in
                    g.contentSize.height - (g.contentOffset.y + g.containerSize.height) > 240
                } action: { _, far in withAnimation(.spring(duration: 0.3)) { farFromBottom = far } }
                .overlay(alignment: .bottom) {
                    if farFromBottom {
                        Button { withAnimation(.spring(duration: 0.5)) { proxy.scrollTo("bottom", anchor: .bottom) } } label: {
                            Label(model.isRunning ? "Latest" : "Back to bottom", systemImage: "arrow.down")
                                .font(.gmfCallout.weight(.semibold)).lineLimit(1).fixedSize()
                                .padding(.horizontal, 14).frame(height: 32)
                                .background(Capsule().fill(.ultraThinMaterial))
                                .overlay(Capsule().strokeBorder(Brand.line))
                                .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                        }
                        .buttonStyle(.plain).padding(.bottom, Space.m)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .help("Jump to the newest message")
                    }
                }
                .onChange(of: model.runLog.count) { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom") } }
                .onChange(of: model.runDrafts.count) { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom") } }
            }
            composer(prompt: $m.askPrompt)
        }
        .background(Brand.win)
        .sheet(item: $editing) { t in EditSheet(draftID: t.id) { editing = nil } }
        .confirmationDialog("Stop \(agent.label)?", isPresented: $confirmStop) {
            Button("Stop", role: .destructive) { model.cancelRun() }
            Button("Keep going", role: .cancel) {}
        } message: { Text("It has been working for a while. Posts already made are kept.") }
        .confirmationDialog("Keep \(approveTargets.count) post\(approveTargets.count == 1 ? "" : "s")?", isPresented: $confirmApproveAll) {
            Button("Keep all") { approveAll() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Each one moves to Ready, and its pictures go to your Approved folder.") }
        .confirmationDialog("Delete “\(confirmDelete?.title ?? "")”?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Move to Trash", role: .destructive) { if let d = confirmDelete { withAnimation { model.delete(d) } }; confirmDelete = nil }
        } message: { Text("Moves it to the Trash. It won't come back into GrowMyFeed.") }
    }

    // MARK: Session bar

    private var sessionBar: some View {
        HStack(spacing: Space.m) {
            AgentAvatar(agent: agent, size: 30, pulsing: running)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name).font(.gmfHeadline)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    HStack(spacing: 6) {
                        Circle().fill(statusColor).frame(width: 6, height: 6)
                        Text(statusText(ctx.date)).font(.gmfCaption).foregroundStyle(Brand.muted)
                    }
                }
            }
            Spacer()
            if !model.showIdeas {
            Label("GrowMyFeed tools only", systemImage: "lock.shield")
                .font(.gmfCaption).foregroundStyle(Brand.muted)
                .padding(.horizontal, Space.m).frame(height: 26)
                .background(Capsule().fill(Brand.soft))
                .overlay(Capsule().stroke(Brand.line))
            }
            Button { withAnimation(.easeOut(duration: 0.2)) { model.showIdeas.toggle() } } label: {
                Label("Ideas", systemImage: "flame").lineLimit(1).fixedSize()
            }
            .buttonStyle(.gmf(model.showIdeas ? .primary : .secondary)).help("Ideas: what's working in your niche")
            Button { showChats.toggle() } label: {
                HStack(spacing: 6) {
                    Label("Chats", systemImage: "bubble.left.and.bubble.right").lineLimit(1).fixedSize()
                    if running { Circle().fill(Brand.green).frame(width: 6, height: 6) }
                }
            }
            .buttonStyle(.gmf(.secondary)).help("Your chats")
            .popover(isPresented: $showChats, arrowEdge: .bottom) { ChatsList { showChats = false } }
            if running {
                Button("Stop") { requestStop() }.buttonStyle(.gmf(.secondary))
            } else if !model.runPrompt.isEmpty {
                Button { withAnimation(.easeOut(duration: 0.2)) { model.newConversation() } } label: {
                    Label("New", systemImage: "square.and.pencil").lineLimit(1).fixedSize()
                }
                .buttonStyle(.gmf(.secondary)).keyboardShortcut("n", modifiers: [.command, .shift])
                .help("Start a new conversation (⇧⌘N)")
            }
        }
        .padding(.horizontal, Space.xxl).padding(.vertical, Space.m)
        .background(Brand.paper)
    }

    private var statusColor: Color {
        switch model.runState {
        case .idle: Brand.muted
        case .running: Brand.green
        case .finished(let ok): model.runCancelled ? Brand.amber : ok ? Brand.green : Brand.coral
        }
    }

    private func statusText(_ now: Date) -> String {
        switch model.runState {
        case .idle: return "ready · runs on this Mac"
        case .running(let since):
            let s = Int(now.timeIntervalSince(since))
            return "working · \(s / 60):\(String(format: "%02d", s % 60))"
        case .finished(let ok): return model.runCancelled ? "stopped by you" : ok ? "finished" : "ran into a problem"
        }
    }

    // MARK: Welcome

    private var welcome: some View {
        VStack(spacing: Space.l) {
            AgentAvatar(agent: agent, size: 56, pulsing: false).padding(.top, Space.huge)
                .background(Circle().fill(agent.color.opacity(0.25)).frame(width: 220, height: 220).blur(radius: 60).scaleEffect(glow ? 1.15 : 0.9))
                .onAppear { withAnimation(.easeInOut(duration: 3).repeatForever(autoreverses: true)) { glow = true } }
            Text("What should \(agent.label) make?").font(.gmfTitle)
            Text("It knows your feed, picks pictures and builds the slideshows. New posts show up here and in Posts.")
                .font(.gmfCallout).foregroundStyle(Brand.muted).multilineTextAlignment(.center).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true)
            startBlock
            if !model.waiting.isEmpty {
                VStack(alignment: .leading, spacing: Space.m) {
                    HStack {
                        Eyebrow("Waiting for you · \(model.waiting.count)")
                        Spacer()
                        Button("Swipe through all") { model.screen = .swipe }.buttonStyle(.gmf(.plain))
                    }
                    ForEach(model.waiting.prefix(6)) { draftCard($0) }
                }
                .padding(.top, Space.xl)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Starters

    private var tint: Color { model.feedAccount?.platform.tint ?? Brand.green }

    private var handleText: String? {
        model.feedAccount.map { a in a.handle.map { $0.hasPrefix("@") ? $0 : "@" + $0 } ?? a.name }
    }

    private var starters: [Starter] {
        let lib = BlueprintLibrary(storeRoot: model.store.root)
        let niche = MagicStarters.niche(in: model.brief.about, from: lib.niches)
        let best = Insights.compute(model.scopedDrafts).top.first { ($0.stats?.views ?? 0) > 0 }?.title
        return MagicStarters.make(bestTitle: best, trendTopic: model.trendTopic,
                                  canSeeTrends: model.accountStore.isSignedIn(.tiktok),
                                  blueprints: lib.list(niche: niche))
    }

    /// The big button, then the cards. Nothing to type.
    private var startBlock: some View {
        VStack(spacing: Space.l) {
            MagicBigButton(handle: handleText, count: model.askCount, tint: tint, enabled: model.canRunAgent && !running) {
                makeNow("Make posts for my feed. Read my feed first, check what worked for me, and pick fresh angles.")
            }
            if model.canRunAgent {
                CountChips(count: Bindable(model).askCount)
            } else {
                VStack(spacing: Space.s) {
                    Text("Connect an agent first. It is the one that writes your posts.")
                        .font(.gmfCallout).foregroundStyle(Brand.muted).multilineTextAlignment(.center)
                    Button("Connect an agent") { model.settingsPane = .agent; model.screen = .settings }.buttonStyle(.gmf(.primary))
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: Space.m, alignment: .top)], spacing: Space.m) {
                ForEach(Array(starters.enumerated()), id: \.element.id) { i, st in
                    StarterCard(starter: st, tint: tint, index: i, enabled: model.canRunAgent && !running,
                                send: { makeNow(st.prompt) }, edit: { editFirst(st.prompt) })
                }
            }
            .padding(.top, Space.s)
        }
        .padding(.top, Space.s)
        .onAppear { if model.askCount == 1 { model.askCount = 3 } }
    }

    private func makeNow(_ text: String) {
        model.send(text, count: model.askCount)
        model.askCount = 1
    }

    private func editFirst(_ text: String) {
        model.askPrompt = text
        composerFocused = true
    }

    // MARK: Transcript

    private func userBubble(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 120)
            Text(text).font(.gmfBody).textSelection(.enabled)
                .padding(.horizontal, Space.l).padding(.vertical, Space.m)
                .background(RoundedRectangle(cornerRadius: 16).fill(Brand.surface2))
        }
    }

    /// An earlier turn: the message, a one-line summary of the work, and its drafts (still fully manageable).
    private func pastTurn(_ t: PastTurn) -> some View {
        let made = model.drafts(of: t)
        let tools = t.log.filter { !$0.text.hasPrefix("Started ") }.count
        return VStack(alignment: .leading, spacing: Space.l) {
            userBubble(t.prompt)
            HStack(alignment: .top, spacing: Space.m) {
                AgentAvatar(agent: agent, size: 26, pulsing: false)
                VStack(alignment: .leading, spacing: Space.s) {
                    HStack(spacing: Space.s) {
                        Image(systemName: t.cancelled ? "stop.circle" : t.ok ? "checkmark.circle" : "exclamationmark.circle")
                            .foregroundStyle(t.cancelled ? Brand.amber : t.ok ? Brand.green : Brand.coral)
                        Text("\(t.cancelled ? "Stopped" : t.ok ? "Done" : "Ran into a problem") · \(tools) step\(tools == 1 ? "" : "s") · \(made.count) post\(made.count == 1 ? "" : "s")")
                            .font(.gmfCallout).foregroundStyle(Brand.muted)
                    }
                    if let why = t.error, !t.ok, !t.cancelled {
                        HStack(spacing: Space.s) {
                            Text(why).font(.gmfCallout).foregroundStyle(Brand.muted).lineLimit(2).textSelection(.enabled)
                            Spacer(minLength: Space.s)
                            Button("Retry") { model.send(t.prompt) }.buttonStyle(.gmf(.secondary)).disabled(running)
                        }
                    }
                    ForEach(made) { draftCard($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            ForEach(model.pastTurns) { pastTurn($0) }
            if !model.runPrompt.isEmpty { userBubble(model.runPrompt) }
            HStack(alignment: .top, spacing: Space.m) {
                AgentAvatar(agent: agent, size: 26, pulsing: running)
                VStack(alignment: .leading, spacing: Space.s) {
                    ForEach(steps()) { toolRow($0) }
                    if running && (steps().isEmpty || steps().last?.live == false) { thinkingRow }
                    ForEach(model.runDrafts) { draftCard($0) }
                    if case .finished(let ok) = model.runState { finishRow(ok) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private struct Step: Identifiable { let id: Int; let symbol: String; let tool: String?; let text: String; let live: Bool }

    private func steps() -> [Step] {
        let lines = Array(model.runLog.suffix(40).filter { !$0.text.hasPrefix("Started ") })
        return lines.enumerated().map { i, l in
            let (symbol, tool, text) = describe(l.text)
            return Step(id: l.id, symbol: symbol, tool: tool, text: text, live: running && i == lines.count - 1)
        }
    }

    /// Plain words for each tool, so steps never show as a bare tool name.
    static let toolNames: [String: (String, String)] = [
        "what_works": ("chart.bar", "Checked what worked for you"),
        "find_trends": ("flame", "Looked at what's trending"),
        "list_drafts": ("tray.full", "Looked at your drafts"),
        "get_draft": ("doc.richtext", "Opened a draft"),
        "edit_slide": ("pencil", "Edited a slide"),
        "set_caption": ("text.quote", "Changed the caption"),
        "remix_draft": ("wand.and.stars", "Made a remix"),
        "approve_draft": ("checkmark.circle", "Kept a draft"),
        "skip_draft": ("xmark.circle", "Skipped a draft"),
        "schedule_post": ("calendar", "Planned a post"),
        "post_draft": ("paperplane", "Sent a post"),
        "list_accounts": ("person.2", "Checked your accounts"),
    ]

    private func describe(_ text: String) -> (String, String?, String) {
        let quoted = text.split(separator: "\"").dropFirst().first.map(String.init) ?? ""
        if text.hasPrefix("Started ") { return ("play.fill", nil, text) }
        if text.hasPrefix("Read about your feed") { return ("doc.text", "get_brief", "Read about your feed") }
        if text.hasPrefix("find_images") { return ("photo.on.rectangle", "find_images", quoted.isEmpty ? "Looking for pictures" : quoted) }
        if text.hasPrefix("make_slideshow") { return ("rectangle.stack", "make_slideshow", quoted.isEmpty ? "Making slides" : quoted) }
        let first = String(text.prefix { $0 != " " })
        if let (icon, label) = Self.toolNames[first] { return (icon, first, quoted.isEmpty ? label : quoted) }
        return ("text.bubble", nil, text)
    }

    @ViewBuilder private func toolRow(_ step: Step) -> some View {
        if let tool = step.tool {
            HStack(spacing: Space.s) {
                ZStack {
                    if step.live { ProgressView().controlSize(.mini) }
                    else { Image(systemName: step.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(agent.color) }
                }.frame(width: 16)
                Text(tool).font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(Brand.text)
                Text(step.text).font(.system(size: 12, design: .monospaced)).foregroundStyle(Brand.muted).lineLimit(1)
                Spacer(minLength: 0)
                if !step.live { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Brand.green) }
            }
            .padding(.horizontal, Space.m).padding(.vertical, Space.s)
            .background(RoundedRectangle(cornerRadius: 9).fill(Brand.surface1))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(step.live ? agent.color.opacity(0.5) : Brand.line))
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        } else {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                if step.live { ProgressView().controlSize(.mini) }
                Text(Markdown.inline(step.text)).font(.gmfBody).foregroundStyle(Brand.text.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var thinkingRow: some View {
        HStack(spacing: Space.s) {
            // No spinner: the animated mark beside it already shows the agent is working.
            Text("Thinking…").font(.gmfCallout)
                .foregroundStyle(LinearGradient(colors: [Brand.muted, Brand.text, Brand.muted], startPoint: glow ? .leading : .trailing, endPoint: glow ? .trailing : .leading))
                .onAppear { withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { glow = true } }
        }
        // Same height as the 26 pt avatar beside it, so the text sits centred on the logo.
        .frame(height: 26)
    }

    private func draftCard(_ d: Draft) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Image(systemName: "sparkles").font(.system(size: 11, weight: .bold)).foregroundStyle(Brand.green)
                Text(d.title).font(.gmfHeadline).lineLimit(1)
                Spacer()
                statusPill(d.status)
            }
            Button { editing = EditTarget(id: d.id) } label: {
                SlideGrid(draft: d, columns: min(5, max(1, d.slides.count)), spacing: Space.xs + 2)
                    .frame(maxWidth: 420, alignment: .leading)
            }.buttonStyle(.plain).help("Open in the editor")
            if let r = d.remix, r.failed != nil || r.isStale {
                outcome("exclamationmark.triangle.fill", Brand.amber, "Couldn't remix: \(r.failed ?? "Remix stopped"). These are still other people's pictures.") {
                    Button("Try again") { retryRemix(d) }.buttonStyle(.gmf(.secondary))
                }
            } else if let r = d.remix {
                HStack(spacing: Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Remixing \(r.slides.count) Pinterest picture\(r.slides.count == 1 ? "" : "s") into your own\(r.engine == "codex" ? " with Codex · about a minute each" : "")…")
                        .font(.gmfCallout).foregroundStyle(Brand.muted)
                }
            }
            TextField("Add a caption…", text: Binding(
                get: { captions[d.id] ?? d.caption },
                set: { captions[d.id] = $0 }), axis: .vertical)
                .textFieldStyle(.plain).font(.gmfCallout).lineLimit(1...5)
                .padding(Space.s)
                .background(RoundedRectangle(cornerRadius: 8).fill(Brand.surface1))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Brand.line))
                .onSubmit { saveCaption(d) }
                .onChange(of: captions[d.id]) { _, new in
                    guard let new else { return }
                    Task { try? await Task.sleep(for: .milliseconds(700)); if captions[d.id] == new { saveCaption(d) } }
                }
                .onChange(of: d.caption) { captions[d.id] = nil }
                .help("Edit the caption here; it saves as you type")
            if let why = d.why, !why.isEmpty {
                Label(why, systemImage: "lightbulb").font(.gmfCallout).foregroundStyle(Brand.muted).lineLimit(2)
            }
            Divider().overlay(Brand.line)
            HStack(spacing: Space.s) {
                Button { editing = EditTarget(id: d.id) } label: { Label("Edit slides", systemImage: "slider.horizontal.3") }.buttonStyle(.gmf(.plain))
                remixMenu(d)
                Button { confirmDelete = d } label: { Image(systemName: "trash") }
                    .buttonStyle(.gmf(.plain)).help("Delete this post (moves it to the Trash)")
                Spacer()
                switch d.status {
                case .waiting:
                    Button("Skip") { withAnimation { model.skip(d) } }.buttonStyle(.gmf(.secondary))
                    Button("Keep") { saveCaption(d); withAnimation { model.approve(d) } }.buttonStyle(.gmf(.primary))
                case .approved:
                    Button("Show folder") { NSWorkspace.shared.open(model.approvedFolder(d)) }.buttonStyle(.gmf(.secondary))
                    Button("Mark posted") { withAnimation { model.markPosted(d) } }.buttonStyle(.gmf(.primary))
                case .skipped:
                    Button("Keep anyway") { saveCaption(d); withAnimation { model.approve(d) } }.buttonStyle(.gmf(.secondary))
                case .posted:
                    EmptyView()
                }
            }
        }
        .padding(Space.l)
        .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(Brand.paper))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(d.status == .waiting ? Brand.green.opacity(0.25) : Brand.line))
        .opacity(d.status == .skipped ? 0.6 : 1)
        .transition(.scale(scale: 0.97).combined(with: .opacity))
    }

    /// Remix asks the agent for a new draft based on this one; the original stays as it is.
    private func remixMenu(_ d: Draft) -> some View {
        RemixButton(draft: d, running: running, canRun: model.canRunAgent, agentLabel: agent.label,
                    pick: { remix(d, $0) },
                    writeOwn: {
                        let start = "Remix draft \(d.id) (\"\(d.title)\"): "
                        let cur = model.askPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                        model.askPrompt = cur.isEmpty ? start : model.askPrompt + "\n" + start
                    })
    }

    private func remix(_ d: Draft, _ how: String) {
        let p = "Remix draft \(d.id) (\"\(d.title)\") \(how). Read it with get_draft first. Make new drafts; leave the original as it is."
        model.runAgent(p)
    }

    /// Writes the typed caption now (also before Approve, so the export has it) and drops the override.
    private func saveCaption(_ d: Draft) {
        guard let text = captions[d.id] else { return }
        if let cur = model.draft(d.id), cur.caption != text { model.setCaption(cur, text) }
        captions[d.id] = nil
    }

    private func retryRemix(_ d: Draft) {
        guard var cur = try? model.store.get(d.id), var r = cur.remix else { return }
        r.failed = nil
        r.startedAt = Date()
        cur.remix = r
        try? model.store.save(cur)
        model.reload()
        _ = RemixJob.launch(gmf: model.gmfPath, storeRoot: model.store.root, id: d.id)
    }

    private var approveTargets: [Draft] { model.runDrafts.filter { $0.status == .waiting } }

    private func approveAll() {
        model.runDrafts.forEach { saveCaption($0) }
        withAnimation { model.approveAll(approveTargets) }
    }

    private func requestStop() {
        guard case .running(let since) = model.runState else { return }
        if Date().timeIntervalSince(since) > 10 { confirmStop = true } else { model.cancelRun() }
    }

    private func statusPill(_ s: DraftStatus) -> some View {
        let (t, c): (String, Color) = switch s {
        case .waiting: ("To swipe", Brand.amber)
        case .approved: ("Ready", Brand.green)
        case .skipped: ("Skipped", Brand.muted)
        case .posted: ("Posted", Brand.sky)
        }
        return Text(t).font(.gmfCaption).foregroundStyle(c)
            .padding(.horizontal, Space.s).frame(height: 20)
            .background(Capsule().fill(c.opacity(0.12)))
    }

    @ViewBuilder private func finishRow(_ ok: Bool) -> some View {
        let made = model.runDrafts.count
        if model.runCancelled {
            outcome("stop.circle.fill", Brand.amber, made == 0 ? "Stopped. Nothing was made." : "Stopped. \(made) post\(made == 1 ? " was" : "s were") made before that.") {
                Button("Run again") { model.retryRun() }.buttonStyle(.gmf(.secondary))
            }
        } else if ok && made > 0 {
            outcome("checkmark.circle.fill", Brand.green, "Done. \(made) post\(made == 1 ? "" : "s") made. Keep, edit or remix \(made == 1 ? "it" : "them") right here.") {
                if model.runDrafts.contains(where: { $0.status == .waiting }) {
                    Button("Keep all") { confirmApproveAll = true }.buttonStyle(.gmf(.secondary))
                }
                Button("Make more") { model.send(model.runPrompt) }.buttonStyle(.gmf(.secondary))
            }
            FollowUpChips(enabled: !running) { model.send($0) }.padding(.top, Space.xs).transition(.opacity)
        } else if ok {
            outcome("questionmark.circle.fill", Brand.amber, "\(agent.label) finished but made no posts. Try asking for a number of posts and a topic.") {
                Button("Try again") { model.retryRun() }.buttonStyle(.gmf(.secondary))
            }
        } else {
            switch model.runProblem {
            case .signIn:
                outcome("person.crop.circle.badge.exclamationmark", Brand.coral, "\(agent.name) needs you to sign in again.") {
                    Button("Sign in") { model.settingsPane = .agent; model.screen = .settings }.buttonStyle(.gmf(.primary))
                }
            case .limit:
                outcome("hourglass", Brand.amber, "\(agent.name) hit its usage limit. Try again in a little while, or switch agent below.") {
                    Button("Try again") { model.retryRun() }.buttonStyle(.gmf(.secondary))
                }
            case .missing:
                outcome("exclamationmark.triangle.fill", Brand.coral, "\(agent.name) is not installed on this Mac any more.") {
                    Button("Set up an agent") { model.settingsPane = .agent; model.screen = .settings }.buttonStyle(.gmf(.primary))
                }
            case .other:
                outcome("exclamationmark.triangle.fill", Brand.coral, made > 0 ? "Something went wrong after \(made) post\(made == 1 ? "" : "s"). Those are kept." : "Something went wrong. The last lines above say what.") {
                    Button("Try again") { model.retryRun() }.buttonStyle(.gmf(.secondary))
                }
            }
        }
    }

    private func outcome<Actions: View>(_ icon: String, _ tint: Color, _ text: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: Space.m) {
            Image(systemName: icon).font(.system(size: 16)).foregroundStyle(tint)
            Text(text).font(.gmfCallout).foregroundStyle(Brand.text.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.s)
            actions()
        }
        .padding(Space.m)
        .background(RoundedRectangle(cornerRadius: 12).fill(tint.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(0.25)))
        .padding(.top, Space.xs)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    // MARK: Composer

    private func composer(prompt: Binding<String>) -> some View {
        let typed = prompt.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let empty = typed.isEmpty
        // Slim one-line bar while idle; grows with the chips when focused or typing.
        let big = composerFocused || !prompt.wrappedValue.isEmpty || (model.runLog.isEmpty && model.runPrompt.isEmpty)
        return VStack(spacing: Space.s) {
            VStack(alignment: .leading, spacing: Space.s) {
              HStack(alignment: .center, spacing: Space.s) {
                TextEditor(text: prompt)
                    .font(.gmfBody).scrollContentBackground(.hidden).scrollIndicators(.never)
                    .focused($composerFocused)
                    .onKeyPress(.return, phases: .down) { press in
                        // Return sends; ⇧Return is a new line (left to the editor).
                        guard !press.modifiers.contains(.shift), !press.modifiers.contains(.option) else { return .ignored }
                        if model.canRunAgent && !empty { submit(prompt: prompt) }
                        return .handled
                    }
                    .frame(minHeight: big ? 44 : 22, maxHeight: big ? 110 : 22).fixedSize(horizontal: false, vertical: true)
                    .overlay(alignment: .topLeading) {
                        if prompt.wrappedValue.isEmpty {
                            Text(model.runDrafts.isEmpty ? "Tell your agent what to make… or tap a card above" : "Ask for changes or more posts…").font(.gmfBody).foregroundStyle(Brand.muted.opacity(0.7))
                                .padding(.leading, 5).allowsHitTesting(false)
                        }
                    }
                if !big, model.canRunAgent { sendButton(prompt: prompt, empty: empty) }
              }
              if big {
                HStack(spacing: Space.s) {
                    agentMenu
                    if model.imageFolderPath == nil {
                        ChipButton(title: "Add photos", symbol: "folder.badge.plus") { model.pickImageFolder() }
                            .help("No photo folder yet, so slides use colour backgrounds. Pick one for photo slides.")
                    } else {
                        ChipButton(title: "My photos", symbol: "photo") { prompt.wrappedValue += " Use photos from my image folder." }
                    }
                    ChipButton(title: "List", symbol: "list.bullet") { prompt.wrappedValue += " Use a list format." }
                    ChipButton(title: "Before / after", symbol: "arrow.left.arrow.right") { prompt.wrappedValue += " Use a before and after format." }
                    Spacer()
                    if !model.runPrompt.isEmpty || !model.runLog.isEmpty { CountChips(count: Bindable(model).askCount) }
                    if model.canRunAgent { sendButton(prompt: prompt, empty: empty) }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
              }
            }
            .animation(.spring(duration: 0.3), value: big)
            .padding(big ? Space.m : Space.s)
            .background(RoundedRectangle(cornerRadius: 16).fill(Brand.paper))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(running ? agent.color.opacity(0.45) : Brand.line))
            .shadow(color: .black.opacity(0.35), radius: 18, y: 6)
            if let q = model.queued { QueuedChip(text: q) }
            if big {
                Text("Return to send · ⇧Return for a new line · it can only make posts, nothing else")
                    .font(.gmfCaption).foregroundStyle(Brand.muted.opacity(0.8))
            }
        }
        .frame(maxWidth: 820).frame(maxWidth: .infinity)
        .padding(.horizontal, Space.xxl).padding(.bottom, Space.m + 4).padding(.top, Space.s)
    }

    private func submit(prompt: Binding<String>) {
        guard !prompt.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if running { model.queue(prompt.wrappedValue) } else { model.send(prompt.wrappedValue, count: model.askCount); model.askCount = 1 }
        prompt.wrappedValue = ""
    }

    private func sendButton(prompt: Binding<String>, empty: Bool) -> some View {
        // While the agent works, a typed message is queued (sent when the run ends); with nothing typed, the button stops.
        let stops = running && empty
        return Button {
            if stops { requestStop(); return }
            submit(prompt: prompt)
        } label: {
            Image(systemName: stops ? "stop.fill" : running ? "text.badge.plus" : "arrow.up")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(stops ? Brand.text : Brand.onGreen)
                .frame(width: 34, height: 34)
                .background(Circle().fill(stops ? Brand.surface2 : (empty ? Brand.green.opacity(0.35) : Brand.green)))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(stops ? nil : KeyboardShortcut(.return, modifiers: .command))
        .disabled(!running && empty)
        .help(stops ? "Stop" : running ? "Sends when this run finishes" : "Make posts")
    }

    private var agentMenu: some View {
        @Bindable var m = model
        return Menu {
            ForEach(pickerAgents) { a in
                Button { m.askAgent = a } label: {
                    if a == agent { Label(a.name, systemImage: "checkmark") } else { Text(a.name) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(agent.color).frame(width: 7, height: 7)
                Text(agent.name).font(.gmfCallout.weight(.semibold))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Brand.muted)
            }
            .padding(.horizontal, Space.s + 2).frame(height: 28)
            .background(Capsule().fill(Brand.soft))
            .overlay(Capsule().stroke(Brand.line))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .disabled(running)
        .help("Choose which agent writes")
    }

    // MARK: Copy fallback

    private var copyCard: some View {
        let text = model.buildPrompt(model.askPrompt)
        return CardBox {
            VStack(alignment: .leading, spacing: Space.m) {
                Eyebrow("Paste this into \(agent.name)")
                Text(agent.canRunHeadless ? "GrowMyFeed could not find \(agent.name) on this Mac, so it cannot start it for you." :
                     "\(agent.name) cannot be started from here yet. Paste the prompt into it yourself; posts show up here either way.")
                    .font(.gmfCallout).foregroundStyle(Brand.muted)
                Text(text).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                    .padding(Space.m).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Brand.surface1))
                HStack {
                    Button(copied ? "Copied" : "Copy prompt") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    }.buttonStyle(.gmf(.primary))
                    Button("Set up an agent") { model.settingsPane = .agent; model.screen = .settings }.buttonStyle(.gmf)
                }
            }
        }
    }
}

/// Our animated mark on a soft disc; the ring takes the agent's colour.
private struct AgentAvatar: View {
    let agent: Agent
    let size: CGFloat
    let pulsing: Bool

    var body: some View {
        // Just our mark: no disc or agent-coloured ring (it read as a stray orange border).
        AnimatedMark(size: size * 0.7, working: pulsing)
            .frame(width: size, height: size)
    }
}


/// Remix opens our own panel (a plain Menu inside the scrolling transcript didn't open reliably).
private struct RemixButton: View {
    let draft: Draft
    let running: Bool
    let canRun: Bool
    let agentLabel: String
    let pick: (String) -> Void
    let writeOwn: () -> Void
    @State private var open = false
    @State private var hovering = false

    private static let options: [(String, String, String, String)] = [
        ("Stronger hook", "bolt", "A first slide that stops the scroll", "with a stronger first-slide hook"),
        ("Other photos", "photo.on.rectangle", "Same words, new pictures", "with different photos"),
        ("Shorter", "scissors", "Fewer slides, tighter text", "with fewer slides and shorter text"),
        ("Another format", "square.grid.2x2", "List, before/after or story", "in a different format (list, before/after or story)"),
        ("3 variations", "square.stack.3d.up", "Three takes to swipe through", "as 3 different variations"),
    ]

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "wand.and.stars").font(.system(size: 11, weight: .semibold))
                Text("Remix").font(.gmfCallout.weight(.semibold))
            }
            .foregroundStyle(Brand.violet)
            .padding(.horizontal, Space.m).frame(height: Metric.regular)
            .background(RoundedRectangle(cornerRadius: 9).fill(Brand.violet.opacity(hovering ? 0.2 : 0.12)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(running || !canRun)
        .opacity(running || !canRun ? 0.5 : 1)
        .help(running ? "Wait for the current run to finish" : !canRun ? "Set up an agent in Settings › Agent" : "Ask \(agentLabel) for a new version of this post")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Eyebrow("Remix “\(draft.title)”").lineLimit(1).padding(.horizontal, Space.s).padding(.bottom, Space.xs)
                ForEach(Self.options, id: \.0) { o in
                    row(o.1, o.0, o.2) { open = false; pick(o.3) }
                }
                Divider().overlay(Brand.line).padding(.vertical, Space.xs)
                row("pencil", "Write my own…", "Say what to change") { open = false; writeOwn() }
                Text("The original stays as it is.").font(.gmfCaption).foregroundStyle(Brand.muted)
                    .padding(.horizontal, Space.s).padding(.top, Space.xs)
            }
            .padding(Space.m)
            .frame(width: 290)
        }
    }

    private func row(_ icon: String, _ title: String, _ detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Space.m) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.violet)
                    .frame(width: 28, height: 28).background(RoundedRectangle(cornerRadius: 8).fill(Brand.violet.opacity(0.14)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.gmfCallout.weight(.semibold))
                    Text(detail).font(.gmfCaption).foregroundStyle(Brand.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(Space.xs + 2).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverFill(radius: 8)
    }
}


/// A message waiting for the current run to end, with a way to drop it.
struct QueuedChip: View {
    @Environment(AppModel.self) private var model
    let text: String

    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "clock").font(.system(size: 11, weight: .semibold)).foregroundStyle(Brand.green)
            Text("Next: “\(text)”").font(.gmfCaption).lineLimit(1)
            Text("sends when this run finishes").font(.gmfCaption).foregroundStyle(Brand.muted).lineLimit(1)
            Button { model.cancelQueued() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(Brand.muted).help("Don't send it")
        }
        .padding(.horizontal, Space.m).padding(.vertical, 5)
        .background(Capsule().fill(Brand.green.opacity(0.1)))
        .overlay(Capsule().stroke(Brand.green.opacity(0.35)))
    }
}


/// The agent writes Markdown (**bold**, `code`); show it styled instead of raw marks.
enum Markdown {
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}
