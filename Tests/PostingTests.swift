import XCTest

final class MockTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var requests: [URLRequest] = []
    let handler: @Sendable (URLRequest) -> (String, Int)
    init(_ handler: @escaping @Sendable (URLRequest) -> (String, Int)) { self.handler = handler }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        lock.withLock { requests.append(request) }
        let (body, status) = handler(request)
        return (Data(body.utf8), status)
    }

    var urls: [String] { lock.withLock { requests.map { $0.url!.absoluteString } } }
    func bodyString(_ i: Int) -> String { lock.withLock { String(decoding: requests[i].httpBody ?? Data(), as: UTF8.self) } }
}

final class PostingTests: XCTestCase {
    var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-post-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    let noSleep: @Sendable (TimeInterval) async -> Void = { _ in }

    func testWorkerUploadPutsJPEGAndReturnsAddress() async throws {
        let t = MockTransport { _ in (#"{"url":"https://growmyfeed-auth.pages.dev/i/x.jpg"}"#, 201) }
        let host = WorkerImageHost(server: ServerConfig(), transport: t)
        let url = try await host.upload(Data("x".utf8), key: "k", contentType: "image/jpeg")
        XCTAssertEqual(url.absoluteString, "https://growmyfeed-auth.pages.dev/i/x.jpg")
        let r = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(r.httpMethod, "PUT")
        XCTAssertTrue(r.url!.absoluteString.hasPrefix("https://growmyfeed-auth.pages.dev/upload/") && r.url!.absoluteString.hasSuffix(".jpg"))
        XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
    }

    func testWorkerUploadFailures() async throws {
        let limited = WorkerImageHost(server: ServerConfig(), transport: MockTransport { _ in ("{}", 429) })
        do { _ = try await limited.upload(Data(), key: "k", contentType: "image/jpeg"); XCTFail() } catch { XCTAssertTrue("\(error)".contains("Too many")) }
        let bad = WorkerImageHost(server: ServerConfig(), transport: MockTransport { _ in ("denied", 415) })
        do { _ = try await bad.upload(Data(), key: "k", contentType: "image/jpeg"); XCTFail() } catch { XCTAssertTrue("\(error)".contains("415")) }
    }

    func testServerAddressCanBeOverriddenInSettings() throws {
        XCTAssertEqual(ServerConfig.load(root: tmp).base, "https://growmyfeed-auth.pages.dev")
        try Data(#"{"server":"http://localhost:8788/"}"#.utf8).write(to: tmp.appendingPathComponent("settings.json"))
        XCTAssertEqual(ServerConfig.load(root: tmp).base, "http://localhost:8788")
        try Data(#"{"server":"http://evil.example"}"#.utf8).write(to: tmp.appendingPathComponent("settings.json"))
        XCTAssertEqual(ServerConfig.load(root: tmp).base, "https://growmyfeed-auth.pages.dev")
    }

    func testLicenseKeyIsSentToTheServer() async throws {
        try Data(#"{"licenseKey":"GMF-TEST-TEST-TEST"}"#.utf8).write(to: tmp.appendingPathComponent("settings.json"))
        let server = ServerConfig.load(root: tmp)
        let t = MockTransport { _ in (#"{"url":"https://p.example/i/x.jpg"}"#, 201) }
        _ = try await WorkerImageHost(server: server, transport: t).upload(Data("x".utf8), key: "k", contentType: "image/jpeg")
        XCTAssertEqual(t.requests[0].value(forHTTPHeaderField: "X-License-Key"), "GMF-TEST-TEST-TEST")
        XCTAssertNil(t.requests[0].value(forHTTPHeaderField: "X-License-Instance"))
        try Data(#"{"licenseKey":"GMF-TEST-TEST-TEST","licenseInstance":"ins_1"}"#.utf8).write(to: tmp.appendingPathComponent("settings.json"))
        let t2 = MockTransport { _ in (#"{"url":"https://p.example/i/x.jpg"}"#, 201) }
        _ = try await WorkerImageHost(server: ServerConfig.load(root: tmp), transport: t2).upload(Data("x".utf8), key: "k", contentType: "image/jpeg")
        XCTAssertEqual(t2.requests[0].value(forHTTPHeaderField: "X-License-Instance"), "ins_1")
        let refused = MockTransport { _ in (#"{"error":"A GrowMyFeed license is needed for this."}"#, 402) }
        do { _ = try await WorkerImageHost(server: server, transport: refused).upload(Data(), key: "k", contentType: "image/jpeg"); XCTFail() }
        catch { XCTAssertTrue("\(error)".contains("license is needed")) }
    }

    func testHealthSaysWhichPlatformsHaveKeys() async throws {
        let coord = PostCoordinator(store: DraftStore(root: tmp), accounts: AccountStore(root: tmp, secrets: MemorySecretStore()),
                                    transport: MockTransport { _ in (#"{"tiktok":false,"instagram":true,"upload":true}"#, 200) })
        let h = await coord.health()
        XCTAssertEqual(h?.ready(.tiktok), false)
        XCTAssertEqual(h?.ready(.instagram), true)
        let down = PostCoordinator(store: DraftStore(root: tmp), accounts: AccountStore(root: tmp, secrets: MemorySecretStore()),
                                   transport: MockTransport { _ in ("", 500) })
        let none = await down.health()
        XCTAssertNil(none)
    }

    func testInstagramCarouselOrder() async throws {
        let counter = Counter()
        let t = MockTransport { r in
            let u = r.url!.absoluteString
            if u.contains("/media_publish") { return (#"{"id":"POST1"}"#, 200) }
            if u.contains("status_code") { return (#"{"status_code":"FINISHED"}"#, 200) }
            return (#"{"id":"C\#(counter.next())"}"#, 200)
        }
        let p = InstagramPoster(token: OAuthToken(accessToken: "tok", userID: "42"), transport: t, sleep: noSleep)
        let urls = ["https://p/1.jpg", "https://p/2.jpg"].map { URL(string: $0)! }
        let o = try await p.post(title: "T", caption: "Cap", imageURLs: urls, mode: .direct)
        XCTAssertEqual(o.id, "POST1")
        XCTAssertTrue(t.bodyString(0).contains("is_carousel_item=true"))
        XCTAssertTrue(t.bodyString(0).contains("image_url=https%3A%2F%2Fp%2F1.jpg"))
        let carousel = try XCTUnwrap(t.urls.indices.first { t.urls[$0].hasSuffix("/42/media") && t.bodyString($0).contains("CAROUSEL") })
        XCTAssertTrue(t.bodyString(carousel).contains("children=C1%2CC2"))
        XCTAssertTrue(t.bodyString(carousel).contains("caption=Cap"))
        XCTAssertTrue(t.urls.last!.hasSuffix("/42/media_publish"))
        XCTAssertTrue(t.bodyString(t.urls.count - 1).contains("creation_id=C3"))
    }

    func testInstagramErrorSurfaces() async throws {
        let t = MockTransport { _ in (#"{"error":{"message":"Bad image"}}"#, 400) }
        let p = InstagramPoster(token: OAuthToken(accessToken: "t", userID: "1"), transport: t, sleep: noSleep)
        do { _ = try await p.post(title: "", caption: "", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .direct); XCTFail() }
        catch { XCTAssertTrue("\(error)".contains("Bad image")) }
    }

    func testTikTokDirectPostBody() async throws {
        let t = MockTransport { r in
            let u = r.url!.absoluteString
            if u.contains("creator_info") { return (#"{"data":{"privacy_level_options":["SELF_ONLY"]},"error":{"code":"ok"}}"#, 200) }
            if u.contains("content/init") { return (#"{"data":{"publish_id":"PUB"},"error":{"code":"ok"}}"#, 200) }
            return (#"{"data":{"status":"PUBLISH_COMPLETE"},"error":{"code":"ok"}}"#, 200)
        }
        let p = TikTokPoster(token: OAuthToken(accessToken: "tok", userID: "o"), transport: t, sleep: noSleep)
        let o = try await p.post(title: "Title", caption: "Cap", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .direct)
        XCTAssertEqual(o.id, "PUB")
        XCTAssertTrue(o.note.contains("Only you"))
        let init1 = try XCTUnwrap(t.requests.first { $0.url!.absoluteString.contains("content/init") })
        XCTAssertEqual(init1.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        let body = HTTP.json(try XCTUnwrap(init1.httpBody))
        XCTAssertEqual(body["post_mode"] as? String, "DIRECT_POST")
        XCTAssertEqual(body["media_type"] as? String, "PHOTO")
        XCTAssertEqual((body["post_info"] as? [String: Any])?["privacy_level"] as? String, "SELF_ONLY")
        XCTAssertEqual((body["source_info"] as? [String: Any])?["source"] as? String, "PULL_FROM_URL")
    }

    func testTikTokInboxDraftSkipsCreatorInfo() async throws {
        let t = MockTransport { r in
            r.url!.absoluteString.contains("content/init") ? (#"{"data":{"publish_id":"P"},"error":{"code":"ok"}}"#, 200)
                : (#"{"data":{"status":"SEND_TO_USER_INBOX"},"error":{"code":"ok"}}"#, 200)
        }
        let p = TikTokPoster(token: OAuthToken(accessToken: "tok", userID: "o"), transport: t, sleep: noSleep)
        let o = try await p.post(title: "T", caption: "C", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .inboxDraft)
        XCTAssertTrue(o.note.contains("TikTok drafts"))
        XCTAssertFalse(t.urls.contains { $0.contains("creator_info") })
        let body = HTTP.json(try XCTUnwrap(t.requests.first?.httpBody))
        XCTAssertEqual(body["post_mode"] as? String, "MEDIA_UPLOAD")
    }

    private func tiktokPoster(_ t: MockTransport, sleeps: Counter? = nil) -> TikTokPoster {
        TikTokPoster(token: OAuthToken(accessToken: "tok", userID: "o"), transport: t, sleep: { _ in _ = sleeps?.next() })
    }

    func testTikTokLimitFallsBackToInboxDraft() async throws {
        let t = MockTransport { r in
            let u = r.url!.absoluteString
            if u.contains("creator_info") { return (#"{"data":{"privacy_level_options":["SELF_ONLY"]},"error":{"code":"ok"}}"#, 200) }
            if u.contains("content/init") {
                let direct = String(decoding: r.httpBody ?? Data(), as: UTF8.self).contains("DIRECT_POST")
                return direct ? (#"{"data":{},"error":{"code":"spam_risk_too_many_posts","message":"limit"}}"#, 403)
                    : (#"{"data":{"publish_id":"P"},"error":{"code":"ok"}}"#, 200)
            }
            return (#"{"data":{"status":"SEND_TO_USER_INBOX"},"error":{"code":"ok"}}"#, 200)
        }
        let o = try await tiktokPoster(t).post(title: "T", caption: "C", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .direct)
        XCTAssertEqual(o.note, "TikTok's daily limit is reached, so this went to your TikTok drafts. Open TikTok to post it.")
        XCTAssertTrue(o.pending)
        let modes = (0..<t.requests.count).filter { t.urls[$0].contains("content/init") }.map { t.bodyString($0).contains("DIRECT_POST") }
        XCTAssertEqual(modes, [true, false])
    }

    func testTikTokBusyRetriesThreeTimesThenFailsClearly() async throws {
        let t = MockTransport { r in
            r.url!.absoluteString.contains("creator_info") ? (#"{"data":{"privacy_level_options":["SELF_ONLY"]},"error":{"code":"ok"}}"#, 200)
                : (#"{"error":{"code":"rate_limit_exceeded","message":"busy"}}"#, 429)
        }
        let sleeps = Counter()
        do { _ = try await tiktokPoster(t, sleeps: sleeps).post(title: "T", caption: "C", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .direct); XCTFail("should fail") }
        catch { XCTAssertTrue("\(error)".contains("busy right now"), "\(error)") }
        XCTAssertEqual(t.urls.filter { $0.contains("content/init") }.count, 4)
        XCTAssertEqual(sleeps.next(), 4)
    }

    func testTikTokBusyThenSucceeds() async throws {
        let n = Counter()
        let t = MockTransport { r in
            if r.url!.absoluteString.contains("content/init") { return n.next() == 1 ? ("", 429) : (#"{"data":{"publish_id":"P"},"error":{"code":"ok"}}"#, 200) }
            return (#"{"data":{"status":"SEND_TO_USER_INBOX"},"error":{"code":"ok"}}"#, 200)
        }
        let o = try await tiktokPoster(t).post(title: "T", caption: "C", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .inboxDraft)
        XCTAssertEqual(o.id, "P")
        XCTAssertEqual(t.urls.filter { $0.contains("content/init") }.count, 2)
    }

    func testTikTokInitServerErrorIsNotRetriedAndStaysPending() async throws {
        let t = MockTransport { _ in ("", 503) }
        let o = try await tiktokPoster(t).post(title: "T", caption: "C", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .inboxDraft)
        XCTAssertTrue(o.pending)
        XCTAssertEqual(o.note, "TikTok didn't answer. Check TikTok before trying again.")
        XCTAssertEqual(t.requests.count, 1)
    }

    func testTikTokNeverRetriesTheInitAfterAPublishID() async throws {
        let t = MockTransport { r in
            r.url!.absoluteString.contains("content/init") ? (#"{"data":{"publish_id":"P"},"error":{"code":"ok"}}"#, 200) : ("", 503)
        }
        _ = try await tiktokPoster(t).post(title: "T", caption: "C", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .inboxDraft)
        XCTAssertEqual(t.urls.filter { $0.contains("content/init") }.count, 1)
    }

    func testTikTokStatusErrorsAfterPublishIDStayPendingNotFailed() async throws {
        let t = MockTransport { r in
            r.url!.absoluteString.contains("content/init") ? (#"{"data":{"publish_id":"P"},"error":{"code":"ok"}}"#, 200) : ("", 503)
        }
        let o = try await tiktokPoster(t).post(title: "T", caption: "C", imageURLs: [URL(string: "https://p/1.jpg")!], mode: .inboxDraft)
        XCTAssertTrue(o.pending)
        XCTAssertTrue(o.note.contains("check TikTok before posting again") || o.note.contains("Check TikTok before posting again"), o.note)
        XCTAssertEqual(t.urls.filter { $0.contains("content/init") }.count, 1)
    }

    func testAgentDoesNotRepostWhileTikTokIsPending() throws {
        let t = MockTransport { _ in ("{}", 500) }
        let (s, store, accounts) = try makeServer(autoPost: true, connected: false, transport: t)
        try accounts.addAccount(.tiktok, token: OAuthToken(accessToken: "t", userID: "1"))
        var d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "one")])
        d.pendingPlatforms = ["tiktok"]
        try store.save(d)
        try store.setStatus(d.id, .approved)
        let out = try call(s, "post_draft", ["id": d.id, "platforms": ["tiktok"]])
        XCTAssertTrue(out.contains("still processing"), out)
        XCTAssertEqual(t.requests.count, 0)
    }

    func testServerAuthStartURLAndTokenExchangeThroughServer() async throws {
        let t = MockTransport { _ in (#"{"access_token":"A","refresh_token":"R","expires_in":7200,"user_id":"OID"}"#, 200) }
        let auth = ServerAuth(platform: .tiktok, transport: t, now: { Date(timeIntervalSince1970: 0) })
        let pkce = PKCE(verifier: "v")
        let url = try auth.authorizeURL(state: "S", pkce: pkce).absoluteString
        XCTAssertTrue(url.hasPrefix("https://growmyfeed-auth.pages.dev/oauth/tiktok/start?"))
        XCTAssertTrue(url.contains("state=S") && url.contains("challenge=\(pkce.challenge)"))
        let tok = try await auth.token(fromCallback: URL(string: "growmyfeed://oauth/tiktok?code=XYZ&state=S")!, state: "S", pkce: pkce)
        XCTAssertEqual(tok.accessToken, "A")
        XCTAssertEqual(tok.refreshToken, "R")
        XCTAssertEqual(tok.userID, "OID")
        XCTAssertEqual(tok.expiresAt, Date(timeIntervalSince1970: 7200))
        XCTAssertEqual(t.urls[0], "https://growmyfeed-auth.pages.dev/oauth/tiktok/token")
        let sent = HTTP.json(try XCTUnwrap(t.requests[0].httpBody))
        XCTAssertEqual(sent["code"] as? String, "XYZ")
        XCTAssertEqual(sent["code_verifier"] as? String, "v")
        XCTAssertNil(sent["client_secret"])
    }

    func testCallbackChecksStateAndErrors() async throws {
        let auth = ServerAuth(platform: .instagram, transport: MockTransport { _ in ("{}", 200) })
        do { _ = try await auth.token(fromCallback: URL(string: "growmyfeed://x?code=1&state=BAD")!, state: "S", pkce: PKCE()); XCTFail() }
        catch { XCTAssertTrue("\(error)".contains("state")) }
        do { _ = try await auth.token(fromCallback: URL(string: "growmyfeed://x?error=access_denied&state=S")!, state: "S", pkce: PKCE()); XCTFail() }
        catch { XCTAssertTrue("\(error)".contains("not completed")) }
    }

    func testServerWithoutKeysSaysComingSoon() async throws {
        let auth = ServerAuth(platform: .tiktok, transport: MockTransport { _ in (#"{"error":"tiktok sign-in is not set up yet"}"#, 503) })
        do { _ = try await auth.token(fromCallback: URL(string: "growmyfeed://x?code=1&state=S")!, state: "S", pkce: PKCE()); XCTFail() }
        catch { XCTAssertTrue("\(error)".contains("Coming soon"), "\(error)") }
    }

    func testAccountStoreKeepsSecretsOutOfTheFile() throws {
        let secrets = MemorySecretStore()
        let a = AccountStore(root: tmp, secrets: secrets)
        let acc = try a.addAccount(.instagram, token: OAuthToken(accessToken: "TOK", userID: "1"), handle: "@kettle")
        let file = try String(contentsOf: tmp.appendingPathComponent("accounts.json"), encoding: .utf8)
        XCTAssertTrue(file.contains("@kettle"))
        XCTAssertFalse(file.contains("TOK"))
        XCTAssertTrue(a.isConnected(.instagram))
        XCTAssertNotNil(secrets.get("instagram.\(acc.id).token"))
        try a.disconnect(acc.id)
        XCTAssertFalse(a.isConnected(.instagram))
        XCTAssertNil(a.account(acc.id))
    }

    // MARK: Agent tool

    func makeServer(autoPost: Bool, autoApprove: Bool = true, connected: Bool, transport: HTTPTransport = MockTransport { _ in ("{}", 500) }) throws -> (MCPServer, DraftStore, AccountStore) {
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let accounts = AccountStore(root: store.root, secrets: MemorySecretStore())
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["autoPost": autoPost, "autoApprove": autoApprove]).write(to: store.root.appendingPathComponent("settings.json"))
        if connected { try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "t", userID: "1")) }
        return (MCPServer(store: store, approvedRoot: tmp.appendingPathComponent("approved"), accounts: accounts, transport: transport), store, accounts)
    }

    func call(_ s: MCPServer, _ name: String, _ args: [String: Any]) throws -> String {
        try s.tools.call(name, args)
    }

    func testPostDraftOnlyPlansWhenNotAllowed() throws {
        let (s, store, _) = try makeServer(autoPost: false, connected: true)
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        let when = "2099-01-01T10:00:00Z"
        let out = try call(s, "post_draft", ["id": d.id, "platforms": ["instagram"], "when": when])
        XCTAssertTrue(out.hasPrefix("Nothing was posted"))
        let after = try store.get(d.id)
        XCTAssertEqual(after.status, .waiting)
        XCTAssertNil(after.postedAt)
        XCTAssertNotNil(after.scheduled)
        XCTAssertEqual(after.platforms, ["Instagram"])
        let t = (s.tools.transport as? MockTransport)
        XCTAssertEqual(t?.requests.count, 0)
    }

    func testPostDraftFailsPlainlyWhenUploadFails() throws {
        let (s, store, _) = try makeServer(autoPost: true, connected: true)
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")])
        let out = try call(s, "post_draft", ["id": d.id, "platforms": ["instagram"]])
        XCTAssertTrue(out.contains("failed"))
        XCTAssertEqual(try store.get(d.id).status, .approved)
    }

    func testPostDraftPostsWhenAllowed() throws {
        let counter = Counter()
        let t = MockTransport { r in
            let u = r.url!.absoluteString
            if r.httpMethod == "PUT" { return (#"{"url":"https://p.example/i/\#(counter.next()).jpg"}"#, 201) }
            if u.contains("/media_publish") { return (#"{"id":"LIVE"}"#, 200) }
            if u.contains("status_code") { return (#"{"status_code":"FINISHED"}"#, 200) }
            return (#"{"id":"C\#(counter.next())"}"#, 200)
        }
        let (s, store, _) = try makeServer(autoPost: true, connected: true, transport: t)
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "one"), Slide(imagePath: "", text: "two")])
        let out = try call(s, "post_draft", ["id": d.id, "platforms": ["Instagram"]])
        XCTAssertTrue(out.contains("Posted on Instagram"), out)
        let after = try store.get(d.id)
        XCTAssertEqual(after.status, .posted)
        XCTAssertNotNil(after.postedAt)
        XCTAssertEqual(after.postedTo, ["instagram"])
        XCTAssertEqual(t.requests.filter { $0.httpMethod == "PUT" }.count, 2)
    }

    func testAgentPostDraftGoesToTikTokDraftsUnlessLive() throws {
        for live in [false, true] {
            let counter = Counter()
            let t = MockTransport { r in
                let u = r.url!.absoluteString
                if r.httpMethod == "PUT" { return (#"{"url":"https://p.example/i/\#(counter.next()).jpg"}"#, 201) }
                if u.contains("creator_info") { return (#"{"data":{"privacy_level_options":["SELF_ONLY"]},"error":{"code":"ok"}}"#, 200) }
                if u.contains("content/init") { return (#"{"data":{"publish_id":"P"},"error":{"code":"ok"}}"#, 200) }
                return (#"{"data":{"status":"PUBLISH_COMPLETE"},"error":{"code":"ok"}}"#, 200)
            }
            let (s, store, accounts) = try makeServer(autoPost: true, connected: false, transport: t)
            try accounts.addAccount(.tiktok, token: OAuthToken(accessToken: "t", userID: "1"))
            var cfg = accounts.config(); cfg.tiktokPostsPublicly = true; try accounts.save(cfg)
            let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "one")])
            _ = try call(s, "post_draft", live ? ["id": d.id, "platforms": ["tiktok"], "live": true] : ["id": d.id, "platforms": ["tiktok"]])
            let initIndex = try XCTUnwrap(t.urls.firstIndex { $0.contains("content/init") })
            XCTAssertTrue(t.bodyString(initIndex).contains(live ? "DIRECT_POST" : "MEDIA_UPLOAD"), "live=\(live)")
        }
    }

    func testLiveNeverOverridesTheUsersDraftsSetting() throws {
        let t = MockTransport { r in
            let u = r.url!.absoluteString
            if r.httpMethod == "PUT" { return (#"{"url":"https://p.example/i/x.jpg"}"#, 201) }
            if u.contains("content/init") { return (#"{"data":{"publish_id":"P"},"error":{"code":"ok"}}"#, 200) }
            return (#"{"data":{"status":"SEND_TO_USER_INBOX"},"error":{"code":"ok"}}"#, 200)
        }
        let (s, store, accounts) = try makeServer(autoPost: true, connected: false, transport: t)
        try accounts.addAccount(.tiktok, token: OAuthToken(accessToken: "t", userID: "1"))
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "one")])
        let out = try call(s, "post_draft", ["id": d.id, "platforms": ["tiktok"], "live": true])
        let i = try XCTUnwrap(t.urls.firstIndex { $0.contains("content/init") })
        XCTAssertTrue(t.bodyString(i).contains("MEDIA_UPLOAD"))
        XCTAssertTrue(out.contains("The user set TikTok to drafts, so this went to drafts."), out)
    }

    func testListAccounts() throws {
        let (s, _, _) = try makeServer(autoPost: false, connected: true)
        let out = try call(s, "list_accounts", [:])
        XCTAssertTrue(out.contains("account ") && out.contains(": instagram "))
        XCTAssertTrue(out.contains("tiktok: not connected"))
        XCTAssertTrue(out.contains("not allowed"))
    }

    func testPostDraftRejectsBadInput() throws {
        let (s, _, _) = try makeServer(autoPost: true, connected: true)
        XCTAssertThrowsError(try call(s, "post_draft", ["id": "nope", "platforms": ["instagram"]]))
        XCTAssertThrowsError(try call(s, "post_draft", ["id": "abcdef12", "platforms": ["myspace"]]))
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}
