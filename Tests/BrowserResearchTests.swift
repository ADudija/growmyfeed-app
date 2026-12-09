import XCTest

final class BrowserResearchTests: XCTestCase {
    var tmp: URL!
    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-br-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    func testSignedInFromCookies() {
        typealias C = BrowserSignIn.Cookie
        XCTAssertTrue(BrowserSignIn.isSignedIn(.instagram, cookies: [C(name: "sessionid", domain: ".instagram.com", value: "abc")]))
        XCTAssertFalse(BrowserSignIn.isSignedIn(.instagram, cookies: [C(name: "sessionid", domain: ".instagram.com", value: "")]))
        XCTAssertFalse(BrowserSignIn.isSignedIn(.instagram, cookies: [C(name: "sessionid", domain: ".tiktok.com", value: "abc")]))
        XCTAssertTrue(BrowserSignIn.isSignedIn(.tiktok, cookies: [C(name: "sid_tt", domain: ".tiktok.com", value: "x")]))
        XCTAssertTrue(BrowserSignIn.isSignedIn(.tiktok, cookies: [C(name: "sessionid", domain: "www.tiktok.com", value: "x")]))
        XCTAssertFalse(BrowserSignIn.isSignedIn(.tiktok, cookies: [C(name: "ttwid", domain: ".tiktok.com", value: "x")]))
    }

    let fixture = """
    {"data":[{"type":1,"item":{"id":"111","desc":" Stop doing this ","author":{"uniqueId":"tea.lover"},
      "stats":{"playCount":250000,"diggCount":9000},"video":{"cover":"https://c/1.jpg"}}},
     {"type":1,"item":{"id":"222","desc":"5 photos","author":{"uniqueId":"leaf"},"stats":{"playCount":"1200","diggCount":"40"},
      "imagePost":{"images":[{},{},{},{},{}],"cover":{"imageURL":{"urlList":["https://c/2.jpg"]}}}}},
     {"type":4,"item":{"id":"333","author":{"uniqueId":"nostats"}}}],
     "again":{"id":"111","author":{"uniqueId":"tea.lover"},"stats":{"playCount":1}}}
    """

    func testParseTikTokItems() {
        let items = TikTokTrendParser.items(fromJSON: [fixture, "not json"])
        XCTAssertEqual(items.map(\.url), ["https://www.tiktok.com/@tea.lover/video/111", "https://www.tiktok.com/@leaf/photo/222"])
        XCTAssertEqual(items[0].hook, "Stop doing this")
        XCTAssertEqual(items[0].views, 250000)
        XCTAssertEqual(items[1].slides, 5)
        XCTAssertEqual(items[1].views, 1200)
        XCTAssertEqual(items[1].thumbnail, "https://c/2.jpg")
    }

    let igFixture = """
    {"data":{"sections":[{"media":{"code":"AbC1","like_count":5400,"caption":{"text":"5 habits\\nmore text"},
      "carousel_media":[{"image_versions2":{"candidates":[{"url":"https://i/1.jpg"}]}},{},{}]}},
     {"media":{"code":"Zz9","like_count":10,"caption":null,"image_versions2":{"candidates":[{"url":"https://i/9.jpg"}]},
      "carousel_media":[{},{}]}},
     {"media":{"code":"single","like_count":99999,"caption":{"text":"one photo"}}}]}}
    """

    func testParseInstagramCarousels() {
        let items = InstagramTrendParser.items(fromJSON: [igFixture, "not json"])
        XCTAssertEqual(items.map(\.url), ["https://www.instagram.com/p/AbC1/", "https://www.instagram.com/p/Zz9/"])
        XCTAssertEqual(items[0].platform, "instagram")
        XCTAssertEqual(items[0].hook, "5 habits")
        XCTAssertEqual(items[0].likes, 5400)
        XCTAssertEqual(items[0].slides, 3)
        XCTAssertEqual(items[0].thumbnail, "https://i/1.jpg")
        XCTAssertEqual(items[1].hook, "")
        XCTAssertEqual(items[1].thumbnail, "https://i/9.jpg")
    }

