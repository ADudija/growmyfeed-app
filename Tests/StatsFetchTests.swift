import XCTest

final class StatsFetchTests: XCTestCase {
    var tmp: URL!
    var store: DraftStore!
    var accounts: AccountStore!
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-stats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        store = DraftStore(root: tmp)
        accounts = AccountStore(root: tmp, secrets: MemorySecretStore())
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    func coordinator(_ t: MockTransport) -> PostCoordinator {
        let n = now
        return PostCoordinator(store: store, accounts: accounts, transport: t, sleep: { _ in }, now: { n })
    }

    /// A posted draft with a platform id, posted two hours before `now`.
    func posted(_ p: PostPlatform, user: String, ref: String, video: String? = nil, title: String = "T") throws -> (Draft, Account) {
        let a = try accounts.addAccount(p, token: OAuthToken(accessToken: "tok", expiresAt: now.addingTimeInterval(30 * 86400), userID: user, issuedAt: now), handle: "@me")
        var d = try store.create(title: title, caption: "C", slides: [Slide(imagePath: "", text: "hi")], accountID: a.id)
        d.status = .posted
        d.postedAt = now.addingTimeInterval(-7200)
        d.postRefs = [PostRef(platform: p.rawValue, accountID: a.id, id: ref, videoID: video)]
        try store.save(d)
        return (d, a)
    }

