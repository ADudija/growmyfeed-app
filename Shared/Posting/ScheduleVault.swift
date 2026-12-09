import Foundation

/// What the Mac keeps about one server job. It lives in the Keychain, never in drafts.json.
public struct JobCredential: Codable, Equatable, Sendable {
    public var jobID: String
    /// The job's own secret (X-Job-Secret).
    public var secret: String
    public var accountID: String
    /// "tiktok" or "instagram". Jobs saved before Instagram existed have none, and are TikTok.
    public var platform: String?
    public var mode: ScheduleMode
    public var visibility: ScheduleVisibility
    public var caption: String
    /// Server picture keys (scheduled/<job>/<uuid>.jpg), in slide order.
    public var imageKeys: [String]
    public var dueAt: Date
    /// The user cancelled it but the server has not confirmed yet; every sync repeats the cancel.
    public var cancelRequested: Bool = false
    /// The Mac posted it after a claim but the server has not heard the result yet; every sync sends it again.
    public var unsentResult: JobResult?
    /// Set while this Mac is posting after a claim; the stored result is then only a safe answer ("check TikTok") in case
    /// the app dies, and a sync must not send it before this has run out.
    public var inFlightSince: Date?

    public init(jobID: String, secret: String, accountID: String, mode: ScheduleMode, visibility: ScheduleVisibility,
                caption: String, imageKeys: [String], dueAt: Date, platform: PostPlatform = .tiktok) {
        self.platform = platform.rawValue
        self.jobID = jobID; self.secret = secret; self.accountID = accountID; self.mode = mode; self.visibility = visibility
        self.caption = caption; self.imageKeys = imageKeys; self.dueAt = dueAt
    }
}

extension JobCredential {
    public var postPlatform: PostPlatform { platform.flatMap(PostPlatform.init(rawValue:)) ?? .tiktok }
}

/// What POST /jobs/:id/done carries.
public struct JobResult: Codable, Equatable, Sendable {
    /// done, failed or pending.
    public var state: String
    public var note: String
    public var publishID: String?
    public var inbox: Bool

    init(state: String, note: String, publishID: String?, inbox: Bool) {
        self.state = state; self.note = note; self.publishID = publishID; self.inbox = inbox
    }

    /// done, inbox (done with the flag) or pending, from what the platform said.
    init(outcome o: PostOutcome) {
        self.init(state: o.pending && !o.inbox ? "pending" : "done", note: o.note, publishID: o.id, inbox: o.inbox)
    }

    var body: [String: Any] {
        var r: [String: Any] = ["note": note]
        if let publishID, !publishID.isEmpty { r["publishId"] = publishID }
        if inbox { r["inbox"] = true }
        return ["state": state, "result": r]
    }
}

/// The server's handle on one account: its reference and the secret that proves this Mac owns it.
public struct AccountLink: Codable, Equatable, Sendable {
    public var ref: String?
    public var secret: String
    public init(ref: String?, secret: String) { self.ref = ref; self.secret = secret }
}

/// Job secrets (per draft) and account secrets (per account) in the Keychain. One item each, so they can be listed.
public struct ScheduleVault: Sendable {
    let secrets: SecretStore
    /// The store folder: with it, changes also take a lock file shared with the `gmf` tool process.
    let root: URL?
    static let jobsKey = "schedule.jobs"
    static let accountsKey = "schedule.accounts"
    private static let lock = NSLock()

    public init(secrets: SecretStore, root: URL? = nil) { self.secrets = secrets; self.root = root }

    private func read<T: Codable>(_ key: String) -> [String: T] {
        secrets.get(key).flatMap { try? JSONDecoder().decode([String: T].self, from: Data($0.utf8)) } ?? [:]
    }

    private func change<T: Codable>(_ key: String, _ edit: (inout [String: T]) -> Void) throws {
        try Self.lock.withLock {
            // The app and the agent tool are different processes: wait briefly for the file lock (a stale one is taken over).
            var file: PostLock?
            if let root {
                for _ in 0..<40 {
                    file = PostLock.acquire(root: root, id: "schedule-vault")
                    if file != nil { break }
                    usleep(50_000)
                }
            }
            defer { file?.release() }
            var all: [String: T] = read(key)
            edit(&all)
            let s = all.isEmpty ? nil : String(decoding: try JSONEncoder().encode(all), as: UTF8.self)
            try secrets.set(s, for: key)
        }
    }

    /// Open jobs by draft id.
    public func jobs() -> [String: JobCredential] { read(Self.jobsKey) }
    public func job(_ draftID: String) -> JobCredential? { jobs()[draftID] }
    public func setJob(_ j: JobCredential?, for draftID: String) throws {
        try change(Self.jobsKey) { (all: inout [String: JobCredential]) in all[draftID] = j }
    }
    public func jobs(of accountID: String) -> [String: JobCredential] { jobs().filter { $0.value.accountID == accountID } }

    public func links() -> [String: AccountLink] { read(Self.accountsKey) }
    public func link(_ accountID: String) -> AccountLink? { (read(Self.accountsKey) as [String: AccountLink])[accountID] }
    public func setLink(_ l: AccountLink?, for accountID: String) throws {
        try change(Self.accountsKey) { (all: inout [String: AccountLink]) in all[accountID] = l }
    }
}

public enum ScheduleError: Error, CustomStringConvertible, Sendable {
    /// The server has no usable token for the account any more: connect it again.
    case signInAgain
    /// The server could not be reached or did not answer.
    case unreachable
    case refused(String)

    public var description: String {
        switch self {
        case .signInAgain: "Sign in to the account again, then schedule the post again."
        case .unreachable: ScheduleCopy.macOnlyNote
        case .refused(let m): Redact.text(m)
        }
    }
}