    func testInstagramTrendsMergeFromCache() throws {
        let src = TrendSource(storeRoot: tmp)
        XCTAssertTrue(try src.find("tea", platform: "instagram").items.isEmpty)
        let now = Date()
        src.store(TrendResult(items: InstagramTrendParser.items(fromJSON: [igFixture]), region: RegionCheck(country: nil), notes: [], fetchedAt: now), "Tea", "instagram")
        let r = try src.find("tea", platform: "instagram", now: now.addingTimeInterval(60))
        XCTAssertEqual(r.items.count, 2)
        XCTAssertTrue(r.notes.isEmpty)
    }

    func testTikTokTrendsCacheAndStaleNote() throws {
        let src = TrendSource(storeRoot: tmp)
        let none = try src.find("tea", platform: "tiktok")
        XCTAssertTrue(none.notes.joined().contains("connect TikTok"))
        let now = Date()
        let saved = TrendResult(items: TikTokTrendParser.items(fromJSON: [fixture]), region: RegionCheck(country: nil), notes: [], fetchedAt: now)
        src.store(saved, "Tea", "tiktok")
        let fresh = try src.find("tea", platform: "tiktok", now: now.addingTimeInterval(3600))
        XCTAssertEqual(fresh.items.count, 2)
        XCTAssertTrue(fresh.notes.isEmpty)
        let old = try src.find("tea", platform: "tiktok", now: now.addingTimeInterval(8 * 3600))
        XCTAssertEqual(old.items.count, 2)
        XCTAssertTrue(old.notes.joined().contains("8 hours old"))
    }

    func testAccountsSignInState() throws {
        let old = #"{"instagramAppID":"1","host":{"bucket":"b","region":"auto","endpoint":"","publicBaseURL":"","accessKeyID":""},"tiktokPrivacy":"PUBLIC_TO_EVERYONE"}"#
        try Data(old.utf8).write(to: tmp.appendingPathComponent("accounts.json"))
        let store = AccountStore(root: tmp, secrets: MemorySecretStore())
        XCTAssertFalse(store.isSignedIn(.tiktok))
        let a = try store.addResearchAccount(.tiktok)
        try store.setBrowserSignIn(a.id, signedIn: true, handle: "@me")
        try store.setBrowserSignIn(a.id, signedIn: true)
        XCTAssertEqual(store.account(a.id)?.researchHandle, "@me")
        XCTAssertEqual(store.config().tiktokPrivacy, "PUBLIC_TO_EVERYONE")
        try store.setBrowserSignIn(a.id, signedIn: false)
        XCTAssertFalse(store.isSignedIn(.tiktok))
    }

    func testCallbackInterceptionMatchesOnlyTheReturnAddress() {
        XCTAssertTrue(ConnectFlow.isCallback(URL(string: "growmyfeed://oauth/instagram?code=x&state=y")!, for: .instagram))
        XCTAssertTrue(ConnectFlow.isCallback(URL(string: "growmyfeed://oauth/tiktok")!, for: .tiktok))
        XCTAssertFalse(ConnectFlow.isCallback(URL(string: "growmyfeed://oauth/tiktok?code=x")!, for: .instagram))
        XCTAssertFalse(ConnectFlow.isCallback(URL(string: "https://www.instagram.com/oauth/authorize?client_id=1")!, for: .instagram))
        XCTAssertFalse(ConnectFlow.isCallback(URL(string: "https://evil.example/oauth/instagram")!, for: .instagram))
    }

    func testQRLoginChoice() {
        XCTAssertEqual(BrowserSignIn.qrLoginURL(.tiktok)?.host, "www.tiktok.com")
        XCTAssertNil(BrowserSignIn.qrLoginURL(.instagram))
        let ok = URL(string: "https://www.tiktok.com/login/qrcode")!
        XCTAssertTrue(BrowserSignIn.qrPageUsable(finalURL: ok, hasQRElement: true))
        XCTAssertFalse(BrowserSignIn.qrPageUsable(finalURL: ok, hasQRElement: false))
        XCTAssertFalse(BrowserSignIn.qrPageUsable(finalURL: URL(string: "https://www.tiktok.com/")!, hasQRElement: true))
        XCTAssertFalse(BrowserSignIn.qrPageUsable(finalURL: nil, hasQRElement: true))
        XCTAssertFalse(BrowserSignIn.qrPageUsable(finalURL: URL(string: "https://evil.example/login")!, hasQRElement: true))
        XCTAssertNotNil(BrowserSignIn.footer(.tiktok, qr: true).link)
        XCTAssertNil(BrowserSignIn.footer(.tiktok, qr: false).link)
        XCTAssertNil(BrowserSignIn.footer(.instagram, qr: true).link)
    }

