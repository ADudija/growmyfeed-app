import Foundation

public struct PlatformResult: Sendable {
    public var platform: PostPlatform
    /// The account the post was sent from, when there was one.
    public var accountID: String?
    public var outcome: PostOutcome?
    public var error: String?
    /// The platform accepted the post (it may still be pending).
    public var ok: Bool { outcome != nil }
    /// Live: accepted and not waiting on a step in the platform's app.
    public var posted: Bool { outcome.map { !$0.pending } ?? false }
}

extension OAuthToken {
    /// Instagram long-lived tokens: refresh when a day old or within 7 days of expiring. TikTok: within an hour of expiring.
    public func needsRefresh(for p: PostPlatform, now: Date) -> Bool {
        switch p {
        case .instagram:
            if let issuedAt, now.timeIntervalSince(issuedAt) > 24 * 3600 { return true }
            return isExpiring(now: now, within: 7 * 24 * 3600)
        case .tiktok:
            return isExpiring(now: now, within: 3600)
        }
    }
}

/// Turns a draft into live posts: slides to JPEG, up to the image host, then to each connected platform.
/// Used by the app and by the agent tool, so both behave the same.
public struct PostCoordinator: Sendable {
    public let store: DraftStore
    public let accounts: AccountStore
    let transport: HTTPTransport
    let sleep: @Sendable (TimeInterval) async -> Void
    let now: @Sendable () -> Date

    public init(store: DraftStore, accounts: AccountStore, transport: HTTPTransport = URLSessionTransport(),
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store; self.accounts = accounts; self.transport = transport; self.sleep = sleep; self.now = now
    }

    public var connected: [PostPlatform] { PostPlatform.allCases.filter { accounts.isConnected($0) } }

    /// The account a draft is posted from on a platform (see AccountStore.account(for:on:override:)).
    public func account(for draft: Draft, on p: PostPlatform, override: String? = nil) -> Account? {
        accounts.account(for: draft, on: p, override: override)
    }

    public var server: ServerConfig { ServerConfig.load(root: accounts.root) }

    public func authProvider(_ p: PostPlatform) -> OAuthProvider { ServerAuth(platform: p, server: server, transport: transport, now: now) }

    /// Which platforms the server has keys for; nil when the server cannot be reached.
    public func health() async -> ServerHealth? { await ServerHealth.fetch(server, transport: transport) }

    /// Stores a fresh sign-in as a new account (or as the account of the same platform user) with its name.
    @discardableResult
    public func finishSignIn(_ p: PostPlatform, token: OAuthToken, adopting id: String? = nil) async throws -> Account {
        let handle = await authProvider(p).handle(for: token)
        return try accounts.addAccount(p, token: token, handle: handle, adopting: id)
    }

    /// The account's saved token, refreshed first when it is about to run out.
    public func freshToken(_ account: Account) async throws -> OAuthToken {
        let p = account.platform
        guard var t = accounts.token(account) else { throw PostingError.notConnected(p) }
        guard t.needsRefresh(for: p, now: now()) else { return t }
        do {
            // TikTok invalidates the old refresh token at once: first take the one the server's worker may have obtained.
            let sync = ServerScheduleService(store: store, accounts: accounts, server: server, transport: transport, now: now)
            let link = p == .tiktok ? sync.vault.link(account.id) : nil
            if link != nil, let adopted = try await sync.adoptRotatedToken(for: account) { t = adopted }
            var renewed = try await authProvider(p).refreshed(t, link: link)
            if renewed.issuedAt == nil { renewed.issuedAt = now() }
            try accounts.setToken(renewed, for: account)
            return renewed
        } catch {
            // A refresh that fails while the old token still works must not block posting.
            if let exp = t.expiresAt, exp.timeIntervalSince(now()) > 60 { return t }
            if t.expiresAt == nil { return t }
            throw error
        }
    }

    func service(_ account: Account) async throws -> PostingService {
        let t = try await freshToken(account)
        switch account.platform {
        case .instagram: return InstagramPoster(token: t, transport: transport, sleep: sleep)
        case .tiktok: return TikTokPoster(token: t, transport: transport, sleep: sleep, privacy: accounts.config().tiktokPrivacy)
        }
    }

    public func imageHost() -> ImageHost { WorkerImageHost(server: server, transport: transport) }

    /// Uploads one JPEG per slide; the addresses come back in slide order.
    public func upload(_ draft: Draft, host: ImageHost) async throws -> [URL] {
        var urls: [URL] = []
        for i in draft.slides.indices {
            let jpeg = try JPEG.data(fromImageAt: store.slidePNG(draftID: draft.id, index: i))
            urls.append(try await host.upload(jpeg, key: "\(draft.id)-\(i + 1).jpg", contentType: "image/jpeg"))
        }
        return urls
    }

