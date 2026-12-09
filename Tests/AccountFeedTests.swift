import XCTest

final class AccountFeedTests: XCTestCase {
    var tmp: URL!
    var root: URL { tmp.appendingPathComponent("store") }

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-feed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    func token(_ user: String) -> OAuthToken { OAuthToken(accessToken: "t-\(user)", userID: user) }

    func store() -> AccountStore { AccountStore(root: root, secrets: MemorySecretStore()) }

    func twoAccounts(_ accounts: AccountStore) throws -> (Account, Account) {
        let a = try accounts.addAccount(.instagram, token: token("u1"), handle: "@tea")
        let b = try accounts.addAccount(.tiktok, token: token("u2"), handle: "@bikes")
        return (a, b)
    }

    func server(_ accounts: AccountStore) -> MCPServer {
        MCPServer(store: DraftStore(root: root), approvedRoot: tmp.appendingPathComponent("approved"), accounts: accounts)
    }

    func call(_ s: MCPServer, _ name: String, _ args: [String: Any]) throws -> (text: String, isError: Bool) {
        let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": args]]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: req), as: UTF8.self)
        let r = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(s.handle(line: line)).utf8)) as? [String: Any])
        let res = try XCTUnwrap(r["result"] as? [String: Any])
        return (try XCTUnwrap((res["content"] as? [[String: Any]])?.first?["text"] as? String), res["isError"] as? Bool ?? false)
    }

    // MARK: Migration

    func testAppWideValuesBecomeEveryAccountsFeedOnce() throws {
        try FeedBrief(about: "Tea shop", voice: ["Calm"], platforms: ["Instagram"], language: "German").save(to: root)
        let accounts = store()
        let (a, b) = try twoAccounts(accounts)
        let legacy = AccountFeed.legacy(root: root, imageFolderPath: "/pics")
        XCTAssertTrue(accounts.migrateFeeds(legacy: legacy))
        for id in [a.id, b.id] {
            let f = accounts.feed(id)
            XCTAssertEqual(f.about, "Tea shop")
            XCTAssertEqual(f.voices, ["Calm"])
            XCTAssertEqual(f.language, "German")
            XCTAssertEqual(f.imageFolderPath, "/pics")
        }
        // Idempotent: a second run, even with other values, changes nothing; one account's edit stays.
        var edited = accounts.feed(a.id)
        edited.about = "Edited"
        try accounts.setFeed(edited, for: a.id)
        XCTAssertFalse(accounts.migrateFeeds(legacy: AccountFeed(about: "Other")))
        XCTAssertEqual(accounts.feed(a.id).about, "Edited")
        XCTAssertEqual(accounts.feed(b.id).about, "Tea shop")
    }

    func testAccountAddedLaterIsNotGivenAnothersWords() throws {
        let accounts = store()
        let a = try accounts.addAccount(.instagram, token: token("u1"), handle: "@tea")
        accounts.migrateFeeds(legacy: AccountFeed(about: "Tea"))
        let b = try accounts.addAccount(.tiktok, token: token("u2"), handle: "@bikes")
        accounts.migrateFeeds(legacy: AccountFeed(about: "Tea"))
        XCTAssertEqual(accounts.feed(a.id).about, "Tea")
        XCTAssertNil(accounts.config().feeds[b.id])
        XCTAssertEqual(accounts.feed(b.id), AccountFeed())
    }

    func testNoAccountsMeansNothingToMigrate() {
        XCTAssertFalse(store().migrateFeeds(legacy: AccountFeed(about: "x")))
    }

    func testFeedsSurviveSaveAndOldFilesStillLoad() throws {
        let accounts = store()
        let a = try accounts.addAccount(.instagram, token: token("u1"), handle: "@tea")
        let f = AccountFeed(about: "A", voices: ["Bold"], imageFolderPath: "/x", imageFolderBookmark: Data([1, 2]), language: "English", morningPosts: true)
        try accounts.setFeed(f, for: a.id)
        XCTAssertEqual(accounts.feed(a.id), f)
        // A file written before feeds existed has none.
        try Data(#"{"accounts":[],"tiktokPrivacy":"SELF_ONLY"}"#.utf8).write(to: root.appendingPathComponent("accounts.json"))
        XCTAssertTrue(accounts.config().feeds.isEmpty)
    }

    func testDisconnectDropsTheFeed() throws {
        let accounts = store()
        let (a, b) = try twoAccounts(accounts)
        try accounts.setFeed(AccountFeed(about: "A"), for: a.id)
        try accounts.setFeed(AccountFeed(about: "B"), for: b.id)
        try accounts.disconnect(a.id)
        XCTAssertNil(accounts.config().feeds[a.id])
        XCTAssertEqual(accounts.feed(b.id).about, "B")
    }

    func testResolveByIdHandleOrName() throws {
        let accounts = store()
        let (a, b) = try twoAccounts(accounts)
        XCTAssertEqual(accounts.resolve(a.id)?.id, a.id)
        XCTAssertEqual(accounts.resolve("@bikes")?.id, b.id)
        XCTAssertEqual(accounts.resolve("tea")?.id, a.id)
        XCTAssertNil(accounts.resolve("@nobody"))
        XCTAssertNil(accounts.resolve(" "))
    }

    // MARK: MCP

    func testGetBriefReadsTheActiveAccountsFeedOrTheNamedOne() throws {
        let accounts = store()
        let (a, b) = try twoAccounts(accounts)
        try accounts.setFeed(AccountFeed(about: "Tea in Berlin", voices: ["Calm"]), for: a.id)
        try accounts.setFeed(AccountFeed(about: "Bikes", voices: ["Bold"], language: "French"), for: b.id)
        let s = server(accounts)
        let active = try call(s, "get_brief", [:])
        XCTAssertTrue(active.text.contains("Tea in Berlin"), active.text)
        XCTAssertTrue(active.text.contains("\"Instagram\""))
        XCTAssertFalse(active.text.contains("Bikes"))
        let other = try call(s, "get_brief", ["account": "@bikes"])
        XCTAssertTrue(other.text.contains("Bikes") && other.text.contains("French") && other.text.contains("TikTok"), other.text)
        let byID = try call(s, "get_brief", ["account": b.id])
        XCTAssertEqual(byID.text, other.text)
        let bad = try call(s, "get_brief", ["account": "@nobody"])
        XCTAssertTrue(bad.isError)
        XCTAssertTrue(bad.text.contains("list_accounts"))
    }

    func testEmptyFeedSaysSo() throws {
        let accounts = store()
        _ = try twoAccounts(accounts)
        let r = try call(server(accounts), "get_brief", [:])
        XCTAssertTrue(r.text.contains("is empty"), r.text)
    }

    func testNoAccountsStillReadsBriefJson() throws {
        try FeedBrief(about: "Old brief").save(to: root)
        let r = try call(server(store()), "get_brief", [:])
        XCTAssertTrue(r.text.contains("Old brief"))
    }

    func testListAccountsShowsEachFeedsAboutLine() throws {
        let accounts = store()
        let (a, b) = try twoAccounts(accounts)
        try accounts.setFeed(AccountFeed(about: "Tea in Berlin"), for: a.id)
        let lines = try call(server(accounts), "list_accounts", [:]).text.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains { $0.contains(a.id) && $0.contains("(active)") && $0.contains("about: Tea in Berlin") }, lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains { $0.contains(b.id) && $0.contains("(not written yet)") })
    }

    func testDraftsAreMadeAndListedPerAccount() throws {
        let accounts = store()
        let (a, b) = try twoAccounts(accounts)
        let s = server(accounts)
        let slides: [[String: Any]] = [["image": "", "text": "Hi"]]
        _ = try call(s, "make_slideshow", ["title": "For tea", "caption": "c", "slides": slides])
        _ = try call(s, "make_slideshow", ["title": "For bikes", "caption": "c", "slides": slides, "account": "@bikes"])
        let drafts = try s.tools.store.list()
        XCTAssertEqual(drafts.first { $0.title == "For tea" }?.accountID, a.id)
        XCTAssertEqual(drafts.first { $0.title == "For bikes" }?.accountID, b.id)
        let activeList = try call(s, "list_drafts", [:]).text
        XCTAssertTrue(activeList.contains("For tea") && !activeList.contains("For bikes"), activeList)
        let bikes = try call(s, "list_drafts", ["account": b.id]).text
        XCTAssertTrue(bikes.contains("For bikes") && !bikes.contains("For tea"), bikes)
        // what_works counts one account's swipes only.
        let w = try call(s, "what_works", ["account": "@bikes"]).text
        XCTAssertTrue(w.contains("waiting: 1"), w)
    }

    func testFindImagesUsesTheAccountsOwnFolder() throws {
        let accounts = store()
        let (a, b) = try twoAccounts(accounts)
        let teaDir = tmp.appendingPathComponent("tea-pics"), bikeDir = tmp.appendingPathComponent("bike-pics")
        for d in [teaDir, bikeDir] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        func image(_ dir: URL, _ name: String) throws {
            let ctx = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.3, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            try SlideRenderer.pngData(ctx.makeImage()!)!.write(to: dir.appendingPathComponent(name))
        }
        try image(teaDir, "teapot.png")
        try image(bikeDir, "bicycle.png")
        try accounts.setFeed(AccountFeed(imageFolderPath: teaDir.path), for: a.id)
        try accounts.setFeed(AccountFeed(imageFolderPath: bikeDir.path), for: b.id)
        try Data(#"{"imageFolder":"","pinterest":false}"#.utf8).write(to: root.appendingPathComponent("settings.json"))
        let s = server(accounts)
        let tea = try call(s, "find_images", ["topic": "pot"]).text
        XCTAssertTrue(tea.contains("teapot.png") && !tea.contains("bicycle.png"), tea)
        let bike = try call(s, "find_images", ["topic": "bike", "account": "@bikes"]).text
        XCTAssertTrue(bike.contains("bicycle.png") && !bike.contains("teapot.png"), bike)
    }

    func testSchedulePostCanMoveADraftToAnAccount() throws {
        let accounts = store()
        let (a, b) = try twoAccounts(accounts)
        let s = server(accounts)
        _ = try call(s, "make_slideshow", ["title": "T", "caption": "c", "slides": [["image": "", "text": "Hi"]]])
        let id = try XCTUnwrap(try s.tools.store.list().first?.id)
        let when = ISO8601DateFormatter().string(from: Date().addingTimeInterval(86_400))
        let wrong = try call(s, "schedule_post", ["id": id, "at": when, "platforms": ["Instagram"], "account": "@bikes"])
        XCTAssertTrue(wrong.isError, "@bikes is on TikTok")
        XCTAssertEqual(try s.tools.store.get(id).accountID, a.id)
        let ok = try call(s, "schedule_post", ["id": id, "at": when, "platforms": ["TikTok"], "account": "@bikes"])
        XCTAssertFalse(ok.isError, ok.text)
        XCTAssertEqual(try s.tools.store.get(id).accountID, b.id)
    }

    func testToolsTakeAnAccountArgument() throws {
        for name in ["get_brief", "find_images", "make_slideshow", "list_drafts", "what_works", "schedule_post"] {
            let t = try XCTUnwrap(MCPTools.definitions.first { $0["name"] as? String == name }, name)
            let props = try XCTUnwrap((t["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
            XCTAssertNotNil(props["account"], "\(name) takes account")
            let required = (t["inputSchema"] as? [String: Any])?["required"] as? [String] ?? []
            XCTAssertFalse(required.contains("account"))
        }
    }

    func testMCPStartMigratesTheAppWideValues() throws {
        try FeedBrief(about: "Tea shop", voice: ["Calm"]).save(to: root)
        try Data(#"{"imageFolder":"/pics"}"#.utf8).write(to: root.appendingPathComponent("settings.json"))
        let accounts = store()
        let a = try accounts.addAccount(.instagram, token: token("u1"), handle: "@tea")
        _ = server(accounts)
        XCTAssertEqual(accounts.feed(a.id).about, "Tea shop")
        XCTAssertEqual(accounts.feed(a.id).imageFolderPath, "/pics")
    }
}
