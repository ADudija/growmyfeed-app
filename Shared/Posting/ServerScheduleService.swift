import Foundation

extension ScheduleVisibility {
    /// The word the server and TikTok use.
    public var tiktokLevel: String {
        switch self {
        case .public: "PUBLIC_TO_EVERYONE"
        case .friends: "MUTUAL_FOLLOW_FRIENDS"
        case .onlyMe: "SELF_ONLY"
        }
    }

    public init(tiktokLevel: String) {
        switch tiktokLevel {
        case "PUBLIC_TO_EVERYONE": self = .public
        case "MUTUAL_FOLLOW_FRIENDS": self = .friends
        default: self = .onlyMe
        }
    }
}

/// Scheduled posts that go out while the Mac is off, through GrowMyFeed's server (see server/README.md, "Scheduled posts").
/// The Mac keeps the job and account secrets in the Keychain. Posting, claiming and syncing are in ServerScheduleService+Run.swift.
public struct ServerScheduleService: ScheduleService {
    public let store: DraftStore
    public let accounts: AccountStore
    let server: ServerConfig
    let transport: HTTPTransport
    let sleep: @Sendable (TimeInterval) async -> Void
    let now: @Sendable () -> Date

    public var vault: ScheduleVault { ScheduleVault(secrets: accounts.secrets, root: accounts.root) }

    public init(store: DraftStore, accounts: AccountStore, server: ServerConfig? = nil, transport: HTTPTransport = URLSessionTransport(),
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store; self.accounts = accounts; self.server = server ?? ServerConfig.load(root: accounts.root)
        self.transport = transport; self.sleep = sleep; self.now = now
    }

    public func supports(_ platform: PostPlatform) -> Bool { true }

    // MARK: HTTP

    func send(_ method: String, _ path: String, headers: [String: String] = [:], json: [String: Any]? = nil, body: Data? = nil) async throws -> (Data, Int) {
        var h = server.licenseHeaders.merging(headers) { _, new in new }
        var payload = body
        if let json { payload = try JSONSerialization.data(withJSONObject: json); h["Content-Type"] = "application/json" }
        do { return try await transport.send(HTTP.request(server.url(path), method: method, headers: h, body: payload)) }
        catch { throw ScheduleError.unreachable }
    }

    /// The server's own sentence for a refusal.
    func refusal(_ data: Data, _ status: Int) -> ScheduleError {
        if status >= 500 || status == 0 { return .unreachable }
        return .refused((HTTP.json(data)["error"] as? String) ?? "The server refused it (\(status)).")
    }

    // MARK: Creating

    /// Hands a draft to the server: pictures first, then the job. A second submit for the same draft replaces the first job.
    public func submit(draftID: String, at: Date, options: ScheduleOptions) async throws {
        guard let account = accounts.account(options.accountID), accounts.isConnected(account) else {
            throw ScheduleError.refused("Choose a connected account.")
        }
        let platform = account.platform
        let draft = try store.get(draftID)
        if vault.job(draftID) != nil { try await cancel(draftID: draftID) }

        let coordinator = PostCoordinator(store: store, accounts: accounts, transport: transport, sleep: sleep, now: now)
        var token = try await coordinator.freshToken(account)
        // Instagram's long-lived access token is its own refresh token; the server asks Instagram who it belongs to.
        guard platform == .instagram || (token.refreshToken != nil && !token.userID.isEmpty) else { throw ScheduleError.signInAgain }

        let jobID = UUID().uuidString.lowercased()
        var keys: [String] = []
        for i in draft.slides.indices {
            let jpeg = try JPEG.data(fromImageAt: store.slidePNG(draftID: draftID, index: i))
            let name = UUID().uuidString.lowercased()
            let (data, status) = try await send("PUT", "/jobs/\(jobID)/images/\(name).jpg", headers: ["Content-Type": "image/jpeg"], body: jpeg)
            guard (200..<300).contains(status) else { throw refusal(data, status) }
            keys.append("scheduled/\(jobID)/\(name).jpg")
        }

        var collected = false
        while true {
            var headers: [String: String] = [:]
            if let link = vault.link(account.id) { headers["X-Account-Secret"] = link.secret }
            var body: [String: Any] = [
                "jobID": jobID, "platform": platform.rawValue, "mode": options.mode.rawValue, "visibility": options.visibility.tiktokLevel,
                "caption": draft.caption, "imageKeys": keys, "dueAt": Int((at.timeIntervalSince1970 * 1000).rounded()),
                "refreshToken": platform == .instagram ? token.accessToken : (token.refreshToken ?? ""), "accessToken": token.accessToken,
            ]
            if platform == .tiktok { body["openId"] = token.userID }
            let (data, status) = try await send("POST", "/jobs", headers: headers, json: body)
            let j = HTTP.json(data)
            switch status {
            case 201:
                guard let secret = j["secret"] as? String else { throw ScheduleError.refused("The server did not return a job secret.") }
                try keep(account: account, ref: j["accountRef"] as? String, secret: j["accountSecret"] as? String)
                try vault.setJob(JobCredential(jobID: jobID, secret: secret, accountID: account.id, mode: options.mode, visibility: options.visibility,
                                               caption: draft.caption, imageKeys: keys, dueAt: at, platform: platform), for: draftID)
                var saved = try store.get(draftID)
                saved.scheduled = at
                saved.scheduleOptions = options
                saved.scheduleOptions?.offMac = true
                saved.serverState = "queued"
                saved.serverNote = nil
                saved.serverPostedAt = nil
                try store.save(saved)
                return
            case 409 where j["signInAgain"] as? Bool == true:
                // The server dropped what it held for this account; the new secret is for the next job after signing in again.
                try keep(account: account, ref: nil, secret: j["accountSecret"] as? String)
                accounts.setNeedsReconnect(account, true)
                throw ScheduleError.signInAgain
            case 409 where j["rotated"] as? Bool == true:
                // The worker refreshed the token while the Mac was away: take it, then try once more.
                guard !collected, vault.link(account.id) != nil else { throw ScheduleError.signInAgain }
                collected = true
                if let adopted = try await adoptRotatedToken(for: account) { token = adopted }
            default:
                throw refusal(data, status)
            }
        }
    }

