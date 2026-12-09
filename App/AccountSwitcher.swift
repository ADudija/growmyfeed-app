import SwiftUI

/// Top of the sidebar: pick the platform, then the account on it.
struct AccountSwitcher: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let p = model.shownPlatform
        VStack(spacing: Space.s) {
            PlatformToggle(selected: p) { model.selectPlatform($0) }
            if let account = shownAccount(p) {
                accountMenu(account, p)
            } else {
                ConnectCard(platform: p) { model.connect(p) }
            }
        }
    }

    private func shownAccount(_ p: PostPlatform) -> Account? {
        let list = model.accounts(on: p)
        return list.first { $0.id == model.activeAccountID } ?? list.first
    }

    private func accountMenu(_ active: Account, _ p: PostPlatform) -> some View {
        Menu {
            ForEach(model.accounts(on: p)) { a in
                Button { model.selectAccount(a) } label: {
                    if a.id == active.id { Label(AccountCardLabel.name(a), systemImage: "checkmark") } else { Text(AccountCardLabel.name(a)) }
                }
            }
            Divider()
            Button("Add account") { model.connect(p) }
        } label: {
            AccountCardLabel(account: active, showsChevron: true)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .buttonStyle(.plain)
        .help("Switch account")
    }
}

/// Instagram | TikTok with a highlight that slides to the picked one.
struct PlatformToggle: View {
    let selected: PostPlatform
    var onPick: (PostPlatform) -> Void = { _ in }
    @Environment(\.platformTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still
    @Namespace private var slide

    var body: some View {
        HStack(spacing: 0) {
            ForEach(PostPlatform.allCases, id: \.self) { p in
                Button { onPick(p) } label: {
                    HStack(spacing: 6) {
                        PlatformGlyph(platform: p).frame(width: 14, height: 14)
                        Text(p.label).font(.gmfCallout.weight(.medium))
                    }
                    .frame(maxWidth: .infinity).frame(height: 28)
                    .foregroundStyle(p == selected ? Brand.text : Brand.muted)
                    .background {
                        if p == selected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(theme.accent.opacity(0.22))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(theme.accent.opacity(0.35)))
                                .matchedGeometryEffect(id: "highlight", in: slide)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(p.label)
                .accessibilityAddTraits(p == selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.05)))
        .animation(reduce || still ? nil : .spring(response: 0.38, dampingFraction: 0.8), value: selected)
    }
}

/// The account card: platform chip, @handle, platform. Border and fill follow the theme.
struct AccountCardLabel: View {
    let account: Account
    var showsChevron = false
    @Environment(\.platformTheme) private var theme

    static func name(_ a: Account) -> String {
        a.handle.map { $0.hasPrefix("@") ? $0 : "@" + $0 } ?? a.name
    }

    var body: some View {
        HStack(spacing: Space.m) {
            PlatformChip(platform: account.platform, size: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(Self.name(account)).font(.gmfCallout.weight(.semibold)).foregroundStyle(Brand.text).lineLimit(1)
                Text(account.platform.label).font(.gmfCaption).foregroundStyle(Brand.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if showsChevron { Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Brand.muted) }
        }
        .padding(Space.s)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.accent.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.accent.opacity(0.25)))
        .contentShape(Rectangle())
    }
}

/// A platform with no account yet: one button in the card's place.
struct ConnectCard: View {
    let platform: PostPlatform
    let action: () -> Void
    @Environment(\.platformTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.m) {
                PlatformChip(platform: platform, size: 32)
                Text("Connect \(platform.label)").font(.gmfCallout.weight(.semibold)).foregroundStyle(Brand.text)
                Spacer(minLength: 0)
                Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(Brand.muted)
            }
            .padding(Space.s)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.accent.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.accent.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Shown in place of Today, Posts and Calendar when the picked platform has no account yet.
struct PlatformConnectPanel: View {
    @Environment(AppModel.self) private var model
    let platform: PostPlatform

    private var other: PostPlatform? {
        PostPlatform.allCases.first { $0 != platform && !model.accounts(on: $0).isEmpty }
    }

    var body: some View {
        VStack(spacing: Space.l) {
            FloatingChip(platform: platform, size: 72, delay: 0)
            VStack(spacing: Space.xs) {
                Text("Connect your \(platform.label)").font(.gmfTitle)
                Text(platform == .tiktok
                     ? "Make, plan and post TikTok slideshows from here. Your posts, numbers and calendar show up once it's connected."
                     : "Make, plan and post Instagram carousels from here. Your posts, numbers and calendar show up once it's connected.")
                    .font(.gmfBody).foregroundStyle(Brand.muted).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
            Button { model.connect(platform) } label: { Text("Connect \(platform.label)") }
                .buttonStyle(.gmf(.primary)).fixedSize()
            if let other {
                HStack(spacing: Space.xs) {
                    Text("Your \(other.label) posts are one click away").font(.gmfCallout).foregroundStyle(Brand.muted)
                    Button("Back to \(other.label)") { model.selectPlatform(other) }.buttonStyle(.gmf(.plain)).fixedSize()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
