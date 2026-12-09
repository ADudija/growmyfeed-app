import Foundation

/// Posts a slideshow as a TikTok photo post with PULL_FROM_URL.
/// https://developers.tiktok.com/doc/content-posting-api-reference-photo-post
///   POST https://open.tiktokapis.com/v2/post/publish/content/init/
///     media_type=PHOTO, post_mode=DIRECT_POST | MEDIA_UPLOAD, post_info{title<=90, description<=4000, privacy_level},
///     source_info{source=PULL_FROM_URL, photo_images[<=35], photo_cover_index}
///   POST /v2/post/publish/creator_info/query/   -> privacy_level_options (required for DIRECT_POST)
///   POST /v2/post/publish/status/fetch/  {publish_id}
/// DIRECT_POST needs scope video.publish (and an audited app to be public); MEDIA_UPLOAD needs video.upload and lands in the TikTok inbox.
public struct TikTokPoster: PostingService {
    public let platform = PostPlatform.tiktok
    let token: OAuthToken
    let transport: HTTPTransport
    let sleep: @Sendable (TimeInterval) async -> Void
    let pollEvery: TimeInterval
    let maxPolls: Int
    /// The privacy level the user picked in Settings › Accounts. Never chosen for them.
    let privacy: String

    static let api = "https://open.tiktokapis.com/v2"

    public init(token: OAuthToken, transport: HTTPTransport = URLSessionTransport(),
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
                pollEvery: TimeInterval = 4, maxPolls: Int = 30, privacy: String = "SELF_ONLY") {
        self.token = token; self.transport = transport; self.sleep = sleep; self.pollEvery = pollEvery; self.maxPolls = maxPolls
        self.privacy = privacy
    }

    /// A TikTok answer that was not a success, with the code kept so limits and busy replies can be told apart.
    struct CallError: Error, CustomStringConvertible {
        let code: String, status: Int, message: String
        var description: String { "TikTok said no: \(message)" }
        /// The daily or creator posting limit: the same post can still go to the TikTok drafts.
        var isPostingLimit: Bool { Self.limitCodes.contains(code) }
        /// TikTok is busy or rate limiting; nothing was created, so asking again is safe.
        var isBusy: Bool {
            isRateLimited || status >= 500 || message.lowercased().contains("busy")
        }
        /// Refused before anything was created: the only answer that is safe to repeat on content/init.
        var isRateLimited: Bool { status == 429 || code == "rate_limit_exceeded" }
        static let limitCodes: Set<String> = ["spam_risk_too_many_posts", "reached_active_user_cap"]
            }

    /// content/init got no clear answer: TikTok may or may not have created the post.
    struct Unanswered: Error {}
    static let unansweredNote = "TikTok didn't answer. Check TikTok before trying again."

    static let limitNote = "TikTok's daily limit is reached, so this went to your TikTok drafts. Open TikTok to post it."
    /// Waits before the 2nd, 3rd and 4th try of a call that TikTok answered with busy or rate limit.
    static let busyBackoff: [TimeInterval] = [5, 15, 45]

    /// Retries only the calls made before TikTok has returned a publish_id, so a post is never created twice.
    /// `initCall`: a 5xx or timeout may have created the post, so only a 429 is repeated and anything else is reported as unanswered.
    func callWithRetry(_ path: String, _ body: [String: Any], initCall: Bool = false) async throws -> [String: Any] {
        var waits = Self.busyBackoff[...]
        while true {
            do { return try await call(path, body) }
            catch let e as CallError where initCall && !e.isRateLimited && (e.status >= 500 || e.isBusy) { throw Unanswered() }
            catch is URLError where initCall { throw Unanswered() }
            catch let e as CallError where e.isBusy {
                guard let wait = waits.popFirst() else {
                    throw PostingError.api("TikTok is busy right now and did not take the post after several tries. Nothing was posted. Try again in a few minutes.")
                }
                await sleep(wait)
            }
        }
    }

    func call(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        let req = try HTTP.request(Self.api + path, method: "POST", headers: [
            "Authorization": "Bearer \(token.accessToken)", "Content-Type": "application/json; charset=UTF-8",
        ], body: try JSONSerialization.data(withJSONObject: body))
        let (data, status) = try await transport.send(req)
        let json = HTTP.json(data)
        let err = json["error"] as? [String: Any]
        guard (200..<300).contains(status), (err?["code"] as? String ?? "ok") == "ok" else {
            throw CallError(code: err?["code"] as? String ?? "", status: status, message: (err?["message"] as? String) ?? "status \(status)")
        }
        return (json["data"] as? [String: Any]) ?? [:]
    }

