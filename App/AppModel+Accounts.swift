import Foundation

/// The account the app is in, and what it shows.
extension AppModel {
    /// The drafts of the active account. A draft without an account belongs to the first one. With no accounts, all drafts.
    var scopedDrafts: [Draft] {
        _ = accountsTick
        // A platform with no account shows nothing: no posts, no badge, no "to swipe" count.
        if platformEmpty { return [] }
        guard let active = accountStore.activeAccount()?.id else { return drafts }
        let first = accountStore.accounts().first?.id
        return drafts.filter { ($0.accountID ?? first) == active }
    }

    /// The platform the sidebar shows and the theme follows.
    var shownPlatform: PostPlatform {
        _ = accountsTick
        return switcherPlatform ?? accountStore.activeAccount()?.platform ?? .instagram
    }

    /// The shown platform has no account: the content must not show another account's posts.
    var platformEmpty: Bool { switcherPlatform != nil && accounts(on: shownPlatform).isEmpty }

    func selectPlatform(_ p: PostPlatform) {
        if let first = accounts(on: p).first {
            if accountStore.activeAccount()?.platform != p { activeAccountID = first.id }
            switcherPlatform = nil
        } else {
            switcherPlatform = p
        }
    }

    func selectAccount(_ a: Account) {
        activeAccountID = a.id
        switcherPlatform = nil
    }

    func issue(_ a: Account) -> AccountIssue? { _ = accountsTick; return accountStore.issue(a) }

    /// True when Settings should show a red dot.
    var needsAttention: Bool {
        _ = accountsTick
        return !accountStore.accountsNeedingAttention().isEmpty || accountMismatch != nil
    }
}
