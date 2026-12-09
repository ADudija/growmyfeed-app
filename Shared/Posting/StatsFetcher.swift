import Foundation

/// When a posted draft's numbers are read from the platform. Pure, so it can be tested without a clock.
public enum StatsSchedule {
    /// Posts older than this are no longer asked.
    public static let maxAge: TimeInterval = 30 * 24 * 3600
    /// Right after posting, then a day, then a week: the moments the numbers are worth a look.
    public static let checkpoints: [TimeInterval] = [3600, 24 * 3600, 7 * 24 * 3600]
    /// Opening Learn asks again only when the last answer is older than this.
    public static let onOpenGap: TimeInterval = 3600
    public static let dailyGap: TimeInterval = 24 * 3600

    public static func isDue(_ d: Draft, now: Date, onOpen: Bool) -> Bool {
        guard d.status == .posted, !(d.postRefs ?? []).isEmpty, let posted = d.postedAt ?? d.decided else { return false }
        guard now.timeIntervalSince(posted) <= maxAge else { return false }
        guard let last = d.statsCheckedAt else { return true }
        if onOpen { return now.timeIntervalSince(last) >= onOpenGap }
        if checkpoints.contains(where: { posted.addingTimeInterval($0) > last && posted.addingTimeInterval($0) <= now }) { return true }
        return now.timeIntervalSince(last) >= dailyGap
    }
}

/// Reads views, likes, saves and shares of posts made from GrowMyFeed.
/// TikTok:    POST https://open.tiktokapis.com/v2/video/query/?fields=id,view_count,like_count,comment_count,share_count
///            body {"filters":{"video_ids":[...]}} (up to 20 ids), scope video.list.
///            https://developers.tiktok.com/doc/tiktok-api-v2-video-query
///            The video id comes from POST /v2/post/publish/status/fetch/ (field publicaly_available_post_id, sic).
///            https://developers.tiktok.com/doc/content-posting-api-reference-get-video-status
/// Instagram: GET https://graph.instagram.com/<media-id>/insights?metric=views,likes,saved,shares,comments
///            permission instagram_business_manage_insights; lifetime totals.
///            https://developers.facebook.com/docs/instagram-platform/reference/instagram-media/insights
extension PostCoordinator {
    public struct StatsReport: Equatable, Sendable {
        public var updated = 0
        /// Platforms whose sign-in has to be redone to read numbers.
        public var reconnect: Set<String> = []
    }

    /// Asks the platforms for every due draft's numbers and saves what came back. Never throws: a failed call leaves the draft as it was.
    @discardableResult
    public func refreshStats(onOpen: Bool, accountIDs: Set<String>? = nil) async -> StatsReport {
        var report = StatsReport()
        let all = ((try? store.list(status: .posted)) ?? []).filter { StatsSchedule.isDue($0, now: now(), onOpen: onOpen) }
        // One TikTok request per account carries up to 20 videos; Instagram needs one per post.
        var tiktok: [String: [(Draft, PostRef)]] = [:]
        var results: [String: (FetchedStats?, Bool)] = [:]  // "draft/platform" -> numbers, reconnect needed
        for d in all {
            for ref in d.postRefs ?? [] {
                guard let aid = ref.accountID ?? d.accountID, accountIDs?.contains(aid) ?? true,
                      let account = accounts.account(aid) else { continue }
                if ref.platform == PostPlatform.tiktok.rawValue {
                    tiktok[aid, default: []].append((d, ref))
                } else if ref.platform == PostPlatform.instagram.rawValue, let t = try? await freshToken(account) {
                    results[d.id + "/" + ref.platform] = await Self.instagramStats(ref.id, token: t, transport: transport)
                }
            }
        }
        var videoIDs: [String: String] = [:]  // draft id -> TikTok video id learned now
        for (aid, items) in tiktok {
            guard let account = accounts.account(aid), let t = try? await freshToken(account) else { continue }
            var known: [(Draft, String)] = []
            for (d, ref) in items {
                if let v = ref.videoID { known.append((d, v)); continue }
                if let v = await Self.tiktokVideoID(ref.id, token: t, transport: transport) { videoIDs[d.id] = v; known.append((d, v)) }
            }
            var i = 0
            while i < known.count {
                let chunk = Array(known[i..<min(i + 20, known.count)])
                let (byID, reconnect) = await Self.tiktokStats(chunk.map(\.1), token: t, transport: transport)
                for (d, v) in chunk { results[d.id + "/tiktok"] = (byID[v], reconnect) }
                i += 20
            }
        }
        for d in all {
            guard var fresh = try? store.get(d.id) else { continue }
            let when = now()
            var best: FetchedStats?
            var reconnect = Set<String>()
            for p in PostPlatform.allCases {
                guard let r = results[d.id + "/" + p.rawValue] else { continue }
                if r.1 { reconnect.insert(p.rawValue) }
                if let f = r.0, !f.isEmpty { best = Self.combine(best, f) }
            }
            if let v = videoIDs[d.id], let i = fresh.postRefs?.firstIndex(where: { $0.platform == "tiktok" }) { fresh.postRefs?[i].videoID = v }
            fresh.statsCheckedAt = when
            fresh.statsReconnect = reconnect.isEmpty ? nil : reconnect.sorted()
            if let best {
                let base = fresh.stats ?? PostStats(views: 0, likes: 0, saves: 0, shares: 0, recorded: when)
                fresh.stats = base.merging(best, at: when)
                report.updated += 1
            }
            report.reconnect.formUnion(reconnect)
            try? store.save(fresh)
        }
        return report
    }

