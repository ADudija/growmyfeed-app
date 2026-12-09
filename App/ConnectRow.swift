import SwiftUI

/// One platform card: chip, name and blurb, Connect (or the account and Disconnect). Used in Settings, onboarding and the gate.
struct ConnectRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    let platform: PostPlatform
    var delay: Double = 0
    @State private var ready: Bool?
    @State private var hovering = false
    @State private var pop = false
    @State private var bursting = false
    @State private var burstT: CGFloat = 0

    private var connected: Bool { model.isConnected(platform) }
    private var connecting: Bool { model.research.connecting.contains(platform) }
    private var soon: Bool { ready == false && !connected }
    private var accounts: [Account] { model.accounts(on: platform) }
    private func display(_ a: Account) -> String { a.handle.map { $0.hasPrefix("@") ? $0 : "@" + $0 } ?? a.name }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.m) {
                chip
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Space.s) {
                        Text(platform.label).font(.gmfBody.weight(.semibold))
                        if soon { Pill(text: "Soon", tone: .mute) }
                    }
                    subtitle
                }
                Spacer(minLength: Space.m)
                action
            }
            if accounts.count > 1 || (connected && model.accountMismatch?.platform == platform) || accounts.contains(where: { model.issue($0) != nil }) {
                ForEach(accounts) { a in accountRow(a) }
            }
        }
        .padding(Space.l)
        .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(connected ? platform.tint.opacity(0.06) : Brand.paper))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(connected ? platform.tint.opacity(0.4) : (hovering ? platform.tint.opacity(0.35) : Brand.line)))
        .shadow(color: platform.tint.opacity(hovering && !soon ? 0.22 : 0), radius: 14, y: 4)
        .offset(y: hovering && !soon && !reduce ? -2 : 0)
        .animation(.easeOut(duration: 0.18), value: hovering)
        .onHover { hovering = $0 }
        .riseIn(delay)
        .task { ready = await model.platformReady(platform) }
        .onChange(of: connected) { _, now in
            guard now, !reduce, !still else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.45)) { pop = true }
            bursting = true; burstT = 0
            withAnimation(.easeOut(duration: 0.9)) { burstT = 1 }
            Task { try? await Task.sleep(for: .milliseconds(180)); withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { pop = false } }
            Task { try? await Task.sleep(for: .milliseconds(1000)); bursting = false }
        }
    }

    private var chip: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [platform.tint.opacity(0.5), .clear], center: .center, startRadius: 0, endRadius: 40))
                .frame(width: 84, height: 84).scaleEffect(0.6 + burstT * 0.8).opacity(bursting ? 1 - burstT : 0)
            RoundedRectangle(cornerRadius: 10 + burstT * 8, style: .continuous).stroke(platform.tint, lineWidth: 2)
                .frame(width: 40 + burstT * 24, height: 40 + burstT * 24).opacity(bursting ? 0.8 * (1 - burstT) : 0)
            PlatformChip(platform: platform, size: 40, busy: connecting)
                .scaleEffect(pop ? 1.08 : 1)
        }
        .frame(width: 40, height: 40)
        .opacity(soon ? 0.6 : 1)
    }

    /// One account of the platform: its name, Disconnect, and the research-sign-in mismatch choice when it has one.
    private func accountRow(_ a: Account) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Text(display(a)).font(.gmfCallout.weight(.medium)).lineLimit(1)
                Spacer(minLength: Space.m)
                if accounts.count > 1 { Button("Disconnect") { model.disconnect(a) }.buttonStyle(.gmf(.secondary)) }
            }
            if let issue = model.issue(a), model.accountMismatch?.accountID != a.id {
                HStack(spacing: Space.s) {
                    Circle().fill(Brand.coral).frame(width: 7, height: 7)
                    Text(issue.message).font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Space.s)
                    Button(issue.action) { fix(issue, a) }.buttonStyle(.gmf(.secondary)).fixedSize()
                }
            }
            if let m = model.accountMismatch, m.accountID == a.id {
                Text(m.message).font(.gmfCallout).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.s) {
                    Button(m.useButton) { model.useConnectedAccountForBoth(a) }.buttonStyle(.gmf(.primary)).fixedSize()
                    Button("Try again") { model.retryConnect(a) }.buttonStyle(.gmf(.secondary)).fixedSize()
                }
            }
        }
    }

    private func fix(_ issue: AccountIssue, _ a: Account) {
        switch issue {
        case .reconnect: model.connect(platform)
        case .researchSignIn: model.research.signIn(a)
        case .mismatch: model.useConnectedAccountForBoth(a)
        }
    }

    @ViewBuilder private var subtitle: some View {
        if connected {
            HStack(spacing: 6) {
                AnimatedCheck(tint: platform.tint)
                Text(connectedText).font(.gmfCallout).foregroundStyle(platform.tint)
            }
        } else {
            Text(connecting ? "Waiting for \(platform.label)" : platform.blurb).font(.gmfCallout).foregroundStyle(Brand.muted)
        }
    }

    private var connectedText: String {
        if accounts.count > 1 { return "\(accounts.count) accounts connected" }
        return accounts.first.map { "Connected as \(display($0))" } ?? "Connected"
    }

    @ViewBuilder private var action: some View {
        if let only = accounts.first, accounts.count == 1 {
            HStack(spacing: Space.s) {
                Button("Add another") { model.connect(platform) }.buttonStyle(.gmf(.secondary)).fixedSize().disabled(connecting)
                Button("Disconnect") { model.disconnect(only) }.buttonStyle(.gmf(.secondary)).fixedSize()
            }
        } else if connected {
            Button("Add another") { model.connect(platform) }.buttonStyle(.gmf(.secondary)).fixedSize().disabled(connecting)
        } else {
            Button { model.connect(platform) } label: {
                HStack(spacing: 6) {
                    PlatformGlyph(platform: platform).frame(width: 14, height: 14).foregroundStyle(platform.tint)
                    Text("Connect")
                }
            }
            .buttonStyle(.gmf(.secondary)).fixedSize()
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(platform.tint.opacity(0.45)))
            .disabled(ready == false || connecting)
        }
    }
}

/// A check that draws itself in when it appears.
struct AnimatedCheck: View {
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    @State private var drawn = false

    var body: some View {
        CheckShape()
            .trim(from: 0, to: drawn || still ? 1 : 0)
            .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .frame(width: 12, height: 12)
            .opacity(drawn || still || !reduce ? 1 : 0)
            .onAppear {
                if reduce { drawn = true } else { withAnimation(.easeOut(duration: 0.45).delay(0.1)) { drawn = true } }
            }
    }
}

/// TikTok: "To my drafts" (default) or "Post publicly", and who can see a public post.
struct TikTokModePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Picker("TikTok posts", selection: Binding(
                get: { _ = model.accountsTick; return model.accountStore.config().tiktokPostsPublicly },
                set: { v in model.updateAccounts { $0.tiktokPostsPublicly = v } })) {
                Text("To my drafts").tag(false)
                Text("Post publicly").tag(true)
            }
            .pickerStyle(.segmented)
            if model.accountStore.config().tiktokPostsPublicly {
                Picker("Privacy", selection: Binding(
                    get: { _ = model.accountsTick; return model.accountStore.config().tiktokPrivacy },
                    set: { v in model.updateAccounts { $0.tiktokPrivacy = v } })) {
                    ForEach(TikTokPoster.privacyLabels, id: \.id) { Text($0.label).tag($0.id) }
                }
                .pickerStyle(.segmented)
                Text("TikTok only allows Everyone after it has approved GrowMyFeed. Until then posts are visible to you only.")
                    .font(.gmfCaption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