    static let privacyLabels: [(id: String, label: String)] = [
        ("SELF_ONLY", "Only me"), ("MUTUAL_FOLLOW_FRIENDS", "Friends"),
        ("FOLLOWER_OF_CREATOR", "Followers"), ("PUBLIC_TO_EVERYONE", "Everyone"),
    ]

    /// The level the user chose, if TikTok allows it for this account. Nothing is picked on their behalf.
    static func resolvePrivacy(chosen: String, options: [String]) throws -> String {
        guard options.contains(chosen) else {
            let label = privacyLabels.first { $0.id == chosen }?.label ?? chosen
            throw PostingError.api("TikTok does not allow \"\(label)\" for this account right now. Pick another privacy level in Settings › Accounts.")
        }
        return chosen
    }

    public func post(title: String, caption: String, imageURLs: [URL], mode: PostMode) async throws -> PostOutcome {
        do {
            do { return try await attempt(title: title, caption: caption, imageURLs: imageURLs, mode: mode) }
            catch let e as CallError where mode == .direct && e.isPostingLimit {
                var o = try await attempt(title: title, caption: caption, imageURLs: imageURLs, mode: .inboxDraft)
                o.note = Self.limitNote
                return o
            }
        } catch let e as CallError { throw PostingError.api(e.description) }
    }

    func attempt(title: String, caption: String, imageURLs: [URL], mode: PostMode) async throws -> PostOutcome {
        guard !imageURLs.isEmpty else { throw PostingError.api("Nothing to post: the draft has no slides.") }
        guard imageURLs.count <= 35 else { throw PostingError.api("TikTok takes at most 35 photos.") }
        var info: [String: Any] = ["title": String(title.prefix(90)), "description": String(caption.prefix(4000))]
        var privacyNote = ""
        if mode == .direct {
            let creator = try await callWithRetry("/post/publish/creator_info/query/", [:])
            let level = try Self.resolvePrivacy(chosen: privacy, options: (creator["privacy_level_options"] as? [String]) ?? [])
            info["privacy_level"] = level
            if level == "SELF_ONLY" { privacyNote = " Only you can see it (privacy is set to Only me in Settings › Accounts)." }
        }
        let body: [String: Any] = [
            "media_type": "PHOTO", "post_mode": mode == .direct ? "DIRECT_POST" : "MEDIA_UPLOAD", "post_info": info,
            "source_info": ["source": "PULL_FROM_URL", "photo_images": imageURLs.map(\.absoluteString), "photo_cover_index": 0] as [String: Any],
        ]
        let data: [String: Any]
        do { data = try await callWithRetry("/post/publish/content/init/", body, initCall: true) }
        catch is Unanswered { return PostOutcome(platform: .tiktok, id: "", note: Self.unansweredNote, pending: true) }
        // TikTok answered but the id is unreadable: the post may exist, so it is never reported as failed.
        guard let id = data["publish_id"] as? String, !id.isEmpty else { return PostOutcome(platform: .tiktok, id: "", note: Self.unansweredNote, pending: true) }
        for _ in 0..<maxPolls {
            // TikTok already has the post: a failed status call says nothing about it, so keep asking instead of reporting failure.
            guard let s = try? await call("/post/publish/status/fetch/", ["publish_id": id]) else { await sleep(pollEvery); continue }
            switch s["status"] as? String {
            case "PUBLISH_COMPLETE": return PostOutcome(platform: .tiktok, id: id, note: "Posted on TikTok." + privacyNote)
            case "SEND_TO_USER_INBOX": return PostOutcome(platform: .tiktok, id: id, note: "It's in your TikTok drafts. Open TikTok: the notification leads to the draft.", pending: true, inbox: true)
            case "FAILED": throw PostingError.api("TikTok could not post it: \((s["fail_reason"] as? String) ?? "no reason given").")
            default: await sleep(pollEvery)
            }
        }
        return PostOutcome(platform: .tiktok, id: id, note: "Sent to TikTok, still processing. Check TikTok before posting again.", pending: true)
    }
}
