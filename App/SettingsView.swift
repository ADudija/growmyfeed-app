import SwiftUI

struct SettingsView: View {
    enum Pane: String, CaseIterable {
        case agent = "Agent", accounts = "Accounts", feed = "Your feed", images = "Images", styles = "Styles", shortcuts = "Menu bar & Notch", license = "License", feedback = "Feedback", about = "About"

        var symbol: String {
            switch self {
            case .agent: "sparkles"
            case .accounts: "person.crop.circle.badge.checkmark"
            case .feed: "text.alignleft"
            case .images: "photo.on.rectangle"
            case .styles: "textformat"
            case .shortcuts: "menubar.rectangle"
            case .license: "key"
            case .feedback: "bubble.left.and.text.bubble.right"
            case .about: "info.circle"
            }
        }
    }

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            PageHead(title: "Settings")
            HStack(spacing: 0) {
                VStack(spacing: Space.xs) {
                    ForEach(Pane.allCases, id: \.self) { p in
                        Button { model.settingsPane = p } label: {
                            HStack(spacing: Space.m) {
                                Image(systemName: p.symbol).frame(width: 20)
                                Text(p.rawValue).font(.gmfBody.weight(model.settingsPane == p ? .semibold : .regular))
                                Spacer()
                            }
                            .padding(.horizontal, Space.m).frame(height: Metric.regular + 4)
                            .foregroundStyle(model.settingsPane == p ? Brand.text : Brand.muted)
                            .background(RoundedRectangle(cornerRadius: 9).fill(model.settingsPane == p ? Color.white.opacity(0.08) : .clear))
                            .hoverFill(radius: 9)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(Space.l).frame(width: 210)
                Rectangle().fill(Brand.line).frame(width: 1)
                ScrollView {
                    paneBody
                        .padding(.horizontal, Space.xxl).padding(.vertical, Space.xl)
                        .frame(maxWidth: 680, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private var paneBody: some View {
        switch model.settingsPane {
        case .agent: AgentSettings()
        case .accounts: AccountsSettings()
        case .feed:
            VStack(alignment: .leading, spacing: Space.m) {
                FeedAccountChip()
                SettingsSection("Your feed", "Your agent reads this before every post for this account. Changes save as you type.") {
                    BriefForm(onChange: model.saveBrief).padding(Space.l)
                }
            }
        case .images: ImagesSettings()
        case .styles:
            SettingsSection("Text styles", "How the words sit on your photos. Your own styles and fonts will live here.") {
                SettingRow("Available styles") {
                    HStack(spacing: Space.s) { ForEach(SlideStyle.allCases, id: \.self) { Pill(text: $0.label) } }
                }
            }
        case .shortcuts: ShortcutsPane()
        case .license:
            SettingsSection("License", "One payment, yours to keep.") {
                LicenseSettingsPane().padding(Space.l)
            }
        case .feedback: FeedbackSettings()
        case .about: AboutPane()
        }
    }
}

/// A Mac-style group: header, description, then a card with rows.
struct SettingsSection<Content: View>: View {
    let title: String
    let text: String?
    @ViewBuilder var content: Content

    init(_ title: String, _ text: String?, @ViewBuilder content: () -> Content) {
        self.title = title
        self.text = text
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).font(.gmfHeadline)
                if let text { Text(text).font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true) }
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(Brand.paper))
                .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(Brand.line))
        }
        .padding(.bottom, Space.xl)
    }
}

/// One aligned row inside a section.
struct SettingRow<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    init(_ title: String, detail: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(title).font(.gmfBody.weight(.medium))
                if let detail { Text(detail).font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: Space.l)
            trailing
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.m)
        .frame(minHeight: 56)
        .overlay(alignment: .bottom) { Rectangle().fill(Brand.line).frame(height: 1).padding(.leading, Space.l) }
    }
}

struct GMFToggle: View {
    @Binding var on: Bool
    var label: String