    func testInstagramInsightsAreReadAndStored() async throws {
        let (d, _) = try posted(.instagram, user: "42", ref: "M1")
        let t = MockTransport { _ in
            (#"{"data":[{"name":"views","values":[{"value":900}]},{"name":"likes","values":[{"value":40}]},{"name":"saved","values":[{"value":12}]},{"name":"shares","values":[{"value":3}]},{"name":"comments","values":[{"value":1}]}]}"#, 200)
        }
        let r = await coordinator(t).refreshStats(onOpen: true)
        XCTAssertEqual(r.updated, 1)
        let url = try XCTUnwrap(t.requests.first?.url)
        XCTAssertEqual(url.path, "/v21.0/M1/insights")
        XCTAssertTrue(url.absoluteString.contains("metric=views%2Clikes%2Csaved%2Cshares%2Ccomments") || url.absoluteString.contains("metric=views,likes,saved,shares,comments"))
        XCTAssertEqual(t.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        let s = try XCTUnwrap(try store.get(d.id).stats)
        XCTAssertEqual([s.views, s.likes, s.saves, s.shares], [900, 40, 12, 3])
        XCTAssertEqual(s.fetchedAt, now)
        XCTAssertFalse(s.typed)
    }

    func testTikTokLooksUpTheVideoThenQueriesIt() async throws {
        let (d, _) = try posted(.tiktok, user: "u1", ref: "v_pub~1")
        let t = MockTransport { r in
            if r.url!.path.hasSuffix("/status/fetch") { return (#"{"data":{"status":"PUBLISH_COMPLETE","publicaly_available_post_id":[7300000000000000001]},"error":{"code":"ok"}}"#, 200) }
            return (#"{"data":{"videos":[{"id":"7300000000000000001","view_count":5000,"like_count":300,"comment_count":9,"share_count":21}]},"error":{"code":"ok"}}"#, 200)
        }
        let r = await coordinator(t).refreshStats(onOpen: true)
        XCTAssertEqual(r.updated, 1)
        let q = try XCTUnwrap(t.requests.last)
        XCTAssertEqual(q.url?.path, "/v2/video/query")
        XCTAssertTrue(q.url!.absoluteString.contains("view_count"))
        XCTAssertTrue(String(decoding: q.httpBody ?? Data(), as: UTF8.self).contains("7300000000000000001"))
        let saved = try store.get(d.id)
        XCTAssertEqual(saved.postRefs?.first?.videoID, "7300000000000000001")
        XCTAssertEqual(saved.stats?.views, 5000)
        XCTAssertEqual(saved.stats?.shares, 21)
    }

    func testMissingPermissionAsksForReconnectAndKeepsTypedNumbers() async throws {
        var (d, _) = try posted(.tiktok, user: "u1", ref: "p", video: "77")
        d.stats = PostStats(views: 1200, likes: 10, saves: 5, shares: 2, recorded: now)
        try store.save(d)
        let t = MockTransport { _ in (#"{"data":{},"error":{"code":"scope_not_authorized","message":"no"}}"#, 401) }
        let r = await coordinator(t).refreshStats(onOpen: true)
        XCTAssertEqual(r.reconnect, ["tiktok"])
        let after = try store.get(d.id)
        XCTAssertEqual(after.statsReconnect, ["tiktok"])
        XCTAssertEqual(after.stats?.views, 1200)
        XCTAssertTrue(after.stats?.typed ?? false)
    }

    func testInstagramPermissionError() async throws {
        let (d, _) = try posted(.instagram, user: "42", ref: "M1")
        let t = MockTransport { _ in (#"{"error":{"message":"(#10) Application does not have permission","code":10}}"#, 400) }
        let r = await coordinator(t).refreshStats(onOpen: true)
        XCTAssertEqual(r.reconnect, ["instagram"])
        XCTAssertNil(try store.get(d.id).stats)
    }

    func testFetchNeverReplacesATypedNumberWithNothing() {
        let typed = PostStats(views: 100, likes: 7, saves: 9, shares: 1, recorded: now)
        let m = typed.merging(FetchedStats(views: 500, likes: 20, saves: nil, shares: nil), at: now)
        XCTAssertEqual([m.views, m.likes, m.saves, m.shares], [500, 20, 9, 1])
        XCTAssertFalse(m.typed)
    }

    func testSchedule() throws {
        var d = Draft(id: "x", title: "T", caption: "", status: .posted, slides: [])
        d.postedAt = now.addingTimeInterval(-30 * 60)
        d.postRefs = [PostRef(platform: "tiktok", accountID: nil, id: "p")]
        XCTAssertTrue(StatsSchedule.isDue(d, now: now, onOpen: false), "never asked")
        d.statsCheckedAt = now.addingTimeInterval(-600)
        XCTAssertFalse(StatsSchedule.isDue(d, now: now, onOpen: true), "asked ten minutes ago")
        // +1h passes after the last check.
        XCTAssertTrue(StatsSchedule.isDue(d, now: now.addingTimeInterval(1800), onOpen: false))
        d.statsCheckedAt = now.addingTimeInterval(1800)
        XCTAssertFalse(StatsSchedule.isDue(d, now: now.addingTimeInterval(3600 * 5), onOpen: false), "between checkpoints")
        XCTAssertTrue(StatsSchedule.isDue(d, now: now.addingTimeInterval(1800 + 86400), onOpen: false), "daily")
        XCTAssertTrue(StatsSchedule.isDue(d, now: now.addingTimeInterval(3600 * 5), onOpen: true), "Learn open after an hour")
        d.postedAt = now.addingTimeInterval(-31 * 86400)
        XCTAssertFalse(StatsSchedule.isDue(d, now: now, onOpen: true), "older than 30 days")
        d.postedAt = now
        d.postRefs = nil
        XCTAssertFalse(StatsSchedule.isDue(d, now: now, onOpen: true), "no platform id")
    }

    func testInsightsHourHookAndTrend() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        func post(_ title: String, hour: Int, views: Int, day: Int) -> Draft {
            var d = Draft(id: title, title: title, caption: "", status: .posted, slides: [Slide(imagePath: "", text: "a")])
            d.postedAt = cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))
            d.stats = PostStats(views: views, likes: 1, saves: 1, shares: 0)
            return d
        }
        let i = Insights.compute([post("3 tips", hour: 9, views: 100, day: 1), post("Why tea?", hour: 19, views: 900, day: 2),
                                  post("A calm day", hour: 19, views: 700, day: 3)], calendar: cal)
        XCTAssertEqual(i.bestHour, 19)
        XCTAssertEqual(Insights.best(i.byHook)?.label, "Question")
        XCTAssertEqual(i.trend, [100, 900, 700])
        XCTAssertEqual(i.totalViews, 1700)
        XCTAssertTrue(i.summary.contains("Best hour: 19:00"))
        let few = Insights.compute([post("3 tips", hour: 9, views: 100, day: 1)], calendar: cal)
        XCTAssertNil(few.bestHour, "too few posts: the Schedule sheet keeps its default")
    }
}
