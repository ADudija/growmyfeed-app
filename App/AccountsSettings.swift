import SwiftUI

/// Settings › Accounts: connect TikTok and Instagram, set the image host, let the agent post.
struct AccountsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection("Accounts", "Connect once: log in and say yes in the window that opens. GrowMyFeed uses it to post and to see what is working. Without this, Send to phone and Save for upload still work.") {
                ConnectRows(delay: 0).padding(Space.l)
            }
            SettingsSection("TikTok", "To my drafts: the post waits in your TikTok drafts and you finish it in the TikTok app. Post publicly: it goes straight to your profile.") {
                TikTokModePicker().padding(Space.l)
            }
            SettingsSection("Your agent", nil) {
                SettingRow("Let my agent post", detail: "Your agent can post kept posts to your connected accounts. Off: it can only plan a time, and you post.") {
                    GMFToggle(on: Binding(get: { settings.autoPost }, set: { model.setAutoPost($0) }), label: "Let my agent post")
                }
            }
        }
    }
}

/// Where to post a draft: the API where connected, phone and folder otherwise.
struct PostMenu: View {
    @Environment(AppModel.self) private var model
    let draft: Draft

    private var platforms: [PostPlatform] {
        let wanted = (draft.platforms ?? []).compactMap { PostPlatform(name: $0) }
        return wanted.isEmpty ? PostPlatform.allCases : wanted
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            menu
            if showsReachNote {
                Text("Posts from apps can reach fewer people at first.")
                    .font(.gmfCaption).foregroundStyle(Brand.muted)
            }
        }
    }

    /// Only a direct TikTok post is affected, not drafts.
    private var showsReachNote: Bool {
        _ = model.accountsTick
        return platforms.contains(.tiktok) && model.isConnected(.tiktok) && model.accountStore.config().tiktokPostsPublicly
    }

    private var menu: some View {
        Menu {
            ForEach(platforms, id: \.self) { p in
                Button(model.canPost(draft, on: p) ? "Post to \(p.label)" : "\(p.label): save for upload") { model.post(draft, to: [p]) }
            }
            if platforms.count > 1, platforms.allSatisfy({ model.canPost(draft, on: $0) }) {
                Button("Post to all") { model.post(draft, to: platforms) }
            }
            Divider()
            Button("Send to phone") { model.sendToPhone(draft) }
            Button("Save for upload") { model.saveForUpload(draft) }
        } label: {
            Text(model.postingIDs.contains(draft.id) ? "Posting…" : "Post")
        }
        .menuStyle(.borderlessButton).fixedSize()
        .disabled(model.postingIDs.contains(draft.id))
    }
}

/// Shows what the last post said until it is dismissed.
struct PostNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let text = model.postNotice {
            HStack(alignment: .top, spacing: Space.m) {
                Text(text).font(.gmfCallout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.m)
                Button("OK") { model.postNotice = nil }.buttonStyle(.gmf(.plain))
            }
            .padding(Space.m)
            .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(Brand.surface1))
            .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(Brand.line))
        }
    }
}