    var body: some View {
        Button { on.toggle() } label: {
            Capsule().fill(on ? Brand.green : Brand.surface2).frame(width: 40, height: 24)
                .overlay(Capsule().stroke(Brand.line))
                .overlay(alignment: on ? .trailing : .leading) { Circle().fill(.white).frame(width: 18, height: 18).padding(3) }
                .animation(.easeOut(duration: 0.15), value: on)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(on ? "on" : "off")
    }
}

private struct AgentSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection("Agents", "GrowMyFeed starts your agent when you ask for posts. It uses your own sign-in.") {
                VStack(spacing: Space.s) {
                    ForEach(Agent.allCases) { AgentRow(agent: $0, showsTest: true) }
                }
                .padding(Space.m)
            }
            SettingsSection("Use it in your own agent", "Ask for posts from your agent's own chat. GrowMyFeed backs up its settings first, and switching off undoes the change.") {
                ForEach([Agent.claudeCode, .codex]) { agent in
                    SettingRow("Use GrowMyFeed in my own \(agent.name)") {
                        GMFToggle(on: Binding(get: { _ = model.connectTick; return model.isConnectedToOwn(agent) },
                                              set: { model.setConnectedToOwn(agent, $0) }),
                                  label: "Use in my own \(agent.name)")
                        .disabled(!model.status(agent).installed)
                    }
                }
            }
            SettingsSection("Automatic", nil) {
                MorningRows()
                if model.notificationsDenied { NotificationsOffNotice().padding(.horizontal, Space.l).padding(.vertical, Space.m) }
                SettingRow("Let my agent keep posts", detail: "Your agent can keep or skip posts for you from the chat. Off: it asks you to swipe. Nothing goes out unless you turn on Let my agent post.") {
                    GMFToggle(on: Binding(get: { model.settings.autoApprove }, set: { model.setAutoApprove($0) }), label: "Let my agent keep posts")
                }
                SettingRow("Show in menu bar", detail: "Shows how many posts are waiting to swipe.") {
                    GMFToggle(on: $settings.showMenuBar, label: "Menu bar")
                }
                SettingRow("Magic from the notch", detail: NotchController.notchScreen() == nil ? "This screen has no notch. The menu bar item works instead." : "Hover the notch to ask your agent and keep or skip posts.") {
                    GMFToggle(on: $settings.showNotch, label: "Notch")
                }
            }
        }
        .onAppear { model.scanAgents(); model.refreshNotificationStatus() }
    }
}

private struct ImagesSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            FeedAccountChip()
            SettingsSection("Pictures", "Slides for this account take their photos from here.") {
                SettingRow("A folder", detail: model.imageCount.map { "\(model.imageFolderLabel) · \($0) photos" } ?? model.imageFolderLabel) {
                    Button(model.imageFolderPath == nil ? "Choose folder" : "Change folder") { model.pickImageFolder() }.buttonStyle(.gmf)
                }
                SettingRow("Photos library", detail: "Pick an album") { Pill(text: "coming soon") }
                SettingRow("Pinterest", detail: "When your folder has nothing that fits, your agent searches Pinterest and downloads matching pictures to this Mac. They are other people's pictures: post only what you have the right to use.") {
                    GMFToggle(on: Binding(get: { model.settings.pinterest }, set: { model.setPinterest($0) }), label: "Pinterest")
                }
                SettingRow("Remix Pinterest pictures", detail: "Remakes each Pinterest picture as a new, original image before it goes on a slide, so you post your own picture, not someone else's. Runs in the background with Codex if you are signed in to the ChatGPT app (no key, about a minute a picture), or faster with your own OpenAI key (about $0.04 a picture).") {
                    if model.canRemakeImages {
                        GMFToggle(on: Binding(get: { model.settings.redraw }, set: { model.setRedraw($0) }), label: "Remix")
                    } else {
                        VStack(alignment: .trailing, spacing: Space.xs) {
                            GMFToggle(on: .constant(false), label: "Remix").disabled(true).opacity(0.4)
                            Button("Needs the ChatGPT app · Get it") { NSWorkspace.shared.open(URL(string: "https://openai.com/chatgpt/download/")!) }
                                .buttonStyle(.gmf(.plain))
                        }
                    }
                }
                OpenAIKeyRow()
            }
        }
    }
}

