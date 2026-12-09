import Foundation

/// Why an account needs the user's attention. The sidebar shows a dot on Settings; Settings › Accounts says which.
public enum AccountIssue: Equatable, Sendable {
    /// The posting token ran out and cannot be renewed: connect again.
    case reconnect
    /// Not signed in to the research browser, so trends and what works are missing.
    case researchSignIn
    /// The research sign-in and the posting connection are different accounts.
    case mismatch

    public var message: String {
        switch self {
        case .reconnect: return "Needs reconnecting: the sign-in ran out."
        case .researchSignIn: return "Not signed in for research: trends and what works are missing."
        case .mismatch: return "Research and posting are on different accounts."
        }
    }
    public var action: String {
        switch self {
        case .reconnect: return "Reconnect"
        case .researchSignIn: return "Sign in"
        case .mismatch: return "Fix"
        }
    }
}

extension AccountStore {
    static func reconnectKey(_ id: String) -> String { "reconnect.\(id)" }

    /// The server lost the account's sign-in for scheduled posts: shows the red dot until the account signs in again.
    public func needsReconnect(_ a: Account) -> Bool { secrets.get(Self.reconnectKey(a.id)) != nil }

    public func setNeedsReconnect(_ a: Account, _ on: Bool) { try? secrets.set(on ? "1" : nil, for: Self.reconnectKey(a.id)) }

    /// The first thing wrong with a connected account, most serious first; nil when all is well.
    public func issue(_ a: Account, now: Date = Date()) -> AccountIssue? {
        guard let t = token(a) else { return nil }
        if needsReconnect(a) { return .reconnect }
        if let exp = t.expiresAt, exp < now, t.refreshToken == nil { return .reconnect }
        if AccountMismatch.detect(a) != nil { return .mismatch }
        if !a.researchSignedIn { return .researchSignIn }
        return nil
    }

    /// Every connected account that has an issue.
    public func accountsNeedingAttention(now: Date = Date()) -> [Account] {
        connectedAccounts().filter { issue($0, now: now) != nil }
    }
}