    /// Posts to each platform from the draft's account on it (`accountID` picks another one). Fails per platform, never all at
    /// once, and marks the draft posted when at least one worked.
    public func post(_ draft: Draft, to platforms: [PostPlatform], tiktokMode: PostMode? = nil, automatic: Bool = false,
                     accountID: String? = nil) async -> [PlatformResult] {
        func failAll(_ message: String) -> [PlatformResult] {
            platforms.map { PlatformResult(platform: $0, outcome: nil, error: message) }
        }
        // One post per draft at a time, across the app and the agent tool process.
        guard let lock = PostLock.acquire(root: store.root, id: draft.id, now: now()) else {
            return failAll("This draft is already being posted (from GrowMyFeed or by your agent). Wait a few minutes before trying again.")
        }
        defer { lock.release() }
        // Look again now that nobody else is posting: it may have gone out a moment ago.
        let already = Set((try? store.get(draft.id))?.postedTo ?? [])
        // An agent never posts again to a platform that took the post and has not confirmed it yet.
        let waiting = automatic ? Set((try? store.get(draft.id))?.pendingPlatforms ?? []) : []
        let todo = platforms.filter { !already.contains($0.rawValue) && !waiting.contains($0.rawValue) }

        var results: [PlatformResult] = platforms.filter { already.contains($0.rawValue) }.map {
            PlatformResult(platform: $0, outcome: nil, error: "Already posted to \($0.label). Not posted again.")
        }
        results += platforms.filter { waiting.contains($0.rawValue) && !already.contains($0.rawValue) }.map {
            PlatformResult(platform: $0, outcome: nil, error: "Sent to \($0.label), still processing. Check \($0.label) before posting again. Not posted again.")
        }
        var urls: [URL] = []
        var uploadError: String?
        if !todo.isEmpty {
            do {
                for p in todo where !(account(for: draft, on: p, override: accountID).map { accounts.isConnected($0) } ?? false) { throw PostingError.notConnected(p) }
                urls = try await upload(draft, host: imageHost())
            } catch { uploadError = Redact.error(error) }
        }
        for p in todo {
            if let uploadError { results.append(PlatformResult(platform: p, outcome: nil, error: uploadError)); continue }
            guard let from = account(for: draft, on: p, override: accountID) else {
                results.append(PlatformResult(platform: p, outcome: nil, error: Redact.error(PostingError.notConnected(p)))); continue
            }
            // A draft the server also holds a job for: the server's claim decides who posts, so it never goes out twice.
            var claimed: JobCredential?
            let sched = ServerScheduleService(store: store, accounts: accounts, server: server, transport: transport, sleep: sleep, now: now)
            switch await sched.claimForManualPost(draft.id, platform: p) {
            case .free: break
            case .claimed(let c): claimed = c
            case .taken:
                results.append(PlatformResult(platform: p, accountID: from.id, outcome: nil, error: "Already being posted by your schedule. Check \(p.label) before posting again."))
                continue
            case .unreachable:
                results.append(PlatformResult(platform: p, accountID: from.id, outcome: nil, error: "Can't reach GrowMyFeed to check your scheduled post. Try again when you're online."))
                continue
            }
            do {
                let o = try await service(from).post(title: draft.title, caption: draft.caption, imageURLs: urls, mode: tiktokMode ?? (accounts.config().tiktokPostsPublicly ? .direct : .inboxDraft))
                results.append(PlatformResult(platform: p, accountID: from.id, outcome: o, error: nil))
                if let claimed { await sched.report(draft.id, claimed, outcome: o, error: nil) }
            } catch {
                results.append(PlatformResult(platform: p, accountID: from.id, outcome: nil, error: Redact.error(error)))
                if let claimed { await sched.report(draft.id, claimed, outcome: nil, error: Redact.error(error)) }
            }
        }
        let worked = results.filter(\.posted).map(\.platform.rawValue)
        let pending = results.filter { $0.ok && !$0.posted }.map(\.platform.rawValue)
        if !worked.isEmpty { try? markPosted(draft.id, to: worked) }
        if !pending.isEmpty { try? markPending(draft.id, pending) }
        recordRefs(draft.id, results)
        return results
    }

    /// Keeps the platform ids of what went out, so the numbers can be read back (see StatsFetcher).
    func recordRefs(_ id: String, _ results: [PlatformResult]) {
        let fresh = results.compactMap { r -> PostRef? in
            guard let o = r.outcome, !o.id.isEmpty else { return nil }
            return PostRef(platform: r.platform.rawValue, accountID: r.accountID, id: o.id)
        }
        guard !fresh.isEmpty, var d = try? store.get(id) else { return }
        var refs = (d.postRefs ?? []).filter { old in !fresh.contains { $0.platform == old.platform && $0.accountID == old.accountID } }
        refs += fresh
        d.postRefs = refs
        try? store.save(d)
    }

    /// Remembers platforms that took the post but have not made it live (TikTok inbox, still processing). Status stays as it is.
    public func markPending(_ id: String, _ places: [String]) throws {
        var d = try store.get(id)
        d.pendingPlatforms = Array(Set((d.pendingPlatforms ?? []) + places).subtracting(d.postedTo ?? [])).sorted()
        try store.save(d)
    }

    /// Posted: status, postedAt and where it went.
    public func markPosted(_ id: String, to places: [String]) throws {
        try store.setStatus(id, .posted)
        var d = try store.get(id)
        d.postedTo = Array(Set((d.postedTo ?? []) + places)).sorted()
        let left = Set(d.pendingPlatforms ?? []).subtracting(places)
        d.pendingPlatforms = left.isEmpty ? nil : left.sorted()
        try store.save(d)
    }
}