    /// A draft posted to both platforms shows the sum.
    static func combine(_ a: FetchedStats?, _ b: FetchedStats) -> FetchedStats {
        guard let a else { return b }
        func add(_ x: Int?, _ y: Int?) -> Int? { x == nil && y == nil ? nil : (x ?? 0) + (y ?? 0) }
        return FetchedStats(views: add(a.views, b.views), likes: add(a.likes, b.likes), saves: add(a.saves, b.saves), shares: add(a.shares, b.shares))
    }

    // MARK: TikTok

    static func tiktokVideoID(_ publishID: String, token: OAuthToken, transport: HTTPTransport) async -> String? {
        guard let body = try? JSONSerialization.data(withJSONObject: ["publish_id": publishID]),
              let req = try? HTTP.request(TikTokPoster.api + "/post/publish/status/fetch/", method: "POST", headers: [
                "Authorization": "Bearer \(token.accessToken)", "Content-Type": "application/json; charset=UTF-8",
              ], body: body),
              let (data, status) = try? await transport.send(req), (200..<300).contains(status) else { return nil }
        let d = HTTP.json(data)["data"] as? [String: Any]
        guard d?["status"] as? String == "PUBLISH_COMPLETE", let ids = d?["publicaly_available_post_id"] as? [Any],
              let first = ids.first else { return nil }
        return "\(first)"
    }

    /// Numbers by video id, and whether TikTok said the sign-in lacks video.list.
    static func tiktokStats(_ ids: [String], token: OAuthToken, transport: HTTPTransport) async -> ([String: FetchedStats], Bool) {
        guard let body = try? JSONSerialization.data(withJSONObject: ["filters": ["video_ids": ids]]),
              let req = try? HTTP.request(TikTokPoster.api + "/video/query/", method: "POST",
                                          query: [("fields", "id,view_count,like_count,comment_count,share_count")], headers: [
                "Authorization": "Bearer \(token.accessToken)", "Content-Type": "application/json; charset=UTF-8",
              ], body: body),
              let (data, status) = try? await transport.send(req) else { return ([:], false) }
        let json = HTTP.json(data)
        let code = (json["error"] as? [String: Any])?["code"] as? String ?? "ok"
        if code == "scope_not_authorized" { return ([:], true) }
        guard (200..<300).contains(status), code == "ok" else { return ([:], false) }
        let videos = ((json["data"] as? [String: Any])?["videos"] as? [[String: Any]]) ?? []
        var out: [String: FetchedStats] = [:]
        for v in videos {
            guard let id = (v["id"] as? String) ?? (v["id"] as? NSNumber)?.stringValue else { continue }
            // TikTok does not report saves.
            out[id] = FetchedStats(views: v["view_count"] as? Int, likes: v["like_count"] as? Int, saves: nil, shares: v["share_count"] as? Int)
        }
        return (out, false)
    }

    // MARK: Instagram

    static func instagramStats(_ mediaID: String, token: OAuthToken, transport: HTTPTransport) async -> (FetchedStats?, Bool) {
        guard let req = try? HTTP.request(InstagramPoster.graph + "/\(mediaID)/insights",
                                          query: [("metric", "views,likes,saved,shares,comments")],
                                          headers: ["Authorization": "Bearer \(token.accessToken)"]),
              let (data, status) = try? await transport.send(req) else { return (nil, false) }
        let json = HTTP.json(data)
        if let e = json["error"] as? [String: Any] {
            // Codes 10 and 200 are Meta's "this sign-in lacks the permission" answers.
            let code = e["code"] as? Int ?? 0
            return (nil, code == 10 || code == 200 || status == 403)
        }
        guard (200..<300).contains(status), let rows = json["data"] as? [[String: Any]] else { return (nil, false) }
        func value(_ name: String) -> Int? {
            rows.first { $0["name"] as? String == name }.flatMap { ($0["values"] as? [[String: Any]])?.first?["value"] as? Int }
        }
        return (FetchedStats(views: value("views"), likes: value("likes"), saves: value("saved"), shares: value("shares")), false)
    }
}