    func testMismatchDetection() throws {
        XCTAssertTrue(ConnectFlow.sameAccount(browser: "@Me", posting: "me"))
        XCTAssertFalse(ConnectFlow.sameAccount(browser: "@a", posting: "@b"))
        XCTAssertTrue(ConnectFlow.sameAccount(browser: nil, posting: "b"))
        let store = AccountStore(root: tmp, secrets: MemorySecretStore())
        var a = try store.addAccount(.instagram, token: OAuthToken(accessToken: "t", userID: "1"), handle: "b")
        try store.setBrowserSignIn(a.id, signedIn: true, handle: "a")
        a = try XCTUnwrap(store.account(a.id))
        let m = try XCTUnwrap(AccountMismatch.detect(a))
        XCTAssertEqual(m.message, "You're signed in as @a for research but connected @b for posting. Use one account.")
        XCTAssertEqual(m.useButton, "Use @b for both")
        XCTAssertEqual(m.accountID, a.id)
        a.handle = "@A"
        XCTAssertNil(AccountMismatch.detect(a))
    }

    func testDisconnectClearsTokenAndBrowserSignIn() throws {
        let store = AccountStore(root: tmp, secrets: MemorySecretStore())
        let tt = try store.addAccount(.tiktok, token: OAuthToken(accessToken: "t", userID: "1"), handle: "@me")
        let ig = try store.addAccount(.instagram, token: OAuthToken(accessToken: "t2", userID: "2"), handle: "@other")
        try store.setBrowserSignIn(tt.id, signedIn: true, handle: "@me")
        try store.setBrowserSignIn(ig.id, signedIn: true, handle: "@other")
        try store.disconnect(tt.id)
        XCTAssertFalse(store.isConnected(.tiktok))
        XCTAssertFalse(store.isSignedIn(.tiktok))
        XCTAssertNil(store.account(tt.id))
        XCTAssertNil(store.secrets.get(tt.tokenKey))
        XCTAssertTrue(store.isSignedIn(.instagram))
        XCTAssertTrue(store.isConnected(.instagram))
    }

    func testSecondConnectWhileConnectingIsRefused() {
        var lock = ConnectLock()
        XCTAssertTrue(lock.begin(.instagram))
        XCTAssertFalse(lock.begin(.instagram))
        XCTAssertTrue(lock.begin(.tiktok))
        lock.end(.instagram)
        XCTAssertFalse(lock.contains(.instagram))
        XCTAssertTrue(lock.begin(.instagram))
    }

    func testFinishSignInDropsOldHandleWhenLookupFails() async throws {
        let store = AccountStore(root: tmp, secrets: MemorySecretStore())
        try store.addAccount(.instagram, token: OAuthToken(accessToken: "t", userID: "1"), handle: "old")
        let coord = PostCoordinator(store: DraftStore(root: tmp), accounts: store, transport: MockTransport { _ in ("{}", 500) })
        let a = try await coord.finishSignIn(.instagram, token: OAuthToken(accessToken: "t", userID: "1"))
        XCTAssertNil(a.handle)
        XCTAssertEqual(store.accounts().count, 1)
        XCTAssertTrue(store.isConnected(.instagram))
    }

    func testScriptHelpers() {
        XCTAssertEqual(BrowserScripts.literal("a\"b\nc"), "\"a\\\"b\\nc\"")
        XCTAssertTrue(BrowserScripts.helpers.contains("playCount"))
        XCTAssertTrue(BrowserScripts.handle(.instagram).contains("current_user"))
        XCTAssertTrue(BrowserScripts.handle(.tiktok).contains("uniqueId"))
    }
}
