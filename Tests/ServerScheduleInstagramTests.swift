import XCTest

/// Instagram jobs in ServerScheduleService: what is sent to the server, and the Mac-first path through InstagramPoster.
final class ServerScheduleInstagramTests: XCTestCase {
    var tmp: URL!
    var store: DraftStore!
    var accounts: AccountStore!
    var account: Account!
    var draft: Draft!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-sched-ig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try Data(#"{"licenseKey":"GMF-TEST-TEST-TEST"}"#.utf8).write(to: tmp.appendingPathComponent("settings.json"))
        store = DraftStore(root: tmp)
        accounts = AccountStore(root: tmp, secrets: MemorySecretStore())
        account = try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "igtok", expiresAt: Date().addingTimeInterval(30 * 86400), userID: "42", issuedAt: Date()), handle: "@me")
        draft = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "one"), Slide(imagePath: "", text: "two")])
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    func service(_ t: MockTransport) -> ServerScheduleService {
        ServerScheduleService(store: store, accounts: accounts, transport: t, sleep: { _ in })
    }

    func paths(_ t: MockTransport) -> [String] { t.requests.map { "\($0.httpMethod ?? "") \($0.url!.path)" } }

    func testSubmitSendsAnInstagramJobWithTheAccessTokenAsItsOnlyToken() async throws {
        let t = MockTransport { r in
            if r.httpMethod == "PUT" { return (#"{"key":"k"}"#, 201) }
            return (#"{"secret":"js","accountRef":"ref-ig","accountSecret":"as"}"#, 201)
        }
        let s = service(t)
        try await s.submit(draftID: draft.id, at: Date().addingTimeInterval(3600),
                           options: ScheduleOptions(accountID: account.id, mode: .direct, visibility: .public, offMac: true))
        let post = try XCTUnwrap(t.requests.last)
        let body = HTTP.json(post.httpBody ?? Data())
        XCTAssertEqual(body["platform"] as? String, "instagram")
        XCTAssertEqual(body["refreshToken"] as? String, "igtok")
        XCTAssertEqual(body["accessToken"] as? String, "igtok")
        XCTAssertNil(body["openId"])
        XCTAssertEqual(s.vault.job(draft.id)?.postPlatform, .instagram)
        XCTAssertTrue(s.supports(.instagram))
    }

    func testJobsSavedBeforeInstagramAreTikTok() throws {
        let c = JobCredential(jobID: "j", secret: "s", accountID: "a", mode: .direct, visibility: .public, caption: "", imageKeys: [], dueAt: Date())
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as? [String: Any])
        json["platform"] = nil
        let old = try JSONDecoder().decode(JobCredential.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(old.postPlatform, .tiktok)
    }

    func openJob(_ t: MockTransport) throws -> ServerScheduleService {
        var d = try store.get(draft.id)
        d.scheduled = Date().addingTimeInterval(-60)
        d.status = .approved
        try store.save(d)
        let s = service(t)
        try s.vault.setJob(JobCredential(jobID: "job1", secret: "js", accountID: account.id, mode: .direct, visibility: .public, caption: "C",
                                         imageKeys: ["scheduled/job1/a.jpg", "scheduled/job1/b.jpg"], dueAt: Date().addingTimeInterval(-60), platform: .instagram), for: draft.id)
        return s
    }

    func graph(publish: (String, Int)) -> MockTransport {
        let n = Counter()
        return MockTransport { r in
            let p = r.url!.path
            if p == "/jobs/job1/claim" || p == "/jobs/job1/done" { return ("{}", 200) }
            if p.hasSuffix("/media_publish") { return publish }
            if p.hasSuffix("/42/media") { return (#"{"id":"C\#(n.next())"}"#, 200) }
            if p.contains("/C") { return (#"{"status_code":"FINISHED"}"#, 200) }
            return ("{}", 500)
        }
    }

    func testClaimedInstagramJobIsPostedByTheMacAndReported() async throws {
        let t = graph(publish: (#"{"id":"POST1"}"#, 200))
        let s = try openJob(t)
        let notes = await s.runDue()
        XCTAssertEqual(notes, ["Posted on Instagram."])
        let ps = paths(t)
        XCTAssertLessThan(try XCTUnwrap(ps.firstIndex(of: "POST /jobs/job1/claim")), try XCTUnwrap(ps.firstIndex { $0.hasSuffix("/42/media") }))
        let done = try XCTUnwrap(t.requests.last { $0.url?.path == "/jobs/job1/done" })
        let body = HTTP.json(done.httpBody ?? Data())
        XCTAssertEqual(body["state"] as? String, "done")
        XCTAssertEqual((body["result"] as? [String: Any])?["publishId"] as? String, "POST1")
        XCTAssertEqual(try store.get(draft.id).postedTo, ["instagram"])
        XCTAssertNil(s.vault.job(draft.id))
    }

    func testAServerErrorOnPublishIsPendingNeverFailed() async throws {
        let t = graph(publish: (#"{"error":{"message":"oops"}}"#, 500))
        let s = try openJob(t)
        _ = await s.runDue()
        let done = try XCTUnwrap(t.requests.last { $0.url?.path == "/jobs/job1/done" })
        let body = HTTP.json(done.httpBody ?? Data())
        XCTAssertEqual(body["state"] as? String, "pending")
        XCTAssertEqual(t.requests.filter { $0.url?.path.hasSuffix("/media_publish") == true }.count, 1)
        XCTAssertNil(try store.get(draft.id).postedTo)
        XCTAssertEqual(try store.get(draft.id).pendingPlatforms, ["instagram"])
    }

    func testTransientOrInternalPublishErrorsAndErrorsInA200ArePending() async throws {
        for answer in [(#"{"error":{"code":100,"is_transient":true,"message":"x"}}"#, 400), (#"{"error":{"code":2,"message":"x"}}"#, 400),
                       (#"{"error":{"code":100,"message":"x"}}"#, 200)] {
            let t = graph(publish: answer)
            let p = InstagramPoster(token: OAuthToken(accessToken: "tok", userID: "42"), transport: t, sleep: { _ in })
            let o = try await p.post(title: "T", caption: "C", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .direct)
            XCTAssertTrue(o.pending, "\(answer)")
        }
    }

    func testAgentPlanForInstagramBecomesAServerJob() async throws {
        var d = try store.get(draft.id)
        d.status = .approved
        d.platforms = ["Instagram"]
        d.scheduled = Date().addingTimeInterval(3600)
        try store.save(d)
        let t = MockTransport { r in
            if r.httpMethod == "PUT" { return (#"{"key":"k"}"#, 201) }
            return (#"{"secret":"js","accountRef":"r","accountSecret":"as"}"#, 201)
        }
        await service(t).createAgentJobs(autoPost: true)
        let body = HTTP.json(try XCTUnwrap(t.requests.last).httpBody ?? Data())
        XCTAssertEqual(body["platform"] as? String, "instagram")
    }

    func testAManualTikTokPostIgnoresAnInstagramJob() async throws {
        let t = graph(publish: ("{}", 200))
        let s = try openJob(t)
        let claim = await s.claimForManualPost(draft.id, platform: .tiktok)
        guard case .free = claim else { return XCTFail("expected .free") }
        XCTAssertTrue(t.requests.isEmpty)
    }

    func testTheGuardKeepsAnInstagramJobWhenOnlyTikTokWentOut() async throws {
        let t = graph(publish: ("{}", 200))
        let s = try openJob(t)
        var d = try store.get(draft.id)
        d.status = .posted
        d.postedTo = ["tiktok"]
        try store.save(d)
        let job = try XCTUnwrap(s.vault.job(draft.id))
        XCTAssertFalse(ScheduledJobGuard.shouldCancel(try store.get(draft.id), job: job))
        d.postedTo = ["instagram"]
        try store.save(d)
        XCTAssertTrue(ScheduledJobGuard.shouldCancel(try store.get(draft.id), job: job))
    }
}
