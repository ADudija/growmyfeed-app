import XCTest

/// ServerScheduleService against a scripted server: the handler sees every request and answers like the real routes.
final class ServerScheduleTests: XCTestCase {
    var tmp: URL!
    var store: DraftStore!
    var accounts: AccountStore!
    var account: Account!
    var draft: Draft!
    let base = "https://growmyfeed-auth.pages.dev"

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-sched-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try Data(#"{"licenseKey":"GMF-TEST-TEST-TEST"}"#.utf8).write(to: tmp.appendingPathComponent("settings.json"))
        store = DraftStore(root: tmp)
        accounts = AccountStore(root: tmp, secrets: MemorySecretStore())
        account = try accounts.addAccount(.tiktok, token: OAuthToken(accessToken: "acc", refreshToken: "ref1", expiresAt: Date().addingTimeInterval(7200), userID: "open1"), handle: "@me")
        draft = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "one"), Slide(imagePath: "", text: "two")])
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    func service(_ t: MockTransport) -> ServerScheduleService {
        ServerScheduleService(store: store, accounts: accounts, transport: t, sleep: { _ in })
    }

    var options: ScheduleOptions { ScheduleOptions(accountID: account.id, mode: .direct, visibility: .public, offMac: true) }
    var due: Date { Date().addingTimeInterval(3600) }

    func paths(_ t: MockTransport) -> [String] { t.requests.map { "\($0.httpMethod ?? "") \($0.url!.path)" } }

    /// 201 for a new job; a first job also hands out the account secret.
    static func created(secret: String = "jobsecret", accountSecret: String? = "accsecret") -> (String, Int) {
        var j: [String: Any] = ["jobID": "x", "secret": secret, "accountRef": "ref-abc"]
        if let accountSecret { j["accountSecret"] = accountSecret }
        return (String(decoding: try! JSONSerialization.data(withJSONObject: j), as: UTF8.self), 201)
    }

    func submitted(_ t: MockTransport) async throws -> ServerScheduleService {
        let s = service(t)
        try await s.submit(draftID: draft.id, at: due, options: options)
        return s
    }

    // MARK: Create

    func testSubmitUploadsEachSlideThenCreatesTheJob() async throws {
        let t = MockTransport { r in
            if r.httpMethod == "PUT" { return (#"{"key":"k"}"#, 201) }
            return ServerScheduleTests.created()
        }
        let s = try await submitted(t)
        XCTAssertEqual(paths(t).filter { $0.hasPrefix("PUT /jobs/") && $0.hasSuffix(".jpg") }.count, 2)
        let post = try XCTUnwrap(t.requests.last)
        XCTAssertEqual(post.httpMethod, "POST")
        XCTAssertEqual(post.url?.path, "/jobs")
        XCTAssertEqual(post.value(forHTTPHeaderField: "X-License-Key"), "GMF-TEST-TEST-TEST")
        let body = HTTP.json(post.httpBody ?? Data())
        XCTAssertEqual(body["platform"] as? String, "tiktok")
        XCTAssertEqual(body["mode"] as? String, "direct")
        XCTAssertEqual(body["visibility"] as? String, "PUBLIC_TO_EVERYONE")
        XCTAssertEqual(body["refreshToken"] as? String, "ref1")
        XCTAssertEqual(body["accessToken"] as? String, "acc")
        XCTAssertEqual(body["openId"] as? String, "open1")
        XCTAssertEqual((body["imageKeys"] as? [String])?.count, 2)
        // Secrets are in the Keychain store, not in the draft.
        let cred = try XCTUnwrap(s.vault.job(draft.id))
        XCTAssertEqual(cred.secret, "jobsecret")
        XCTAssertEqual(s.vault.link(account.id), AccountLink(ref: "ref-abc", secret: "accsecret"))
        let saved = try store.get(draft.id)
        XCTAssertEqual(saved.serverState, "queued")
        XCTAssertEqual(saved.scheduleOptions?.offMac, true)
        let json = String(decoding: try Data(contentsOf: store.folder(for: draft.id).appendingPathComponent("draft.json")), as: UTF8.self)
        XCTAssertFalse(json.contains("jobsecret") || json.contains("accsecret"))
    }

    func testSecondJobSendsTheAccountSecretAndKeepsIt() async throws {
        let t = MockTransport { r in r.httpMethod == "PUT" ? (#"{"key":"k"}"#, 201) : ServerScheduleTests.created(secret: "s2", accountSecret: nil) }
        let s = service(t)
        try s.vault.setLink(AccountLink(ref: "ref-abc", secret: "accsecret"), for: account.id)
        try await s.submit(draftID: draft.id, at: due, options: options)
        XCTAssertEqual(t.requests.last?.value(forHTTPHeaderField: "X-Account-Secret"), "accsecret")
        XCTAssertEqual(s.vault.link(account.id)?.secret, "accsecret")
    }

    func testRotated409CollectsTheTokenThenRetries() async throws {
        nonisolated(unsafe) var posts = 0
        let lock = NSLock()
        let t = MockTransport { r in
            switch (r.httpMethod ?? "", r.url!.path) {
            case ("PUT", _): return (#"{"key":"k"}"#, 201)
            case ("GET", let p) where p.hasSuffix("/rotated"): return (#"{"rotatedToken":"ref2"}"#, 200)
            case ("POST", "/jobs"):
                lock.lock(); posts += 1; let n = posts; lock.unlock()
                return n == 1 ? (#"{"error":"collect","rotated":true}"#, 409) : ServerScheduleTests.created(secret: "s3", accountSecret: nil)
            default: return ("{}", 500)
            }
        }
        let s = service(t)
        try s.vault.setLink(AccountLink(ref: "ref-abc", secret: "accsecret"), for: account.id)
        try await s.submit(draftID: draft.id, at: due, options: options)
        XCTAssertEqual(accounts.token(account)?.refreshToken, "ref2")
        let second = HTTP.json(t.requests.last?.httpBody ?? Data())
        XCTAssertEqual(second["refreshToken"] as? String, "ref2")
        XCTAssertEqual(s.vault.job(draft.id)?.secret, "s3")
        // The 409 comes first, then the collect, then the retry; the pictures were uploaded once.
        XCTAssertEqual(paths(t).filter { $0 == "POST /jobs" }.count, 2)
        XCTAssertEqual(paths(t).filter { $0.hasPrefix("PUT") }.count, 2)
    }

    func testSignInAgain409MarksTheAccountRed() async throws {
        let t = MockTransport { r in
            r.httpMethod == "PUT" ? (#"{"key":"k"}"#, 201) : (#"{"error":"sign in again","signInAgain":true,"accountSecret":"new"}"#, 409)
        }
        let s = service(t)
        do { try await s.submit(draftID: draft.id, at: due, options: options); XCTFail("should throw") }
        catch ScheduleError.signInAgain {}
        XCTAssertEqual(accounts.issue(account), .reconnect)
        XCTAssertEqual(s.vault.link(account.id)?.secret, "new")
        XCTAssertNil(s.vault.job(draft.id))
        // Signing in again clears the dot.
        _ = try accounts.addAccount(.tiktok, token: OAuthToken(accessToken: "a", refreshToken: "r", expiresAt: Date().addingTimeInterval(7200), userID: "open1"), handle: "@me")
        XCTAssertNotEqual(accounts.issue(account), .reconnect)
    }

    func testUnreachableServerIsTheMacOnlyNote() async throws {
        let s = service(MockTransport { _ in ("", 503) })
        do { try await s.submit(draftID: draft.id, at: due, options: options); XCTFail() }
        catch let e as ScheduleError { XCTAssertEqual(e.description, "Will post only if your Mac is on") }
        XCTAssertNil(s.vault.job(draft.id))
    }

    // MARK: Rotation before refresh

    func testRotatedTokenIsAskedForBeforeTheRefreshAndTheServerFollows() async throws {
        let order = NSLock()
        nonisolated(unsafe) var seen: [String] = []
        let t = MockTransport { r in
            order.withLock { seen.append("\(r.httpMethod ?? "") \(r.url!.path)") }
            if r.url!.path.hasSuffix("/rotated") { return (#"{"rotatedToken":"worker-ref"}"#, 200) }
            if r.url!.path == "/oauth/tiktok/refresh" { return (#"{"access_token":"acc2","refresh_token":"ref3","expires_in":86400,"user_id":"open1"}"#, 200) }
            return ("{}", 500)
        }
        // A token about to run out.
        try accounts.setToken(OAuthToken(accessToken: "old", refreshToken: "ref1", expiresAt: Date().addingTimeInterval(60), userID: "open1"), for: account)
        try ScheduleVault(secrets: accounts.secrets).setLink(AccountLink(ref: "ref-abc", secret: "accsecret"), for: account.id)
        let coord = PostCoordinator(store: store, accounts: accounts, transport: t, sleep: { _ in })
        let fresh = try await coord.freshToken(account)
        XCTAssertEqual(seen, ["GET /accounts/ref-abc/rotated", "POST /oauth/tiktok/refresh"])
        let refresh = try XCTUnwrap(t.requests.last)
        let body = HTTP.json(refresh.httpBody ?? Data())
        XCTAssertEqual(body["refresh_token"] as? String, "worker-ref")
        XCTAssertEqual(body["accountRef"] as? String, "ref-abc")
        XCTAssertEqual(body["accountSecret"] as? String, "accsecret")
        XCTAssertEqual(fresh.accessToken, "acc2")
        XCTAssertEqual(accounts.token(account)?.refreshToken, "ref3")
    }

    func testNoRefreshWhenTheServerCannotBeAskedAboutARotatedToken() async throws {
        let t = MockTransport { r in
            r.url!.path == "/oauth/tiktok/refresh" ? (#"{"access_token":"a","refresh_token":"r","expires_in":1}"#, 200) : ("", 503)
        }
        try accounts.setToken(OAuthToken(accessToken: "old", refreshToken: "ref1", expiresAt: Date().addingTimeInterval(-10), userID: "open1"), for: account)
        try ScheduleVault(secrets: accounts.secrets).setLink(AccountLink(ref: "ref-abc", secret: "accsecret"), for: account.id)
        let coord = PostCoordinator(store: store, accounts: accounts, transport: t, sleep: { _ in })
        do { _ = try await coord.freshToken(account); XCTFail() } catch {}
        XCTAssertFalse(paths(t).contains("POST /oauth/tiktok/refresh"))
    }

    func testAccountWithoutServerJobsRefreshesAsBefore() async throws {
        let t = MockTransport { _ in (#"{"access_token":"a2","refresh_token":"r2","expires_in":86400}"#, 200) }
        try accounts.setToken(OAuthToken(accessToken: "old", refreshToken: "ref1", expiresAt: Date().addingTimeInterval(60), userID: "open1"), for: account)
        let coord = PostCoordinator(store: store, accounts: accounts, transport: t, sleep: { _ in })
        _ = try await coord.freshToken(account)
        XCTAssertEqual(paths(t), ["POST /oauth/tiktok/refresh"])
        XCTAssertNil(HTTP.json(t.requests[0].httpBody ?? Data())["accountRef"])
    }

    // MARK: Claim, post, done

    func openJob(_ t: MockTransport, dueIn: TimeInterval = -60) async throws -> ServerScheduleService {
        var d = try store.get(draft.id)
        d.scheduled = Date().addingTimeInterval(dueIn)
        d.status = .approved
        try store.save(d)
        let s = service(t)
        try s.vault.setJob(JobCredential(jobID: "job1", secret: "js", accountID: account.id, mode: .direct, visibility: .public, caption: "C",
                                         imageKeys: ["scheduled/job1/a.jpg"], dueAt: Date().addingTimeInterval(dueIn)), for: draft.id)
        return s
    }

    func tiktokHandler(claim: Int, initBody: String = #"{"data":{"publish_id":"P1"},"error":{"code":"ok"}}"#, doneStatus: Int = 200) -> MockTransport {
        MockTransport { r in
            let p = r.url!.path
            if p == "/jobs/job1/claim" { return ("{}", claim) }
            if p == "/jobs/job1/done" { return ("{}", doneStatus) }
            if p == "/jobs/job1" { return (#"{"state":"posting","result":null,"updatedAt":1}"#, 200) }
            if p.hasSuffix("creator_info/query") { return (#"{"data":{"privacy_level_options":["PUBLIC_TO_EVERYONE","SELF_ONLY"]},"error":{"code":"ok"}}"#, 200) }
            if p.hasSuffix("content/init") { return (initBody, 200) }
            if p.hasSuffix("status/fetch") { return (#"{"data":{"status":"PUBLISH_COMPLETE"},"error":{"code":"ok"}}"#, 200) }
            return ("{}", 500)
        }
    }

    func testClaim200PostsLocallyAndReportsDone() async throws {
        let t = tiktokHandler(claim: 200)
        let s = try await openJob(t)
        let notes = await s.runDue()
        XCTAssertEqual(notes.count, 1)
        let ps = paths(t)
        let claimAt = try XCTUnwrap(ps.firstIndex(of: "POST /jobs/job1/claim"))
        let initAt = try XCTUnwrap(ps.firstIndex { $0.hasSuffix("content/init") })
        XCTAssertLessThan(claimAt, initAt)
        let done = try XCTUnwrap(t.requests.last { $0.url?.path == "/jobs/job1/done" })
        XCTAssertEqual(done.value(forHTTPHeaderField: "X-Job-Secret"), "js")
        let body = HTTP.json(done.httpBody ?? Data())
        XCTAssertEqual(body["state"] as? String, "done")
        XCTAssertEqual((body["result"] as? [String: Any])?["publishId"] as? String, "P1")
        XCTAssertNil(s.vault.job(draft.id))
        XCTAssertEqual(try store.get(draft.id).postedTo, ["tiktok"])
        XCTAssertNil(try store.get(draft.id).serverPostedAt)
        // The picture the Mac handed to TikTok is the one the server holds.
        let initReq = try XCTUnwrap(t.requests.first { $0.url?.path.hasSuffix("content/init") == true })
        XCTAssertTrue(String(decoding: initReq.httpBody ?? Data(), as: UTF8.self).replacingOccurrences(of: "\\/", with: "/").contains("\(base)/i/scheduled/job1/a.jpg"))
    }

    func testClaim409NeverPostsLocally() async throws {
        let t = tiktokHandler(claim: 409)
        let s = try await openJob(t)
        let notes = await s.runDue()
        XCTAssertTrue(notes.isEmpty)
        XCTAssertFalse(paths(t).contains { $0.contains("open.tiktokapis") || $0.hasSuffix("content/init") })
        XCTAssertTrue(paths(t).contains("GET /jobs/job1"))
        XCTAssertEqual(try store.get(draft.id).serverState, "posting")
        XCTAssertNotNil(s.vault.job(draft.id))
    }

    func testNothingIsClaimedBeforeItIsDue() async throws {
        let t = tiktokHandler(claim: 200)
        let s = try await openJob(t, dueIn: 3600)
        _ = await s.runDue()
        XCTAssertTrue(t.requests.isEmpty)
    }

    func testResultSurvivesAFailedDoneAndIsSentAgain() async throws {
        let failing = tiktokHandler(claim: 200, doneStatus: 503)
        let s = try await openJob(failing)
        _ = await s.runDue()
        XCTAssertNotNil(s.vault.job(draft.id)?.unsentResult)
        let ok = tiktokHandler(claim: 200)
        let later = service(ok)
        await later.sync()
        XCTAssertNil(later.vault.job(draft.id))
        XCTAssertEqual(paths(ok).filter { $0 == "POST /jobs/job1/done" }.count, 1)
    }

    func testInboxResultIsReportedDoneWithInboxFlag() async throws {
        let t = MockTransport { r in
            let p = r.url!.path
            if p.hasSuffix("/claim") { return ("{}", 200) }
            if p.hasSuffix("creator_info/query") { return (#"{"data":{"privacy_level_options":["PUBLIC_TO_EVERYONE"]},"error":{"code":"ok"}}"#, 200) }
            if p.hasSuffix("content/init") { return (#"{"data":{"publish_id":"P2"},"error":{"code":"ok"}}"#, 200) }
            if p.hasSuffix("status/fetch") { return (#"{"data":{"status":"SEND_TO_USER_INBOX"},"error":{"code":"ok"}}"#, 200) }
            return ("{}", 200)
        }
        let s = try await openJob(t)
        _ = await s.runDue()
        let body = HTTP.json(try XCTUnwrap(t.requests.last { $0.url?.path.hasSuffix("/done") == true }).httpBody ?? Data())
        XCTAssertEqual(body["state"] as? String, "done")
        XCTAssertEqual((body["result"] as? [String: Any])?["inbox"] as? Bool, true)
        let d = try store.get(draft.id)
        XCTAssertEqual(d.pendingPlatforms, ["tiktok"])
        XCTAssertEqual(d.serverNote, "It's in your TikTok drafts")
    }

    func testUnreadablePublishIdIsPendingNotFailed() async throws {
        let t = tiktokHandler(claim: 200, initBody: #"{"data":{},"error":{"code":"ok"}}"#)
        let s = try await openJob(t)
        _ = await s.runDue()
        let body = HTTP.json(try XCTUnwrap(t.requests.last { $0.url?.path.hasSuffix("/done") == true }).httpBody ?? Data())
        XCTAssertEqual(body["state"] as? String, "pending")
        XCTAssertTrue(((body["result"] as? [String: Any])?["note"] as? String)?.contains("Check TikTok before trying again") == true)
    }

    // MARK: Sync

    func syncOne(_ json: String, status: Int = 200) async throws -> (ServerScheduleService, Draft) {
        let t = MockTransport { _ in (json, status) }
        let s = try await openJob(t, dueIn: 3600)
        await s.sync()
        return (s, try store.get(draft.id))
    }

    func testSyncDoneWhileMacWasOff() async throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let (s, d) = try await syncOne(#"{"state":"done","result":{"note":"Posted on TikTok."},"updatedAt":1800000000000}"#)
        XCTAssertEqual(d.serverPostedAt, at)
        XCTAssertEqual(d.status, .posted)
        XCTAssertEqual(d.postedTo, ["tiktok"])
        XCTAssertNil(s.vault.job(draft.id))
        XCTAssertNotNil(ScheduleCopy.serverLine(d))
    }

    func testSyncInbox() async throws {
        let (s, d) = try await syncOne(#"{"state":"done","result":{"inbox":true,"note":"x"},"updatedAt":5}"#)
        XCTAssertEqual(d.serverNote, "It's in your TikTok drafts")
        XCTAssertNil(d.serverPostedAt)
        XCTAssertEqual(d.pendingPlatforms, ["tiktok"])
        XCTAssertNil(s.vault.job(draft.id))
    }

    func testSyncPendingFailedCancelledShowTheServersWords() async throws {
        for (state, note) in [("pending", "Interrupted. Check TikTok before trying again."), ("failed", "TikTok could not post it: spam."), ("cancelled", "Cancelled: no licence.")] {
            var fresh = try store.get(draft.id)
            fresh.pendingPlatforms = nil
            try store.save(fresh)
            let (s, d) = try await syncOne(#"{"state":"\#(state)","result":{"note":"\#(note)"},"updatedAt":5}"#)
            XCTAssertEqual(d.serverNote, note, state)
            XCTAssertEqual(d.serverState, state)
            XCTAssertEqual(d.scheduleOptions?.offMac ?? false, false)
            XCTAssertNil(s.vault.job(draft.id), state)
            try s.vault.setJob(nil, for: draft.id)
        }
    }

    func testSyncPausedWaitsForTheLicence() async throws {
        let (s, d) = try await syncOne(#"{"state":"paused","result":null,"updatedAt":5}"#)
        XCTAssertEqual(d.serverNote, "Waiting for your licence")
        XCTAssertNotNil(s.vault.job(draft.id))
    }

    func testSyncQueuedKeepsTheJob() async throws {
        let (s, d) = try await syncOne(#"{"state":"queued","result":null,"updatedAt":5}"#)
        XCTAssertEqual(d.serverState, "queued")
        XCTAssertNil(d.serverNote)
        XCTAssertNotNil(s.vault.job(draft.id))
    }

    func testSyncAdoptsAWaitingRotatedToken() async throws {
        let t = MockTransport { r in
            r.url!.path.hasSuffix("/rotated") ? (#"{"rotatedToken":"fresh"}"#, 200) : (#"{"state":"queued","result":null,"updatedAt":5}"#, 200)
        }
        let s = try await openJob(t, dueIn: 3600)
        try s.vault.setLink(AccountLink(ref: "ref-abc", secret: "accsecret"), for: account.id)
        await s.sync()
        XCTAssertEqual(accounts.token(account)?.refreshToken, "fresh")
    }

    // MARK: Cancel

    func testCancelDeletesTheJobAndForgetsIt() async throws {
        let t = MockTransport { _ in (#"{"state":"cancelled"}"#, 200) }
        let s = try await openJob(t, dueIn: 3600)
        try await s.cancel(draftID: draft.id)
        let r = try XCTUnwrap(t.requests.last)
        XCTAssertEqual(r.httpMethod, "DELETE")
        XCTAssertEqual(r.url?.path, "/jobs/job1")
        XCTAssertEqual(r.value(forHTTPHeaderField: "X-Job-Secret"), "js")
        XCTAssertNil(s.vault.job(draft.id))
        XCTAssertEqual(try store.get(draft.id).scheduleOptions?.offMac ?? false, false)
    }

    func testCancelThatCannotReachTheServerIsRepeatedAtSync() async throws {
        let down = MockTransport { _ in ("", 503) }
        let s = try await openJob(down, dueIn: 3600)
        do { try await s.cancel(draftID: draft.id); XCTFail() } catch {}
        XCTAssertEqual(s.vault.job(draft.id)?.cancelRequested, true)
        let up = MockTransport { _ in (#"{"state":"cancelled"}"#, 200) }
        await service(up).sync()
        XCTAssertNil(s.vault.job(draft.id))
        XCTAssertEqual(paths(up).first, "DELETE /jobs/job1")
    }

    func testCancelOfAPostingJobIsRefused() async throws {
        let t = MockTransport { _ in (#"{"error":"the post is going out right now"}"#, 409) }
        let s = try await openJob(t, dueIn: 3600)
        do { try await s.cancel(draftID: draft.id); XCTFail() } catch {}
        XCTAssertNotNil(s.vault.job(draft.id))
        XCTAssertEqual(s.vault.job(draft.id)?.cancelRequested, false)
    }

    func testDisconnectingCancelsEveryJobOfTheAccount() async throws {
        let t = MockTransport { _ in (#"{"state":"cancelled"}"#, 200) }
        let s = try await openJob(t, dueIn: 3600)
        let open = await s.cancelAll(accountID: account.id)
        XCTAssertEqual(open, 0)
        XCTAssertTrue(s.vault.jobs().isEmpty)
    }

    func testEditingCancelsTheOldJobBeforeTheNewOne() async throws {
        let t = MockTransport { r in
            if r.httpMethod == "DELETE" { return (#"{"state":"cancelled"}"#, 200) }
            if r.httpMethod == "PUT" { return (#"{"key":"k"}"#, 201) }
            return ServerScheduleTests.created(secret: "new", accountSecret: nil)
        }
        let s = try await openJob(t, dueIn: 3600)
        try await s.submit(draftID: draft.id, at: due, options: options)
        let ps = paths(t)
        XCTAssertEqual(ps.first, "DELETE /jobs/job1")
        XCTAssertEqual(s.vault.job(draft.id)?.secret, "new")
        XCTAssertEqual(try store.get(draft.id).scheduleOptions?.offMac, true)
    }

    // MARK: One guard for every path

    func cancelled(_ t: MockTransport) -> Bool { paths(t).contains("DELETE /jobs/job1") }

    func testGuardCancelsTheJobOfAnyDraftThatIsNoLongerWanted() async throws {
        let cases: [(String, (inout Draft) -> Void)] = [
            ("skipped", { $0.status = .skipped }),
            ("moved back", { $0.status = .waiting }),
            ("unscheduled", { $0.scheduled = nil }),
            ("sent by hand", { $0.postedTo = ["tiktok"] }),
            ("in the inbox", { $0.pendingPlatforms = ["tiktok"] }),
        ]
        for (name, change) in cases {
            let t = MockTransport { _ in (#"{"state":"cancelled"}"#, 200) }
            let s = try await openJob(t, dueIn: 3600)
            var d = try store.get(draft.id)
            change(&d)
            try store.save(d)
            await ScheduledJobGuard.enforce(s)
            XCTAssertTrue(cancelled(t), name)
            XCTAssertNil(s.vault.job(draft.id), name)
        }
    }

    func testGuardKeepsTheTikTokJobWhenOnlyInstagramWentOut() async throws {
        let t = MockTransport { _ in (#"{"state":"cancelled"}"#, 200) }
        let s = try await openJob(t, dueIn: 3600)
        try PostCoordinator(store: store, accounts: accounts).markPosted(draft.id, to: ["instagram"])
        await ScheduledJobGuard.enforce(s)
        XCTAssertFalse(cancelled(t))
        XCTAssertNotNil(s.vault.job(draft.id))
    }

    func testGuardCancelsAfterDelete() async throws {
        let t = MockTransport { _ in (#"{"state":"cancelled"}"#, 200) }
        let s = try await openJob(t, dueIn: 3600)
        try store.delete(draft.id)
        let open = await ScheduledJobGuard.enforce(s)
        XCTAssertEqual(open, 0)
        XCTAssertTrue(cancelled(t))
        XCTAssertNil(s.vault.job(draft.id))
    }

    func testGuardKeepsAWantedJobAndRemembersACancelItCannotMake() async throws {
        let t = MockTransport { _ in ("", 503) }
        let s = try await openJob(t, dueIn: 3600)
        await ScheduledJobGuard.enforce(s)
        XCTAssertTrue(t.requests.isEmpty)
        try store.setStatus(draft.id, .skipped)
        let open = await ScheduledJobGuard.enforce(s)
        XCTAssertEqual(open, 1)
        XCTAssertEqual(s.vault.job(draft.id)?.cancelRequested, true)
    }

    func testDueJobOfAPostedDraftIsCancelledNotClaimed() async throws {
        let t = tiktokHandler(claim: 200)
        let s = try await openJob(t)
        try PostCoordinator(store: store, accounts: accounts).markPosted(draft.id, to: ["tiktok"])
        _ = await s.runDue()
        XCTAssertFalse(paths(t).contains("POST /jobs/job1/claim"))
        XCTAssertTrue(cancelled(t))
    }

    // MARK: Posting by hand while a job exists

    func manualHandler(claim: Int) -> MockTransport {
        MockTransport { r in
            let p = r.url!.path
            if p.hasPrefix("/upload/") { return (#"{"url":"https://p.example/i/x.jpg"}"#, 201) }
            if p == "/jobs/job1/claim" { return ("{}", claim) }
            if p == "/jobs/job1/done" { return ("{}", 200) }
            if p.hasSuffix("content/init") { return (#"{"data":{"publish_id":"P9"},"error":{"code":"ok"}}"#, 200) }
            if p.hasSuffix("status/fetch") { return (#"{"data":{"status":"SEND_TO_USER_INBOX"},"error":{"code":"ok"}}"#, 200) }
            return ("{}", 200)
        }
    }

    func manualPost(_ t: MockTransport) async throws -> [PlatformResult] {
        let coord = PostCoordinator(store: store, accounts: accounts, transport: t, sleep: { _ in })
        return await coord.post(try store.get(draft.id), to: [.tiktok])
    }

    func testManualPostClaimsFirstAndReportsDone() async throws {
        let t = manualHandler(claim: 200)
        let s = try await openJob(t, dueIn: 3600)
        let r = try await manualPost(t)
        XCTAssertTrue(r[0].ok)
        let ps = paths(t)
        XCTAssertLessThan(try XCTUnwrap(ps.firstIndex(of: "POST /jobs/job1/claim")), try XCTUnwrap(ps.firstIndex { $0.hasSuffix("content/init") }))
        let body = HTTP.json(try XCTUnwrap(t.requests.last { $0.url?.path == "/jobs/job1/done" }).httpBody ?? Data())
        XCTAssertEqual(body["state"] as? String, "done")
        XCTAssertNil(s.vault.job(draft.id))
    }

    func testManualPostNeverPostsWhenTheServerHasIt() async throws {
        let t = manualHandler(claim: 409)
        let s = try await openJob(t, dueIn: 3600)
        let r = try await manualPost(t)
        XCTAssertFalse(r[0].ok)
        XCTAssertTrue(r[0].error?.contains("Already being posted by your schedule") == true)
        XCTAssertFalse(paths(t).contains { $0.hasSuffix("content/init") })
        XCTAssertNotNil(s.vault.job(draft.id))
    }

    func testManualPostNeverPostsWhenTheServerCannotBeAsked() async throws {
        let t = MockTransport { r in r.url!.path.hasPrefix("/upload/") ? (#"{"url":"https://p.example/i/x.jpg"}"#, 201) : ("", 503) }
        _ = try await openJob(t, dueIn: 3600)
        let r = try await manualPost(t)
        XCTAssertFalse(r[0].ok)
        XCTAssertFalse(paths(t).contains { $0.hasSuffix("content/init") })
    }

    func testManualPostWithoutAJobIsUnchanged() async throws {
        let t = manualHandler(claim: 200)
        let r = try await manualPost(t)
        XCTAssertTrue(r[0].ok)
        XCTAssertFalse(paths(t).contains { $0.contains("/jobs/") })
    }

    func testAnInterruptedMacPostLeavesASafeAnswerForTheServer() async throws {
        let t = manualHandler(claim: 200)
        let s = try await openJob(t, dueIn: 3600)
        let c = await s.markInFlight(draft.id, try XCTUnwrap(s.vault.job(draft.id)))
        XCTAssertEqual(c.unsentResult?.state, "pending")
        // A sync while that post is still running does not send the placeholder.
        await s.sync()
        XCTAssertFalse(paths(t).contains("POST /jobs/job1/done"))
    }

    // MARK: Agent plans

    func approvedAgentPlan(autoPost: Bool, _ t: MockTransport) throws -> ServerScheduleService {
        try Data("{\"licenseKey\":\"GMF-TEST-TEST-TEST\",\"autoPost\":\(autoPost)}".utf8).write(to: tmp.appendingPathComponent("settings.json"))
        var d = try store.get(draft.id)
        d.status = .approved
        d.platforms = ["TikTok"]
        d.scheduled = Date().addingTimeInterval(3600)
        try store.save(d)
        return service(t)
    }

    func testApprovingAnAgentPlanLaterCreatesTheJobOnlyWithAgentPostingOn() async throws {
        let off = MockTransport { _ in ("{}", 500) }
        let idle = try approvedAgentPlan(autoPost: false, off)
        await idle.createAgentJobs(autoPost: false)
        XCTAssertTrue(off.requests.isEmpty)
        let on = MockTransport { r in r.httpMethod == "PUT" ? (#"{"key":"k"}"#, 201) : ServerScheduleTests.created() }
        let s = try approvedAgentPlan(autoPost: true, on)
        await s.createAgentJobs(autoPost: true)
        XCTAssertNotNil(s.vault.job(draft.id))
        let body = HTTP.json(try XCTUnwrap(on.requests.last).httpBody ?? Data())
        // The user's settings decide: drafts, not public.
        XCTAssertEqual(body["mode"] as? String, "drafts")
        XCTAssertEqual(body["visibility"] as? String, "SELF_ONLY")
        // Tried once: a second look does nothing more.
        let before = on.requests.count
        await s.createAgentJobs(autoPost: true)
        XCTAssertEqual(on.requests.count, before)
    }

    func testAFailedAgentJobIsNotRetriedEveryHalfMinute() async throws {
        let down = MockTransport { _ in ("", 503) }
        let s = try approvedAgentPlan(autoPost: true, down)
        await s.createAgentJobs(autoPost: true)
        let n = down.requests.count
        XCTAssertGreaterThan(n, 0)
        await s.createAgentJobs(autoPost: true)
        XCTAssertEqual(down.requests.count, n)
        XCTAssertEqual(try store.get(draft.id).scheduleOptions?.offMac, false)
    }

    func testReplanningWithoutANewJobCancelsTheOldOne() async throws {
        let t = MockTransport { _ in (#"{"state":"cancelled"}"#, 200) }
        let s = try await openJob(t, dueIn: 3600)   // approved, scheduled, job1 open; agent posting is off
        let tools = MCPTools(store: store, accounts: accounts, transport: t)
        let when = ISO8601DateFormatter().string(from: Date().addingTimeInterval(7200))
        _ = try tools.call("schedule_post", ["id": draft.id, "at": when, "platforms": ["Instagram"]])
        XCTAssertTrue(cancelled(t))
        XCTAssertNil(s.vault.job(draft.id))
    }

    // MARK: Agent

    func testAgentPlanStaysAReminderWhenAgentPostingIsOff() throws {
        var d = try store.get(draft.id)
        d.status = .approved
        try store.save(d)
        let t = MockTransport { _ in ("{}", 500) }
        let tools = MCPTools(store: store, accounts: accounts, transport: t)
        let when = ISO8601DateFormatter().string(from: Date().addingTimeInterval(7200))
        let out = try tools.call("schedule_post", ["id": draft.id, "at": when, "platforms": ["TikTok"]])
        XCTAssertTrue(out.contains("Nothing was posted"))
        XCTAssertTrue(t.requests.isEmpty)
    }
}
