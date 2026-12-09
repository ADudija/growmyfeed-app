import Security
import XCTest

/// Throws a URLError whose address carries a token, like a real network failure would.
struct FailingTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://graph.instagram.com/x?access_token=SECRETTOKEN"])
    }
}

final class PostingFixTests: XCTestCase {
    var tmp: URL!
    let noSleep: @Sendable (TimeInterval) async -> Void = { _ in }

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-postfix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    func makeServer(autoPost: Bool, autoApprove: Bool, transport: HTTPTransport = MockTransport { _ in ("{}", 500) }) throws -> (MCPServer, DraftStore, AccountStore) {
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let accounts = AccountStore(root: store.root, secrets: MemorySecretStore())
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["autoPost": autoPost, "autoApprove": autoApprove]).write(to: store.root.appendingPathComponent("settings.json"))
        try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "t", userID: "1"))
        return (MCPServer(store: store, approvedRoot: tmp.appendingPathComponent("approved"), accounts: accounts, transport: transport), store, accounts)
    }

    func okTransport() -> MockTransport {
        let counter = Counter()
        return MockTransport { r in
            let u = r.url!.absoluteString
            if r.httpMethod == "PUT" { return (#"{"url":"https://p.example/i/\#(counter.next()).jpg"}"#, 201) }
            if u.contains("/media_publish") { return (#"{"id":"LIVE"}"#, 200) }
            if u.contains("status_code") { return (#"{"status_code":"FINISHED"}"#, 200) }
            return (#"{"id":"C\#(counter.next())"}"#, 200)
        }
    }

    // MARK: 1. post_draft only posts approved drafts

    func testWaitingDraftIsOnlyPlannedWithoutAutoApprove() throws {
        let t = okTransport()
        let (s, store, _) = try makeServer(autoPost: true, autoApprove: false, transport: t)
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        let out = try s.tools.call("post_draft", ["id": d.id, "platforms": ["instagram"]])
        XCTAssertTrue(out.hasPrefix("Nothing was posted"), out)
        XCTAssertTrue(out.contains("must approve"), out)
        XCTAssertEqual(try store.get(d.id).status, .waiting)
        XCTAssertEqual(t.requests.count, 0)
    }

    func testWaitingDraftIsApprovedThenPostedWithAutoApprove() throws {
        let t = okTransport()
        let (s, store, _) = try makeServer(autoPost: true, autoApprove: true, transport: t)
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        let out = try s.tools.call("post_draft", ["id": d.id, "platforms": ["instagram"]])
        XCTAssertTrue(out.contains("Posted on Instagram"), out)
        let after = try store.get(d.id)
        XCTAssertEqual(after.status, .posted)
        XCTAssertNotNil(after.approvedAt)
        XCTAssertNotNil(after.approvedFolderPath)
    }

    func testApprovedDraftPostsWithoutAutoApprove() throws {
        let t = okTransport()
        let (s, store, _) = try makeServer(autoPost: true, autoApprove: false, transport: t)
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        _ = try s.tools.approver.approve(d.id)
        let out = try s.tools.call("post_draft", ["id": d.id, "platforms": ["instagram"]])
        XCTAssertTrue(out.contains("Posted on Instagram"), out)
    }

    // MARK: 2. Secrets never reach text

    func testRedactStripsQueriesAndSecrets() {
        let out = Redact.text(#"GET https://graph.instagram.com/v21.0/me?access_token=SECRET1&fields=id failed; body {"access_token":"SECRET2","refresh_token": "SECRET3"} client_secret=SECRET4&code=SECRET5 Bearer SECRET6"#)
        for s in ["SECRET1", "SECRET2", "SECRET3", "SECRET4", "SECRET5", "SECRET6"] { XCTAssertFalse(out.contains(s), out) }
        XCTAssertTrue(out.contains("https://graph.instagram.com/v21.0/me"))
        XCTAssertFalse(out.contains("fields=id"))
    }

    func testURLErrorTextHasNoAddress() {
        let e = URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://x/?access_token=SECRETTOKEN"])
        let text = Redact.error(e)
        XCTAssertFalse(text.contains("SECRETTOKEN") || text.contains("https://"))
    }

    func testPostingErrorDescriptionIsRedacted() {
        let e = PostingError.api("Instagram said no: https://graph.instagram.com/x?access_token=SECRETTOKEN")
        XCTAssertFalse(e.description.contains("SECRETTOKEN"))
    }

    func testCoordinatorFailureDoesNotLeakToken() async throws {
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let accounts = AccountStore(root: store.root, secrets: MemorySecretStore())
        try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "SECRETTOKEN", userID: "1"))
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        let coord = PostCoordinator(store: store, accounts: accounts, transport: FailingTransport(), sleep: noSleep)
        let results = await coord.post(d, to: [.instagram])
        XCTAssertNil(results.first?.outcome)
        let msg = try XCTUnwrap(results.first?.error)
        XCTAssertFalse(msg.contains("SECRETTOKEN"), msg)
    }

    func testInstagramTokenGoesInHeaderNotAddress() async throws {
        let t = okTransport()
        let p = InstagramPoster(token: OAuthToken(accessToken: "TOK", userID: "42"), transport: t, sleep: noSleep)
        _ = try await p.post(title: "T", caption: "C", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .direct)
        XCTAssertFalse(t.requests.isEmpty)
        for (i, r) in t.requests.enumerated() {
            XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer TOK")
            XCTAssertFalse(r.url!.absoluteString.contains("TOK"))
            XCTAssertFalse(t.bodyString(i).contains("TOK"))
        }
    }

    // MARK: 3. Editing an approved draft unapproves it

    func testEditingApprovedDraftPutsItBackToWaiting() throws {
        let (s, store, _) = try makeServer(autoPost: false, autoApprove: true)
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        _ = try s.tools.approver.approve(d.id)
        XCTAssertEqual(try store.get(d.id).status, .approved)
        let out = try s.tools.call("set_caption", ["id": d.id, "caption": "New"])
        XCTAssertTrue(out.contains("back to waiting"), out)
        var after = try store.get(d.id)
        XCTAssertEqual(after.status, .waiting)
        XCTAssertEqual(after.caption, "New")
        XCTAssertNil(after.approvedFolderPath)

        _ = try s.tools.approver.approve(d.id)
        let out2 = try s.tools.call("edit_slide", ["id": d.id, "index": 1, "text": "Changed"])
        XCTAssertTrue(out2.contains("back to waiting"), out2)
        after = try store.get(d.id)
        XCTAssertEqual(after.status, .waiting)
        XCTAssertEqual(after.slides[0].text, "Changed")
    }

    // MARK: 4. Token refresh

    func testRefreshRules() {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let day: TimeInterval = 86_400
        func ig(issued: TimeInterval?, expiresIn: TimeInterval) -> OAuthToken {
            OAuthToken(accessToken: "a", expiresAt: now.addingTimeInterval(expiresIn), userID: "1", issuedAt: issued.map { now.addingTimeInterval(-$0) })
        }
        XCTAssertFalse(ig(issued: 3600, expiresIn: 59 * day).needsRefresh(for: .instagram, now: now))
        XCTAssertTrue(ig(issued: 2 * day, expiresIn: 58 * day).needsRefresh(for: .instagram, now: now))
        XCTAssertTrue(ig(issued: 3600, expiresIn: 6 * day).needsRefresh(for: .instagram, now: now))
        XCTAssertFalse(ig(issued: nil, expiresIn: 30 * day).needsRefresh(for: .instagram, now: now))
        func tt(expiresIn: TimeInterval) -> OAuthToken { OAuthToken(accessToken: "a", refreshToken: "r", expiresAt: now.addingTimeInterval(expiresIn), userID: "o") }
        XCTAssertTrue(tt(expiresIn: 1800).needsRefresh(for: .tiktok, now: now))
        XCTAssertFalse(tt(expiresIn: 7200).needsRefresh(for: .tiktok, now: now))
    }

    func testFreshTokenRefreshesOldInstagramToken() async throws {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let accounts = AccountStore(root: store.root, secrets: MemorySecretStore())
        try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "OLD", expiresAt: now.addingTimeInterval(50 * 86_400), userID: "1", issuedAt: now.addingTimeInterval(-2 * 86_400)))
        let t = MockTransport { _ in (#"{"access_token":"NEW","expires_in":5184000,"user_id":""}"#, 200) }
        let coord = PostCoordinator(store: store, accounts: accounts, transport: t, sleep: noSleep, now: { now })
        let fresh = try await coord.freshToken(accounts.accounts(on: .instagram)[0])
        XCTAssertEqual(fresh.accessToken, "NEW")
        XCTAssertEqual(fresh.issuedAt, now)
        XCTAssertEqual(accounts.token(accounts.accounts(on: .instagram)[0])?.accessToken, "NEW")
        XCTAssertTrue(t.urls[0].hasSuffix("/oauth/instagram/refresh"))
    }

    func testFreshTokenLeavesYoungTokenAlone() async throws {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let accounts = AccountStore(root: store.root, secrets: MemorySecretStore())
        try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "OLD", expiresAt: now.addingTimeInterval(50 * 86_400), userID: "1", issuedAt: now.addingTimeInterval(-3600)))
        let t = MockTransport { _ in ("{}", 500) }
        let coord = PostCoordinator(store: store, accounts: accounts, transport: t, sleep: noSleep, now: { now })
        let fresh = try await coord.freshToken(accounts.accounts(on: .instagram)[0])
        XCTAssertEqual(fresh.accessToken, "OLD")
        XCTAssertEqual(t.requests.count, 0)
    }

    func testFreshTokenKeepsWorkingTokenWhenRefreshFails() async throws {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let accounts = AccountStore(root: store.root, secrets: MemorySecretStore())
        try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "OLD", expiresAt: now.addingTimeInterval(50 * 86_400), userID: "1", issuedAt: now.addingTimeInterval(-2 * 86_400)))
        let coord = PostCoordinator(store: store, accounts: accounts, transport: MockTransport { _ in ("{}", 500) }, sleep: noSleep, now: { now })
        let fresh = try await coord.freshToken(accounts.accounts(on: .instagram)[0])
        XCTAssertEqual(fresh.accessToken, "OLD")
    }

    func testTikTokRefreshesWithinAnHour() async throws {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let accounts = AccountStore(root: store.root, secrets: MemorySecretStore())
        try accounts.addAccount(.tiktok, token: OAuthToken(accessToken: "OLD", refreshToken: "R", expiresAt: now.addingTimeInterval(1800), userID: "o"))
        let t = MockTransport { _ in (#"{"access_token":"NEW","refresh_token":"R2","expires_in":86400,"user_id":"o"}"#, 200) }
        let coord = PostCoordinator(store: store, accounts: accounts, transport: t, sleep: noSleep, now: { now })
        let fresh = try await coord.freshToken(accounts.accounts(on: .tiktok)[0])
        XCTAssertEqual(fresh.accessToken, "NEW")
        XCTAssertEqual(fresh.refreshToken, "R2")
    }

    // MARK: 5. TikTok pending is not posted

    func tiktokCoordinator(status: String) throws -> (PostCoordinator, DraftStore, Draft, MockTransport) {
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let accounts = AccountStore(root: store.root, secrets: MemorySecretStore())
        try accounts.addAccount(.tiktok, token: OAuthToken(accessToken: "tok", userID: "o"))
        let t = MockTransport { r in
            let u = r.url!.absoluteString
            if r.httpMethod == "PUT" { return (#"{"url":"https://p.example/i/1.jpg"}"#, 201) }
            if u.contains("creator_info") { return (#"{"data":{"privacy_level_options":["SELF_ONLY"]},"error":{"code":"ok"}}"#, 200) }
            if u.contains("content/init") { return (#"{"data":{"publish_id":"P"},"error":{"code":"ok"}}"#, 200) }
            return (#"{"data":{"status":"\#(status)"},"error":{"code":"ok"}}"#, 200)
        }
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        return (PostCoordinator(store: store, accounts: accounts, transport: t, sleep: noSleep), store, d, t)
    }

    func testTikTokInboxIsPendingNotPosted() async throws {
        let (coord, store, d, _) = try tiktokCoordinator(status: "SEND_TO_USER_INBOX")
        let results = await coord.post(d, to: [.tiktok], tiktokMode: .inboxDraft)
        XCTAssertTrue(results[0].ok)
        XCTAssertFalse(results[0].posted)
        XCTAssertTrue(results[0].outcome?.note.contains("TikTok drafts") ?? false)
        let after = try store.get(d.id)
        XCTAssertEqual(after.status, .waiting)
        XCTAssertNil(after.postedTo)
        XCTAssertEqual(after.pendingPlatforms, ["tiktok"])
    }

    func testTikTokStillProcessingIsPendingNotPosted() async throws {
        let (coord, store, d, _) = try tiktokCoordinator(status: "PROCESSING_UPLOAD")
        let results = await coord.post(d, to: [.tiktok])
        XCTAssertFalse(results[0].posted)
        XCTAssertTrue(results[0].outcome?.note.contains("still processing") ?? false)
        let after = try store.get(d.id)
        XCTAssertNotEqual(after.status, .posted)
        XCTAssertEqual(after.pendingPlatforms, ["tiktok"])
    }

    func testTikTokCompleteIsPostedAndClearsPending() async throws {
        let (coord, store, d, _) = try tiktokCoordinator(status: "PUBLISH_COMPLETE")
        try coord.markPending(d.id, ["tiktok"])
        let results = await coord.post(try store.get(d.id), to: [.tiktok])
        XCTAssertTrue(results[0].posted)
        let after = try store.get(d.id)
        XCTAssertEqual(after.status, .posted)
        XCTAssertEqual(after.postedTo, ["tiktok"])
        XCTAssertNil(after.pendingPlatforms)
    }

    // MARK: 6. Lock file

    func testLockIsExclusiveAndReleasable() throws {
        let a = try XCTUnwrap(PostLock.acquire(root: tmp, id: "abcdef12"))
        XCTAssertNil(PostLock.acquire(root: tmp, id: "abcdef12"))
        XCTAssertNotNil(PostLock.acquire(root: tmp, id: "12345678"))
        a.release()
        XCTAssertNotNil(PostLock.acquire(root: tmp, id: "abcdef12"))
    }

    func testStaleLockIsTakenOver() throws {
        let url = PostLock.url(root: tmp, id: "abcdef12")
        _ = try XCTUnwrap(PostLock.acquire(root: tmp, id: "abcdef12"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-11 * 60)], ofItemAtPath: url.path)
        XCTAssertNotNil(PostLock.acquire(root: tmp, id: "abcdef12"))
    }

    func testCoordinatorRefusesWhileDraftIsLocked() async throws {
        let t = okTransport()
        let (_, store, accounts) = try makeServer(autoPost: true, autoApprove: true, transport: t)
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        _ = try XCTUnwrap(PostLock.acquire(root: store.root, id: d.id))
        let coord = PostCoordinator(store: store, accounts: accounts, transport: t, sleep: noSleep)
        let results = await coord.post(d, to: [.instagram])
        XCTAssertNil(results[0].outcome)
        XCTAssertTrue(results[0].error?.contains("already being posted") ?? false)
        XCTAssertEqual(t.requests.count, 0)
    }

    func testLockIsReleasedAfterPosting() async throws {
        let t = okTransport()
        let (_, store, accounts) = try makeServer(autoPost: true, autoApprove: true, transport: t)
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        let coord = PostCoordinator(store: store, accounts: accounts, transport: t, sleep: noSleep)
        _ = await coord.post(d, to: [.instagram])
        XCTAssertFalse(FileManager.default.fileExists(atPath: PostLock.url(root: store.root, id: d.id).path))
    }

    func testAlreadyPostedPlatformIsNotPostedTwice() async throws {
        let t = okTransport()
        let (_, store, accounts) = try makeServer(autoPost: true, autoApprove: true, transport: t)
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        let coord = PostCoordinator(store: store, accounts: accounts, transport: t, sleep: noSleep)
        try coord.markPosted(d.id, to: ["instagram"])
        let results = await coord.post(d, to: [.instagram])
        XCTAssertNil(results[0].outcome)
        XCTAssertEqual(t.requests.count, 0)
    }

    // MARK: 7. Keychain never deletes before saving

    func testKeychainUpsertOnlyAddsWhenNothingToUpdate() throws {
        var added = 0
        try KeychainStore.upsert(update: { errSecSuccess }, add: { added += 1; return errSecSuccess })
        XCTAssertEqual(added, 0)
        try KeychainStore.upsert(update: { errSecItemNotFound }, add: { added += 1; return errSecSuccess })
        XCTAssertEqual(added, 1)
    }

    func testKeychainUpsertFailureThrowsWithoutAdding() {
        var added = 0
        XCTAssertThrowsError(try KeychainStore.upsert(update: { errSecInteractionNotAllowed }, add: { added += 1; return errSecSuccess }))
        XCTAssertEqual(added, 0)
        XCTAssertThrowsError(try KeychainStore.upsert(update: { errSecItemNotFound }, add: { errSecDuplicateItem }))
    }

    // MARK: 8. TikTok privacy

    func tiktokPost(chosen: String?, options: [String]) async throws -> (PostOutcome, MockTransport) {
        let t = MockTransport { r in
            let u = r.url!.absoluteString
            let list = options.map { "\"\($0)\"" }.joined(separator: ",")
            if u.contains("creator_info") { return (#"{"data":{"privacy_level_options":[\#(list)]},"error":{"code":"ok"}}"#, 200) }
            if u.contains("content/init") { return (#"{"data":{"publish_id":"P"},"error":{"code":"ok"}}"#, 200) }
            return (#"{"data":{"status":"PUBLISH_COMPLETE"},"error":{"code":"ok"}}"#, 200)
        }
        let p = chosen.map { TikTokPoster(token: OAuthToken(accessToken: "t", userID: "o"), transport: t, sleep: noSleep, privacy: $0) }
            ?? TikTokPoster(token: OAuthToken(accessToken: "t", userID: "o"), transport: t, sleep: noSleep)
        let o = try await p.post(title: "T", caption: "C", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .direct)
        return (o, t)
    }

    func privacySent(_ t: MockTransport) throws -> String? {
        let r = try XCTUnwrap(t.requests.first { $0.url!.absoluteString.contains("content/init") })
        return (HTTP.json(try XCTUnwrap(r.httpBody))["post_info"] as? [String: Any])?["privacy_level"] as? String
    }

    func testTikTokDefaultsToOnlyMeEvenWhenPublicIsAllowed() async throws {
        let (_, t) = try await tiktokPost(chosen: nil, options: ["PUBLIC_TO_EVERYONE", "SELF_ONLY"])
        XCTAssertEqual(try privacySent(t), "SELF_ONLY")
    }

    func testTikTokUsesTheChosenLevel() async throws {
        let (_, t) = try await tiktokPost(chosen: "PUBLIC_TO_EVERYONE", options: ["PUBLIC_TO_EVERYONE", "SELF_ONLY"])
        XCTAssertEqual(try privacySent(t), "PUBLIC_TO_EVERYONE")
    }

    func testTikTokRefusesALevelTheAccountDoesNotAllow() async throws {
        do { _ = try await tiktokPost(chosen: "PUBLIC_TO_EVERYONE", options: ["SELF_ONLY"]); XCTFail() }
        catch { XCTAssertTrue("\(error)".contains("Settings")) }
    }

    func testOldAccountsFileStillLoadsAndDefaultsPrivacy() throws {
        let old = #"{"instagramAppID":"ID","tiktokClientKey":"","redirectURIs":{},"handles":{"instagram":"@x"},"host":{"endpoint":"","region":"auto","bucket":"","publicBaseURL":"","accessKeyID":""}}"#
        try Data(old.utf8).write(to: tmp.appendingPathComponent("accounts.json"))
        let c = AccountStore(root: tmp, secrets: MemorySecretStore()).config()
        XCTAssertEqual(c.legacyHandles["instagram"], "@x")
        XCTAssertEqual(c.tiktokPrivacy, "SELF_ONLY")
        XCTAssertFalse(c.tiktokPostsPublicly)
    }

    func testCoordinatorPassesChosenPrivacy() async throws {
        let (coord, _, d, t) = try tiktokCoordinator(status: "PUBLISH_COMPLETE")
        var c = coord.accounts.config(); c.tiktokPrivacy = "PUBLIC_TO_EVERYONE"; c.tiktokPostsPublicly = true; try coord.accounts.save(c)
        let results = await coord.post(d, to: [.tiktok])
        // The mock account only allows SELF_ONLY, so the chosen level is refused instead of swapped.
        XCTAssertNil(results[0].outcome)
        XCTAssertTrue(results[0].error?.contains("Settings") ?? false)
        XCTAssertFalse(t.urls.contains { $0.contains("content/init") })
    }

    // MARK: 9. Copy

    func testInstructionsDoNotClaimNothingIsEverPosted() throws {
        let server = MCPServer(store: DraftStore(root: tmp.appendingPathComponent("s")), approvedRoot: tmp.appendingPathComponent("a"))
        let reply = try XCTUnwrap(server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#))
        XCTAssertFalse(reply.contains("Nothing is ever posted"))
        XCTAssertTrue(reply.contains("only approved drafts"))
    }
}

final class OfficialPostingTests: XCTestCase {
    var tmp: URL!
    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-official-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    /// Default TikTok mode is "To my drafts": MEDIA_UPLOAD through the server's pictures, pending, never marked posted.
    func testTikTokDefaultsToDraftsAndStaysPending() async throws {
        let store = DraftStore(root: tmp)
        let accounts = AccountStore(root: tmp, secrets: MemorySecretStore())
        try accounts.addAccount(.tiktok, token: OAuthToken(accessToken: "tok", userID: "o"))
        let t = MockTransport { r in
            let u = r.url!.absoluteString
            if r.httpMethod == "PUT" { return (#"{"url":"https://growmyfeed-auth.pages.dev/i/a.jpg"}"#, 201) }
            if u.contains("content/init") { return (#"{"data":{"publish_id":"P"},"error":{"code":"ok"}}"#, 200) }
            return (#"{"data":{"status":"SEND_TO_USER_INBOX"},"error":{"code":"ok"}}"#, 200)
        }
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        let results = await PostCoordinator(store: store, accounts: accounts, transport: t, sleep: { _ in }).post(d, to: [.tiktok])
        XCTAssertTrue(results[0].ok && !results[0].posted)
        XCTAssertTrue(results[0].outcome?.note.contains("TikTok drafts") ?? false)
        let init_ = try XCTUnwrap(t.requests.first { $0.url!.absoluteString.contains("content/init") })
        XCTAssertEqual(HTTP.json(try XCTUnwrap(init_.httpBody))["post_mode"] as? String, "MEDIA_UPLOAD")
        XCTAssertTrue(t.bodyString(t.urls.firstIndex { $0.contains("content/init") }!).contains("growmyfeed-auth.pages.dev") && t.bodyString(t.urls.firstIndex { $0.contains("content/init") }!).contains("a.jpg"))
        XCTAssertFalse(t.urls.contains { $0.contains("creator_info") })
        XCTAssertEqual(try store.get(d.id).pendingPlatforms, ["tiktok"])
    }
}