/// About, voice, platforms and language. Saves to brief.json on every change.
struct BriefForm: View {
    @Environment(AppModel.self) private var model
    var onChange: () -> Void

    private let voices = ["Calm", "Friendly", "Expert", "Funny", "Bold"]
    private let platforms = ["Instagram", "TikTok"]
    static let example = "Kettle, a small tea shop in Berlin. Loose-leaf tea, brewing tips and calm mornings for people who want a slower start."

    var body: some View {
        @Bindable var m = model
        VStack(alignment: .leading, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack {
                    Text("About").font(.gmfBody.weight(.semibold))
                    Spacer()
                    Button("Use an example") { model.brief.about = Self.example }.buttonStyle(.plain)
                        .font(.gmfCallout.weight(.medium)).foregroundStyle(Brand.green)
                }
                TextEditor(text: $m.brief.about)
                    .editorField(height: 96)
                    .overlay(alignment: .topLeading) {
                        if model.brief.about.isEmpty {
                            Text("For example: \(Self.example)")
                                .font(.gmfBody).foregroundStyle(Brand.muted.opacity(0.7))
                                .padding(.horizontal, Space.m + 4).padding(.vertical, Space.m).allowsHitTesting(false)
                        }
                    }
            }
            field("Voice") {
                FlowRow(spacing: Space.s) { ForEach(voices, id: \.self) { v in ChipToggle(title: v, on: toggle(\.voice, v)) } }
            }
            // With an account, the platform is the account's own.
            if model.feedAccount == nil {
                field("Where you post") {
                    HStack(spacing: Space.s) { ForEach(platforms, id: \.self) { p in ChipToggle(title: p, on: toggle(\.platforms, p)) } }
                }
            }
            field("Language") { TextField("English", text: $m.brief.language).inputField() }
        }
        .onChange(of: model.brief) { onChange() }
    }

    private func toggle(_ keyPath: WritableKeyPath<FeedBrief, [String]>, _ value: String) -> Binding<Bool> {
        Binding(get: { model.brief[keyPath: keyPath].contains(value) },
                set: { on in
                    if on { model.brief[keyPath: keyPath].append(value) }
                    else { model.brief[keyPath: keyPath].removeAll { $0 == value } }
                })
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(label).font(.gmfBody.weight(.semibold))
            content()
        }
    }
}

/// Wraps chips onto a second line when the column is narrow.
struct FlowRow: Layout {
    var spacing: CGFloat = Space.s

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = arrange(bounds.width, subviews)
        for (i, p) in r.points.enumerated() { subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        var pts: [CGPoint] = []
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            pts.append(CGPoint(x: x, y: y))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            maxX = max(maxX, x - spacing)
        }
        return (CGSize(width: maxX, height: y + rowH), pts)
    }
}


/// The user's OpenAI key for Remix. Saved to an owner-only file next to the drafts; never shown again.
struct OpenAIKeyRow: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    var body: some View {
        SettingRow("OpenAI key", detail: model.hasOpenAIKey ? "Saved on this Mac. Remix uses it." : "Optional. Without it Remix uses Codex from the ChatGPT app. Get one at platform.openai.com › API keys.") {
            if model.hasOpenAIKey {
                HStack(spacing: Space.s) {
                    Pill(text: "Saved", tone: .ok)
                    Button("Remove") { model.setOpenAIKey(nil) }.buttonStyle(.gmf(.secondary))
                }
            } else {
                HStack(spacing: Space.s) {
                    SecureField("sk-…", text: $draft).textFieldStyle(.roundedBorder).frame(width: 170)
                    Button("Save") { model.setOpenAIKey(draft); draft = "" }
                        .buttonStyle(.gmf(.primary)).fixedSize()
                        .disabled(!draft.trimmingCharacters(in: .whitespaces).hasPrefix("sk-"))
                }
            }
        }
    }
}
