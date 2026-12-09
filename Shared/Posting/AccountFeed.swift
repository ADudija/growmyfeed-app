import Foundation

/// What one account's feed is about: what the agent reads before it makes posts for that account, and where its pictures
/// come from. Lives in accounts.json under the account's id, so the app and the `gmf` agent tool both read it.
public struct AccountFeed: Codable, Equatable, Sendable {
    public var about: String
    public var voices: [String]
    public var imageFolderPath: String?
    /// Security-scoped bookmark of the folder (the app only; the agent tool reads the path).
    public var imageFolderBookmark: Data?
    public var language: String
    /// "Make posts every morning" is on for this account.
    public var morningPosts: Bool
    /// When the morning posts for this account were last asked for.
    public var lastMorningRun: Date?

    public init(about: String = "", voices: [String] = [], imageFolderPath: String? = nil, imageFolderBookmark: Data? = nil,
                language: String = "English", morningPosts: Bool = false, lastMorningRun: Date? = nil) {
        self.about = about; self.voices = voices; self.imageFolderPath = imageFolderPath
        self.imageFolderBookmark = imageFolderBookmark; self.language = language
        self.morningPosts = morningPosts; self.lastMorningRun = lastMorningRun
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        about = try c.decodeIfPresent(String.self, forKey: .about) ?? ""
        voices = try c.decodeIfPresent([String].self, forKey: .voices) ?? []
        imageFolderPath = try c.decodeIfPresent(String.self, forKey: .imageFolderPath)
        imageFolderBookmark = try c.decodeIfPresent(Data.self, forKey: .imageFolderBookmark)
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "English"
        morningPosts = try c.decodeIfPresent(Bool.self, forKey: .morningPosts) ?? false
        lastMorningRun = try c.decodeIfPresent(Date.self, forKey: .lastMorningRun)
    }

    /// The values the app had before every account had its own: one brief and one folder for the whole app.
    public static func legacy(root: URL, imageFolderPath: String?, imageFolderBookmark: Data? = nil) -> AccountFeed {
        let brief = FeedBrief.load(from: root)
        return AccountFeed(about: brief?.about ?? "", voices: brief?.voice ?? [], imageFolderPath: imageFolderPath.flatMap { $0.isEmpty ? nil : $0 },
                           imageFolderBookmark: imageFolderBookmark, language: brief?.language ?? "English")
    }

    /// The brief the agent reads for this account: the feed, and the one platform the account is on.
    public func brief(for account: Account?) -> FeedBrief {
        FeedBrief(about: about, voice: voices, platforms: account.map { [$0.platform.label] } ?? ["Instagram", "TikTok"], language: language)
    }

    /// Takes the brief's words back in, keeping the folder and the morning switch.
    public mutating func apply(_ brief: FeedBrief) {
        about = brief.about; voices = brief.voice; language = brief.language
    }
}

extension AccountStore {
    /// The feed of an account; an account without one has an empty feed.
    public func feed(_ id: String) -> AccountFeed { config().feeds[id] ?? AccountFeed() }

    public func setFeed(_ feed: AccountFeed, for id: String) throws {
        var c = config()
        guard c.accounts.contains(where: { $0.id == id }) else { return }
        c.feeds[id] = feed
        try save(c)
    }

    /// The first time accounts have feeds, the app-wide values become every existing account's feed. After any account has a
    /// feed this does nothing, so a later account is never given another account's words by surprise (it is asked instead).
    /// Safe to run any number of times, from the app and the agent tool together.
    @discardableResult
    public func migrateFeeds(legacy: AccountFeed) -> Bool {
        guard let lock = PostLock.acquire(root: root, id: "feeds") else { return false }
        defer { lock.release() }
        var c = config()
        guard c.feeds.isEmpty, !c.accounts.isEmpty else { return false }
        for a in c.accounts { c.feeds[a.id] = legacy }
        return (try? save(c)) != nil
    }

    /// An account by its id, its @handle (with or without the @), or its name, for the agent's `account` argument.
    public func resolve(_ ref: String) -> Account? {
        let want = ref.trimmingCharacters(in: .whitespaces).lowercased()
        guard !want.isEmpty else { return nil }
        let bare = want.hasPrefix("@") ? String(want.dropFirst()) : want
        let all = accounts()
        return all.first { $0.id.lowercased() == want }
            ?? all.first { ($0.handle ?? "").lowercased().drop { $0 == "@" } == Substring(bare) }
            ?? all.first { $0.name.lowercased() == want }
    }
}