    /// Remembers the account's reference and secret. A job answer without a new secret keeps the one already stored.
    func keep(account: Account, ref: String?, secret: String?) throws {
        let old = vault.link(account.id)
        guard let s = secret ?? old?.secret else { return }
        try vault.setLink(AccountLink(ref: ref ?? old?.ref, secret: s), for: account.id)
    }

    // MARK: Rotation

    /// Before any TikTok refresh for an account that has jobs on the server: the worker may have refreshed it already, and
    /// TikTok then no longer accepts the Mac's copy. Returns the account's token with the worker's refresh token, saved.
    /// Throws when the server cannot be asked, so nobody refreshes with a token that may be dead.
    public func adoptRotatedToken(for account: Account) async throws -> OAuthToken? {
        guard let link = vault.link(account.id), let ref = link.ref else { return nil }
        let (data, status) = try await send("GET", "/accounts/\(HTTP.escape(ref))/rotated", headers: ["X-Account-Secret": link.secret])
        switch status {
        case 200:
            guard let fresh = HTTP.json(data)["rotatedToken"] as? String, !fresh.isEmpty, var token = accounts.token(account) else { return nil }
            if account.platform == .instagram { token.accessToken = fresh } else { token.refreshToken = fresh }
            try accounts.setToken(token, for: account)
            return token
        case 404:
            // Nothing is held for this account any more.
            if vault.jobs(of: account.id).isEmpty { try? vault.setLink(nil, for: account.id) }
            return nil
        default:
            throw refusal(data, status)
        }
    }

    // MARK: Cancelling

    /// Cancels the draft's job. If the server cannot be reached the cancel is remembered and repeated on every sync, so a
    /// post the user took back never goes out.
    public func cancel(draftID: String) async throws {
        guard var cred = vault.job(draftID) else { return }
        if !cred.cancelRequested { cred.cancelRequested = true; try vault.setJob(cred, for: draftID) }
        try await finishCancel(draftID, cred)
    }

    func finishCancel(_ draftID: String, _ cred: JobCredential) async throws {
        let (data, status) = try await send("DELETE", "/jobs/\(cred.jobID)", headers: ["X-Job-Secret": cred.secret])
        switch status {
        case 200:
            guard HTTP.json(data)["state"] as? String == "cancelled" else {
                // It had already finished: the job stays so the next sync shows what happened.
                var c = cred; c.cancelRequested = false
                try vault.setJob(c, for: draftID)
                throw ScheduleError.refused("It already went out. Check \(cred.postPlatform.label).")
            }
            try vault.setJob(nil, for: draftID)
            try? note(draftID, state: nil, text: nil)
        case 404:
            try vault.setJob(nil, for: draftID)
            try? note(draftID, state: nil, text: nil)
        case 409:
            var c = cred; c.cancelRequested = false
            try vault.setJob(c, for: draftID)
            throw ScheduleError.refused("It is going out right now, so it can't be cancelled.")
        default:
            throw refusal(data, status)
        }
    }

    /// Cancels every job of an account (before it is disconnected). Returns how many could not be confirmed yet.
    @discardableResult
    public func cancelAll(accountID: String) async -> Int {
        var open = 0
        for draftID in vault.jobs(of: accountID).keys {
            do { try await cancel(draftID: draftID) } catch { open += 1 }
        }
        return open
    }

    // MARK: Draft

    /// What the draft shows about its server job. A cleared job also clears the badge.
    func note(_ draftID: String, state: String?, text: String?, ended: Bool = false, postedAt: Date? = nil) throws {
        var d = try store.get(draftID)
        d.serverState = state
        d.serverNote = text
        if let postedAt { d.serverPostedAt = postedAt }
        if state == nil || ended { d.scheduleOptions?.offMac = false }
        try store.save(d)
    }
}
