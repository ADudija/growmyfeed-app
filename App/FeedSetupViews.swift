import SwiftUI

/// A second or later account was just connected and has no feed yet: which account, and which one to copy from.
struct FeedSetup: Identifiable, Equatable {
    let accountID: String
    /// The account that was active before: the sheet starts from its feed.
    let sourceID: String?
    var id: String { accountID }
}

enum FeedVoices {
    static let all = ["Calm", "Friendly", "Expert", "Funny", "Bold"]
}

/// Settings › Your feed and Images edit one account's feed: this says which.
struct FeedAccountChip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let a = model.feedAccount {
            HStack(spacing: Space.s) {
                PlatformChip(platform: a.platform, size: 22)
                Text(AccountCardLabel.name(a)).font(.gmfCallout.weight(.semibold))
                Text(a.platform.label).font(.gmfCaption).foregroundStyle(Brand.muted)
            }
            .padding(.horizontal, Space.m).padding(.vertical, Space.s)
            .background(Capsule().fill(Brand.paper))
            .overlay(Capsule().stroke(Brand.line))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Editing \(AccountCardLabel.name(a))")
        }
    }
}

/// "Make posts every morning", one switch per account (one switch before there is an account).
struct MorningRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let list = model.connectedAccounts
        let detail = "Asks your agent for 3 posts at 07:30, or as soon as it can after that. Works while GrowMyFeed is open; closing the window leaves it in the menu bar. It only makes posts. It never posts them."
        if list.isEmpty {
            SettingRow("Make posts every morning", detail: detail) {
                GMFToggle(on: Binding(get: { model.settings.morningDrafts }, set: { model.settings.morningDrafts = $0 }), label: "Morning posts")
            }
        } else {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                SettingRow(list.count == 1 ? "Make posts every morning" : "Every morning: \(AccountCardLabel.name(a))", detail: i == 0 ? detail : nil) {
                    GMFToggle(on: Binding(get: { model.morningPosts(a) }, set: { model.setMorningPosts(a, $0) }), label: "Morning posts for \(AccountCardLabel.name(a))")
                }
            }
        }
    }
}

extension View {
    /// Shows the two-step "what is this account about" sheet when a new account connects.
    func feedSetupSheet() -> some View { modifier(FeedSetupPresenter()) }
}

private struct FeedSetupPresenter: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var m = model
        content.sheet(item: $m.feedSetup) { setup in FeedSetupSheet(setup: setup) }
    }
}

/// Two short steps: what the account is about, then its voice. Starts from the account that was active, or copies it whole.
struct FeedSetupSheet: View {
    let setup: FeedSetup
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    @State private var step = 0
    @State private var about = ""
    @State private var voices: [String] = []
    @State private var loaded = false

    private var account: Account? { model.accountStore.account(setup.accountID) }
    private var source: Account? { model.accountStore.account(setup.sourceID) }
    private var name: String { account.map(AccountCardLabel.name) ?? "this account" }
    private var animation: Animation? { reduce || still ? nil : .spring(response: 0.45, dampingFraction: 0.82) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.m) {
                if let account { FloatingChip(platform: account.platform, size: 44, delay: 0) }
                Spacer()
                HStack(spacing: Space.xs) {
                    ForEach(0..<2, id: \.self) { i in
                        Capsule().fill(i <= step ? Brand.green : Brand.line).frame(width: i == step ? 22 : 8, height: 8)
                    }
                }
                .animation(animation, value: step)
            }
            ZStack(alignment: .topLeading) {
                if step == 0 { aboutStep.transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity))) }
                else { voiceStep.transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .trailing).combined(with: .opacity))) }
            }
            .animation(animation, value: step)
        }
        .padding(Space.xl)
        .frame(width: 460)
        .background(Brand.win)
        .foregroundStyle(Brand.text)
        .onAppear(perform: load)
    }

    private var aboutStep: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("What is \(name) about?").font(.gmfTitle)
            Text("Your agent reads this before it makes posts for this account.").font(.gmfCallout).foregroundStyle(Brand.muted)
            TextEditor(text: $about).editorField(height: 110)
            HStack {
                if let source {
                    Button("Same as \(AccountCardLabel.name(source))") { save(copy: true) }.buttonStyle(.gmf(.secondary)).fixedSize()
                }
                Spacer()
                Button("Later") { dismiss() }.buttonStyle(.gmf(.plain)).fixedSize()
                Button("Next") { withAnimation(animation) { step = 1 } }.buttonStyle(.gmf(.primary)).fixedSize()
                    .disabled(about.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var voiceStep: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("How should \(name) sound?").font(.gmfTitle)
            Text("Pick any that fit.").font(.gmfCallout).foregroundStyle(Brand.muted)
            FlowRow(spacing: Space.s) {
                ForEach(FeedVoices.all, id: \.self) { v in ChipToggle(title: v, on: toggle(v)) }
            }
            HStack {
                Button("Back") { withAnimation(animation) { step = 0 } }.buttonStyle(.gmf(.plain)).fixedSize()
                Spacer()
                Button("Done") { save(copy: false) }.buttonStyle(.gmf(.primary)).fixedSize()
            }
        }
    }

    private func toggle(_ v: String) -> Binding<Bool> {
        Binding(get: { voices.contains(v) }, set: { on in
            if on { if !voices.contains(v) { voices.append(v) } } else { voices.removeAll { $0 == v } }
        })
    }

    /// Starts from the account that was active: its words and voice are filled in, ready to change.
    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let source else { return }
        let feed = model.accountStore.feed(source.id)
        about = feed.about
        voices = feed.voices
    }

    /// `copy` takes the other account's whole feed (words, voice, language, pictures); otherwise the typed words and voice,
    /// with the other account's language and picture folder as the starting point.
    private func save(copy: Bool) {
        var feed = source.map { model.accountStore.feed($0.id) } ?? AccountFeed()
        feed.morningPosts = false
        feed.lastMorningRun = nil
        if !copy {
            feed.about = about.trimmingCharacters(in: .whitespacesAndNewlines)
            feed.voices = voices
        }
        model.saveFeed(feed, for: setup.accountID)
        dismiss()
    }
}
