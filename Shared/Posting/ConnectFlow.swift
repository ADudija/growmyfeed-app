import Foundation

/// The pure rules of the one-step Connect: which address is the sign-in coming back, and whether both sign-ins are one account.
public enum ConnectFlow {
    /// True when `url` is the address the server sends the browser back to for this platform.
    public static func isCallback(_ url: URL, for p: PostPlatform) -> Bool {
        guard let back = URL(string: ServerAuth.returnAddress(p)) else { return false }
        let slash = CharacterSet(charactersIn: "/")
        return url.scheme?.lowercased() == back.scheme?.lowercased()
            && url.host?.lowercased() == back.host?.lowercased()
            && url.path.trimmingCharacters(in: slash) == back.path.trimmingCharacters(in: slash)
    }

    static func normalized(_ handle: String?) -> String? {
        let h = (handle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "@")).lowercased()
        return h.isEmpty ? nil : h
    }

    /// False only when both names are known and differ. An unreadable name is not a mismatch.
    public static func sameAccount(browser: String?, posting: String?) -> Bool {
        guard let a = normalized(browser), let b = normalized(posting) else { return true }
        return a == b
    }
}

/// Research sign-in and posting connection that landed on two different accounts.
public struct AccountMismatch: Equatable, Sendable {
    public let platform: PostPlatform
    public let browser: String
    public let posting: String
    /// The account whose two sign-ins differ.
    public let accountID: String

    public init(platform: PostPlatform, browser: String, posting: String, accountID: String = "") {
        self.platform = platform; self.browser = browser; self.posting = posting; self.accountID = accountID
    }

    public static func detect(_ account: Account) -> AccountMismatch? {
        guard let a = account.researchHandle, let b = account.handle, !ConnectFlow.sameAccount(browser: a, posting: b) else { return nil }
        return AccountMismatch(platform: account.platform, browser: a, posting: b, accountID: account.id)
    }

    public var message: String { "You're signed in as \(display(browser)) for research but connected \(display(posting)) for posting. Use one account." }
    public var useButton: String { "Use \(display(posting)) for both" }
    private func display(_ h: String) -> String { h.hasPrefix("@") ? h : "@" + h }
}

/// Which platforms have a Connect running, so a second click on the same one is refused.
public struct ConnectLock: Equatable, Sendable {
    private var running: Set<PostPlatform> = []
    public init() {}
    public func contains(_ p: PostPlatform) -> Bool { running.contains(p) }
    /// False when Connect is already running for this platform.
    public mutating func begin(_ p: PostPlatform) -> Bool { running.insert(p).inserted }
    public mutating func end(_ p: PostPlatform) { running.remove(p) }
}
