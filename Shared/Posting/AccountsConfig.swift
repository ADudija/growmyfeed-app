import Foundation

/// One connected (or research-only) account. Tokens are in secrets under "<platform>.<id>.token"; the id is also the
/// identifier of the account's own research browser data store, so it is always a UUID string.
public struct Account: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var platform: PostPlatform
    /// The account name on the platform, when known.
    public var handle: String?
    /// What the app shows: the handle, else the platform name.
    public var name: String
    public var avatarURL: String?
    /// Signed in to the site in this account's own hidden browser, used to read trends (never to post).
    public var researchSignedIn: Bool
    /// The name read from the research browser; only used to notice a sign-in that landed on another account.
    public var researchHandle: String?
    /// The platform's id of the user, from the token; one account per platform user.
    public var platformUserID: String?

    public init(id: String = UUID().uuidString, platform: PostPlatform, handle: String? = nil, name: String? = nil, avatarURL: String? = nil,
                researchSignedIn: Bool = false, researchHandle: String? = nil, platformUserID: String? = nil) {
        self.id = id; self.platform = platform; self.handle = handle
        self.name = name ?? handle ?? platform.label
        self.avatarURL = avatarURL; self.researchSignedIn = researchSignedIn
        self.researchHandle = researchHandle; self.platformUserID = platformUserID
    }

    /// The secrets key of this account's token.
    public var tokenKey: String { Account.tokenKey(platform, id) }
    public static func tokenKey(_ p: PostPlatform, _ id: String) -> String { "\(p.rawValue).\(id).token" }
    /// The key used before there were several accounts per platform.
    public static func legacyTokenKey(_ p: PostPlatform) -> String { "\(p.rawValue).token" }

    /// The id the one-per-platform account of earlier versions gets: the identifier of its existing browser data store, so
    /// the research sign-in stays.
    public static func legacyID(_ p: PostPlatform) -> String {
        switch p {
        case .instagram: return "6D1A4C52-0B7E-4F0A-9C55-1A6E2B7F3D01"
        case .tiktok: return "6D1A4C52-0B7E-4F0A-9C55-1A6E2B7F3D02"
        }
    }
}

/// Settings that are not secret. Lives in accounts.json in the store root so the app and the `gmf` agent tool both read it.
/// Tokens are in the Keychain.
public struct AccountsConfig: Codable, Equatable, Sendable {
    public var accounts: [Account] = []
    /// The account the app is "in"; nil means the first one.
    public var activeAccountID: String?
    /// TikTok privacy level for direct posts. Only the user changes it; SELF_ONLY until they pick.
    public var tiktokPrivacy: String = "SELF_ONLY"
    /// TikTok: false sends the post to the user's TikTok drafts (default); true posts it directly.
    public var tiktokPostsPublicly: Bool = false
    /// Platforms whose one-per-platform data was moved into an account. After that an old token key is only deleted.
    public var migratedV2: [String] = []
    /// Before several accounts per platform: account names by platform. Only read by the migration, which empties it.
    public var legacyHandles: [String: String] = [:]
    /// Before several accounts per platform: research browser sign-ins by platform. Only read by the migration, which empties it.
    public var legacyBrowser: [String: BrowserAccount] = [:]
    /// Each account's own feed (about, voice, pictures), by account id.
    public var feeds: [String: AccountFeed] = [:]
    public init() {}

    enum CodingKeys: String, CodingKey {
        case accounts, activeAccountID, tiktokPrivacy, tiktokPostsPublicly, migratedV2, feeds
        case legacyHandles = "handles", legacyBrowser = "browser"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try c.decodeIfPresent([Account].self, forKey: .accounts) ?? []
        activeAccountID = try c.decodeIfPresent(String.self, forKey: .activeAccountID)
        tiktokPrivacy = try c.decodeIfPresent(String.self, forKey: .tiktokPrivacy) ?? "SELF_ONLY"
        tiktokPostsPublicly = try c.decodeIfPresent(Bool.self, forKey: .tiktokPostsPublicly) ?? false
        migratedV2 = try c.decodeIfPresent([String].self, forKey: .migratedV2) ?? []
        legacyHandles = try c.decodeIfPresent([String: String].self, forKey: .legacyHandles) ?? [:]
        legacyBrowser = try c.decodeIfPresent([String: BrowserAccount].self, forKey: .legacyBrowser) ?? [:]
        feeds = try c.decodeIfPresent([String: AccountFeed].self, forKey: .feeds) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(accounts, forKey: .accounts)
        try c.encodeIfPresent(activeAccountID, forKey: .activeAccountID)
        try c.encode(tiktokPrivacy, forKey: .tiktokPrivacy)
        try c.encode(tiktokPostsPublicly, forKey: .tiktokPostsPublicly)
        if !migratedV2.isEmpty { try c.encode(migratedV2, forKey: .migratedV2) }
        if !legacyHandles.isEmpty { try c.encode(legacyHandles, forKey: .legacyHandles) }
        if !legacyBrowser.isEmpty { try c.encode(legacyBrowser, forKey: .legacyBrowser) }
        if !feeds.isEmpty { try c.encode(feeds, forKey: .feeds) }
    }
}

