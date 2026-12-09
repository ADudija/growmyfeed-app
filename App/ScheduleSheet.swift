import SwiftUI

/// "Posts even if your Mac is off", with a cloud icon. Shown on scheduled posts that are also held by the server.
struct OffMacBadge: View {
    var compact = false
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "cloud.fill").font(.system(size: compact ? 10 : 11))
            Text(compact ? "Posts with Mac off" : "Posts even if your Mac is off").font(.gmfCaption.weight(.semibold)).lineLimit(1)
        }
        .foregroundStyle(Brand.green)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(Brand.green.opacity(0.14)))
        .help("Posts even if your Mac is off")
    }
}

/// Plan a post: when, which account, direct or drafts, and who can see it.
struct ScheduleSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    let draft: Draft
    let close: () -> Void
    @State private var when: Date
    @State private var accountID: String?
    @State private var mode: ScheduleMode
    @State private var visibility: ScheduleVisibility
    @State private var appeared = false

    init(draft: Draft, close: @escaping () -> Void) {
        self.draft = draft
        self.close = close
        let cal = Calendar.current
        let now = Date()
        let start = draft.scheduled.flatMap { $0 > now ? $0 : nil }
            ?? cal.date(bySettingHour: 18, minute: 0, second: 0, of: now).flatMap { $0 > now ? $0 : nil }
            ?? now.addingTimeInterval(3600)
        _when = State(initialValue: start)
        _accountID = State(initialValue: draft.scheduleOptions?.accountID ?? draft.accountID)
        _mode = State(initialValue: draft.scheduleOptions?.mode ?? .direct)
        _visibility = State(initialValue: draft.scheduleOptions?.visibility ?? .public)
    }

    private var accounts: [Account] { model.connectedAccounts }
    private var account: Account? { accounts.first { $0.id == accountID } ?? accounts.first }
    private var platform: PostPlatform { account?.platform ?? model.shownPlatform }
    private var theme: PlatformTheme { PlatformTheme(platform) }
    private var offMac: Bool { model.scheduler.supports(platform) }
    private var past: Bool { when < Date() }

    /// The best hour of this account's own posts; today's default (18:00) until there is enough data.
    private var bestMinutes: Int { (Insights.compute(model.scopedDrafts).bestHour ?? 18) * 60 }

    private var bestTime: Date? {
        let cal = Calendar.current
        let hit = cal.date(bySettingHour: bestMinutes / 60, minute: bestMinutes % 60, second: 0, of: when)
        return hit.flatMap { $0 > Date() ? $0 : cal.date(byAdding: .day, value: 1, to: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            header
            section("When") { whenFields }
            section("Account") { accountRow }
            if platform == .tiktok {
                section("Post as") {
                    Picker("Post as", selection: $mode.animation(.snappy)) {
                        ForEach(ScheduleMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                section("Who can see it") {
                    Picker("Who can see it", selection: $visibility) {
                        ForEach(ScheduleVisibility.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .disabled(mode == .drafts)
                    .opacity(mode == .drafts ? 0.45 : 1)
                    if mode == .drafts { Text("Drafts stay private until you publish them in TikTok.").font(.gmfCaption).foregroundStyle(Brand.muted) }
                }
            }
            footnote
            HStack(spacing: Space.s) {
                Button { save() } label: { Text(draft.scheduled == nil ? "Schedule" : "Save").frame(maxWidth: .infinity) }
                    .buttonStyle(.gmf(.primary)).disabled(account == nil || past)
                Button("Cancel", action: close).buttonStyle(.gmf(.secondary)).keyboardShortcut(.cancelAction)
            }
        }
        .padding(Space.xl)
        .frame(width: 420)
        .background(ZStack { Brand.win; theme.glow })
        .animation(.snappy(duration: 0.3), value: platform)
        .opacity(appeared || reduce ? 1 : 0)
        .offset(y: appeared || reduce ? 0 : 10)
        .onAppear { withAnimation(.spring(duration: 0.4)) { appeared = true } }
    }

    private var header: some View {
        HStack(spacing: Space.m) {
            PlatformChip(platform: platform, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Eyebrow(draft.scheduled == nil ? "Schedule" : "Edit schedule", color: theme.accent)
                Text(draft.title).font(.gmfHeadline).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    private var whenFields: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.m) {
                DatePicker("Day", selection: $when, in: Date()..., displayedComponents: .date).labelsHidden()
                DatePicker("Time", selection: $when, displayedComponents: .hourAndMinute).labelsHidden()
                Spacer(minLength: 0)
            }
            if let best = bestTime {
                Button { withAnimation(.snappy) { when = best } } label: {
                    Label("Best time · \(best.formatted(.dateTime.weekday(.abbreviated).hour().minute()))", systemImage: "sparkles")
                        .font(.gmfCaption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .foregroundStyle(theme.accent)
                        .background(Capsule().fill(theme.accent.opacity(0.14)))
                        .overlay(Capsule().stroke(theme.accent.opacity(0.4)))
                }
                .buttonStyle(.plain)
                .help(Insights.compute(model.scopedDrafts).hasPatterns ? "When your posts get the most views" : "A good default: evenings do well")
            }
            if past {
                Label("That time has passed. Pick a later one.", systemImage: "exclamationmark.circle.fill")
                    .font(.gmfCallout).foregroundStyle(Brand.amber)
            }
        }
    }

    @ViewBuilder private var accountRow: some View {
        if accounts.isEmpty {
            Text("Connect TikTok or Instagram in Settings first.").font(.gmfCallout).foregroundStyle(Brand.amber)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(accounts) { a in accountChip(a) }
            }
        }
    }

    private func accountChip(_ a: Account) -> some View {
        let on = a.id == account?.id
        return Button { withAnimation(.snappy(duration: 0.2)) { accountID = a.id } } label: {
            HStack(spacing: Space.s) {
                PlatformChip(platform: a.platform, size: 26)
                Text(a.handle.map { $0.hasPrefix("@") ? $0 : "@" + $0 } ?? a.name).font(.gmfCallout.weight(.semibold))
                Spacer(minLength: 0)
                if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(a.platform.tint) }
            }
            .padding(.horizontal, Space.s).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(on ? a.platform.tint.opacity(0.12) : Brand.surface1))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? a.platform.tint.opacity(0.6) : Brand.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var footnote: some View {
        if offMac { OffMacBadge() }
        else {
            HStack(spacing: Space.s) {
                Image(systemName: "bell.fill").foregroundStyle(Brand.muted)
                Text("You get a reminder on this Mac.").font(.gmfCaption).foregroundStyle(Brand.muted)
            }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Space.s) { Eyebrow(title); content() }
    }

    private func save() {
        model.schedule(draft, at: when, options: ScheduleOptions(accountID: account?.id, mode: platform == .tiktok ? mode : .direct,
                                                                  visibility: platform == .tiktok ? visibility : .public))
        close()
    }
}