/// The old per-platform research sign-in record. Kept to read old files.
public struct BrowserAccount: Codable, Equatable, Sendable {
    public var signedIn: Bool
    public var handle: String?
    public init(signedIn: Bool, handle: String? = nil) { self.signedIn = signedIn; self.handle = handle }
}

public struct OAuthToken: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var userID: String
    /// When this token was issued or last refreshed; nil for tokens saved before this was recorded.
    public var issuedAt: Date?
    public init(accessToken: String, refreshToken: String? = nil, expiresAt: Date? = nil, userID: String, issuedAt: Date? = nil) {
        self.accessToken = accessToken; self.refreshToken = refreshToken; self.expiresAt = expiresAt; self.userID = userID; self.issuedAt = issuedAt
    }
    public func isExpiring(now: Date = Date(), within s: TimeInterval = 300) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) < s
    }
}

/// Reads and writes the account settings and the Keychain items.
public struct AccountStore: Sendable {
    public let root: URL
    public let secrets: SecretStore

    public init(root: URL, secrets: SecretStore = KeychainStore()) { self.root = root; self.secrets = secrets }

    var file: URL { root.appendingPathComponent("accounts.json") }

    public func config() -> AccountsConfig {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(AccountsConfig.self, from: $0) } ?? AccountsConfig()
    }

    public func save(_ c: AccountsConfig) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(c).write(to: file, options: .atomic)
    }

    // MARK: Reading

    public func accounts() -> [Account] { config().accounts }
    public func accounts(on p: PostPlatform) -> [Account] { accounts().filter { $0.platform == p } }
    public func account(_ id: String?) -> Account? { id.flatMap { id in accounts().first { $0.id == id } } }

    /// The account the app is in: the saved one, else the first.
    public func activeAccount() -> Account? {
        let c = config()
        return c.activeAccountID.flatMap { id in c.accounts.first { $0.id == id } } ?? c.accounts.first
    }

    public func token(_ a: Account) -> OAuthToken? {
        secrets.get(a.tokenKey).flatMap { try? JSONDecoder().decode(OAuthToken.self, from: Data($0.utf8)) }
    }

    public func setToken(_ t: OAuthToken?, for a: Account) throws {
        let s = try t.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try secrets.set(s, for: a.tokenKey)
    }

    public func isConnected(_ a: Account) -> Bool { token(a) != nil }
    /// Accounts that can post (have a token).
    public func connectedAccounts() -> [Account] { accounts().filter { isConnected($0) } }
    /// Any account of this platform can post.
    public func isConnected(_ p: PostPlatform) -> Bool { accounts(on: p).contains { isConnected($0) } }

    /// Any account of this platform has a research sign-in.
    public func isSignedIn(_ p: PostPlatform) -> Bool { researchAccount(p) != nil }

    /// The account whose research browser reads trends for a platform: the active one when signed in, else the first signed in.
    public func researchAccount(_ p: PostPlatform) -> Account? {
        let list = accounts(on: p).filter(\.researchSignedIn)
        if let a = activeAccount(), let hit = list.first(where: { $0.id == a.id }) { return hit }
        return list.first
    }

    /// The account a draft is posted from on a platform: `override` or the draft's own account when it is on that platform.
    /// An account that no longer exists gives nil (not connected), never another account. Only a draft without an account, or
    /// one whose account is on another platform, falls back to the active account of the platform, else the first that can post.
    public func account(for draft: Draft, on p: PostPlatform, override id: String? = nil) -> Account? {
        let all = accounts()
        let list = all.filter { $0.platform == p }
        for wanted in [id, draft.accountID] {
            guard let wanted, !wanted.isEmpty else { continue }
            guard let known = all.first(where: { $0.id == wanted }) else { return nil }
            if known.platform == p { return known }
        }
        let active = activeAccount()
        return list.first { $0.id == active?.id && isConnected($0) } ?? list.first { isConnected($0) } ?? list.first
    }

    /// The account an old or new draft belongs to: its own, else the one for its single platform, else the first.
    public func owner(of draft: Draft) -> Account? {
        if let a = account(draft.accountID) { return a }
        let wanted = (draft.platforms ?? []).compactMap { PostPlatform(name: $0) }
        if wanted.count == 1, let a = account(for: draft, on: wanted[0]) { return a }
        return connectedAccounts().first ?? accounts().first
    }

    // MARK: Writing

    public func setActive(_ id: String?) throws {
        var c = config()
        c.activeAccountID = id.flatMap { id in c.accounts.contains { $0.id == id } ? id : nil }
        try save(c)
    }

    /// Saves a fresh sign-in as an account. The same platform user never gets two accounts: that account's token is replaced.
    /// `adopting` names a prepared account (its research browser is already signed in) to fill in; with none, a platform's
    /// account that has no token yet (research only) is filled in.
    @discardableResult
    public func addAccount(_ p: PostPlatform, token: OAuthToken, handle: String? = nil, adopting id: String? = nil) throws -> Account {
        var c = config()
        let index = c.accounts.firstIndex { !token.userID.isEmpty && $0.platform == p && $0.platformUserID == token.userID }
            ?? c.accounts.firstIndex { $0.platform == p && $0.id == id }
            ?? (id == nil ? c.accounts.firstIndex { $0.platform == p && !isConnected($0) } : nil)
        var account = index.map { c.accounts[$0] } ?? Account(id: id ?? UUID().uuidString, platform: p)
        account.platformUserID = token.userID
        account.handle = handle
        account.name = handle ?? p.label
        try setToken(token, for: account)
        setNeedsReconnect(account, false)
        if let index { c.accounts[index] = account } else { c.accounts.append(account) }
        if c.activeAccountID == nil { c.activeAccountID = account.id }
        try save(c)
        return account
    }

    public func setBrowserSignIn(_ id: String, signedIn: Bool, handle: String? = nil) throws {
        var c = config()
        guard let i = c.accounts.firstIndex(where: { $0.id == id }) else { return }
        c.accounts[i].researchSignedIn = signedIn
        c.accounts[i].researchHandle = signedIn ? (handle ?? c.accounts[i].researchHandle) : nil
        try save(c)
    }

    /// Adds a research-only account (no token yet) so its browser sign-in has somewhere to be recorded.
    @discardableResult
    public func addResearchAccount(_ p: PostPlatform, id: String = UUID().uuidString) throws -> Account {
        var c = config()
        if let a = c.accounts.first(where: { $0.id == id }) { return a }
        let a = Account(id: id, platform: p)
        c.accounts.append(a)
        try save(c)
        return a
    }

    /// Removes one account: its token and its record. The others stay.
    public func disconnect(_ id: String) throws {
        var c = config()
        guard let a = c.accounts.first(where: { $0.id == id }) else { return }
        try setToken(nil, for: a)
        setNeedsReconnect(a, false)
        try? ScheduleVault(secrets: secrets, root: root).setLink(nil, for: a.id)
        c.accounts.removeAll { $0.id == id }
        if c.activeAccountID == id { c.activeAccountID = nil }
        c.feeds[id] = nil
        try save(c)
    }

    // MARK: Migration

    /// Moves the one-per-platform data of earlier versions into one account each (its id is the old browser store's id).
    /// Safe to run any number of times, and after a failed run: the old token is deleted only after the new one is written,
    /// read back, and the account list is saved. A platform that fails is left exactly as it was and retried on the next run.
    /// Only one process migrates at a time (the app and the agent tool can start together); the other skips and the data is
    /// read again inside the lock.
    public func migrate() {
        guard let lock = PostLock.acquire(root: root, id: "migrate") else { return }
        defer { lock.release() }
        for p in PostPlatform.allCases { migrate(p) }
    }

    private func migrate(_ p: PostPlatform) {
        let oldKey = Account.legacyTokenKey(p)
        let id = Account.legacyID(p)
        let newKey = Account.tokenKey(p, id)
        var c = config()
        let oldToken = secrets.get(oldKey)
        let handle = c.legacyHandles[p.rawValue]
        let browser = c.legacyBrowser[p.rawValue]
        // Already moved: a leftover old token is only deleted. It never brings back an account the user disconnected.
        if c.migratedV2.contains(p.rawValue) {
            if oldToken != nil { try? secrets.set(nil, for: oldKey) }
            return
        }
        guard oldToken != nil || handle != nil || browser != nil else { return }
        let exists = c.accounts.contains { $0.id == id }

        // 1. The new token first (never over a newer one already there). A failure here changes nothing.
        if let oldToken, !(exists && secrets.get(newKey) != nil) {
            do { try secrets.set(oldToken, for: newKey) } catch { return }
            guard secrets.get(newKey) == oldToken else { return }
        }
        // 2. The account in the list, and the old per-platform records gone from the file.
        if !exists {
            var a = Account(id: id, platform: p, handle: handle, researchSignedIn: browser?.signedIn ?? false, researchHandle: browser?.handle)
            if let oldToken, let t = try? JSONDecoder().decode(OAuthToken.self, from: Data(oldToken.utf8)) { a.platformUserID = t.userID }
            c.accounts.append(a)
        }
        c.legacyHandles[p.rawValue] = nil
        c.legacyBrowser[p.rawValue] = nil
        c.migratedV2.append(p.rawValue)
        if c.activeAccountID == nil, let first = c.accounts.first { c.activeAccountID = first.id }
        do { try save(c) } catch { return }
        // 3. Only now the old token goes. If this fails, the next run removes it (the new copy is already in place).
        if oldToken != nil { try? secrets.set(nil, for: oldKey) }
    }
}
