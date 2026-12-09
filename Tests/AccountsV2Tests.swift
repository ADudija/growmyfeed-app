import XCTest

/// A secrets store that can be told to fail.
final class FlakySecrets: SecretStore, @unchecked Sendable {
    let inner = MemorySecretStore()
    private let lock = NSLock()
    private var _failSetKeys: Set<String> = []
    private var _failDelete = false
    var failSetKeys: Set<String> { get { lock.withLock { _failSetKeys } } set { lock.withLock { _failSetKeys = newValue } } }
    var failDelete: Bool { get { lock.withLock { _failDelete } } set { lock.withLock { _failDelete = newValue } } }
    struct Boom: Error {}
    func get(_ key: String) -> String? { inner.get(key) }
    func set(_ value: String?, for key: String) throws {
        if value == nil, failDelete { throw Boom() }
        if value != nil, failSetKeys.contains(key) { throw Boom() }
        try inner.set(value, for: key)
    }
}

final class AccountsV2Tests: XCTestCase {
    var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-acc2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    func tokenJSON(_ access: String, user: String = "u1") -> String {
        String(decoding: try! JSONEncoder().encode(OAuthToken(accessToken: access, userID: user)), as: UTF8.self)
    }

    /// An accounts.json as the one-per-platform versions wrote it.
    func writeOld() throws {
        let old = #"{"handles":{"instagram":"@me","tiktok":"@tt"},"browser":{"tiktok":{"signedIn":true,"handle":"@tt"}},"tiktokPrivacy":"PUBLIC_TO_EVERYONE"}"#
        try Data(old.utf8).write(to: tmp.appendingPathComponent("accounts.json"))
    }

    func testMigrationMovesTokenHandleAndBrowserStateIntoOneAccountEach() throws {
        try writeOld()
        let secrets = MemorySecretStore()
        try secrets.set(tokenJSON("IG", user: "1"), for: "instagram.token")
        try secrets.set(tokenJSON("TT", user: "2"), for: "tiktok.token")
        let store = AccountStore(root: tmp, secrets: secrets)
        store.migrate()
        let list = store.accounts()
        XCTAssertEqual(list.map(\.platform), [.instagram, .tiktok])
        let ig = list[0], tt = list[1]
        XCTAssertEqual(ig.id, Account.legacyID(.instagram))
        XCTAssertEqual(ig.handle, "@me")
        XCTAssertFalse(ig.researchSignedIn)
        XCTAssertTrue(tt.researchSignedIn)
        XCTAssertEqual(tt.researchHandle, "@tt")
        XCTAssertEqual(store.token(ig)?.accessToken, "IG")
        XCTAssertEqual(store.token(tt)?.accessToken, "TT")
        XCTAssertEqual(secrets.get("instagram.\(ig.id).token"), tokenJSON("IG", user: "1"))
        XCTAssertNil(secrets.get("instagram.token"))
        XCTAssertNil(secrets.get("tiktok.token"))
        XCTAssertEqual(store.activeAccount()?.id, ig.id)
        let c = store.config()
        XCTAssertTrue(c.legacyHandles.isEmpty && c.legacyBrowser.isEmpty)
        XCTAssertEqual(c.tiktokPrivacy, "PUBLIC_TO_EVERYONE")
        let file = try String(contentsOf: tmp.appendingPathComponent("accounts.json"), encoding: .utf8)
        XCTAssertFalse(file.contains("\"handles\"") || file.contains("\"browser\""))
    }

    func testMigrationRunsTwiceWithoutDuplicatesOrLoss() throws {
        try writeOld()
        let secrets = MemorySecretStore()
        try secrets.set(tokenJSON("IG", user: "1"), for: "instagram.token")
        let store = AccountStore(root: tmp, secrets: secrets)
        store.migrate()
        let first = store.config()
        store.migrate()
        XCTAssertEqual(store.config(), first)
        XCTAssertEqual(store.accounts(on: .instagram).count, 1)
    }

    func testMigrationWithNothingOldChangesNothing() throws {
        let store = AccountStore(root: tmp, secrets: MemorySecretStore())
        store.migrate()
        XCTAssertTrue(store.accounts().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("accounts.json").path))
    }

    func testFailedNewTokenWriteKeepsOldTokenAndRetriesLater() throws {
        try writeOld()
        let secrets = FlakySecrets()
        try secrets.inner.set(tokenJSON("IG", user: "1"), for: "instagram.token")
        let key = "instagram.\(Account.legacyID(.instagram)).token"
        secrets.failSetKeys = [key]
        let store = AccountStore(root: tmp, secrets: secrets)
        store.migrate()
        // Instagram untouched: old token still there, no account, its name still waiting in the file.
        XCTAssertNotNil(secrets.get("instagram.token"))
        XCTAssertTrue(store.accounts(on: .instagram).isEmpty)
        XCTAssertEqual(store.config().legacyHandles["instagram"], "@me")
        secrets.failSetKeys = []
        store.migrate()
        XCTAssertEqual(store.accounts(on: .instagram).count, 1)
        XCTAssertNil(secrets.get("instagram.token"))
        XCTAssertNotNil(secrets.get(key))
    }

    func testFailedOldTokenDeleteLeavesBothAndNextRunCleansUp() throws {
        try writeOld()
        let secrets = FlakySecrets()
        try secrets.inner.set(tokenJSON("IG", user: "1"), for: "instagram.token")
        secrets.failDelete = true
        let store = AccountStore(root: tmp, secrets: secrets)
        store.migrate()
        let a = try XCTUnwrap(store.accounts(on: .instagram).first)
        XCTAssertEqual(store.token(a)?.accessToken, "IG")
        XCTAssertNotNil(secrets.get("instagram.token"))
        // A refreshed token written in between must not be overwritten by the old copy.
        try store.setToken(OAuthToken(accessToken: "NEWER", userID: "1"), for: a)
        secrets.failDelete = false
        store.migrate()
        XCTAssertNil(secrets.get("instagram.token"))
        XCTAssertEqual(store.token(a)?.accessToken, "NEWER")
        XCTAssertEqual(store.accounts(on: .instagram).count, 1)
    }

    func testFailedAccountsFileSaveKeepsOldToken() throws {
        try writeOld()
        let secrets = MemorySecretStore()
        try secrets.set(tokenJSON("IG", user: "1"), for: "instagram.token")
        // accounts.json cannot be written: a folder sits where the file's temporary swap goes.
        let store = AccountStore(root: tmp, secrets: secrets)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: tmp.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tmp.path) }
        store.migrate()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tmp.path)
        XCTAssertNotNil(secrets.get("instagram.token"))
        XCTAssertTrue(store.accounts().isEmpty)
        store.migrate()
        XCTAssertNil(secrets.get("instagram.token"))
        XCTAssertEqual(store.accounts(on: .instagram).count, 1)
    }

    func testResearchOnlyOldStateBecomesAnAccountWithoutToken() throws {
        let old = #"{"browser":{"tiktok":{"signedIn":true,"handle":"@r"}}}"#
        try Data(old.utf8).write(to: tmp.appendingPathComponent("accounts.json"))
        let store = AccountStore(root: tmp, secrets: MemorySecretStore())
        store.migrate()
        let a = try XCTUnwrap(store.accounts().first)
        XCTAssertFalse(store.isConnected(a))
        XCTAssertTrue(store.isSignedIn(.tiktok))
        XCTAssertEqual(store.researchAccount(.tiktok)?.id, a.id)
    }

    func testConnectingAddsAnAccountAndTheSameUserUpdatesInsteadOfDuplicating() throws {
        let store = AccountStore(root: tmp, secrets: MemorySecretStore())
        let a = try store.addAccount(.instagram, token: OAuthToken(accessToken: "A", userID: "1"), handle: "@a")
        let b = try store.addAccount(.instagram, token: OAuthToken(accessToken: "B", userID: "2"), handle: "@b")
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(store.accounts(on: .instagram).count, 2)
        let again = try store.addAccount(.instagram, token: OAuthToken(accessToken: "A2", userID: "1"), handle: "@a")
        XCTAssertEqual(again.id, a.id)
        XCTAssertEqual(store.accounts(on: .instagram).count, 2)
        XCTAssertEqual(store.token(a)?.accessToken, "A2")
        XCTAssertEqual(store.token(b)?.accessToken, "B")
        XCTAssertEqual(store.activeAccount()?.id, a.id)
    }

    func testDisconnectRemovesOnlyThatAccount() throws {
        let store = AccountStore(root: tmp, secrets: MemorySecretStore())
        let a = try store.addAccount(.instagram, token: OAuthToken(accessToken: "A", userID: "1"), handle: "@a")
        let b = try store.addAccount(.instagram, token: OAuthToken(accessToken: "B", userID: "2"), handle: "@b")
        try store.setActive(a.id)
        try store.disconnect(a.id)
        XCTAssertNil(store.token(a))
        XCTAssertEqual(store.token(b)?.accessToken, "B")
        XCTAssertEqual(store.activeAccount()?.id, b.id)
        XCTAssertTrue(store.isConnected(.instagram))
    }

    func testActiveAccountPersistsAndDefaultsToFirst() throws {
        let store = AccountStore(root: tmp, secrets: MemorySecretStore())
        let a = try store.addAccount(.instagram, token: OAuthToken(accessToken: "A", userID: "1"))
        let b = try store.addAccount(.tiktok, token: OAuthToken(accessToken: "B", userID: "2"))
        XCTAssertEqual(store.activeAccount()?.id, a.id)
        try store.setActive(b.id)
        XCTAssertEqual(AccountStore(root: tmp, secrets: store.secrets).activeAccount()?.id, b.id)
        try store.setActive("nope")
        XCTAssertEqual(store.activeAccount()?.id, a.id)
    }

    func testOldDraftsGetTheAccountOfTheirPlatformElseTheFirst() throws {
        let accounts = AccountStore(root: tmp, secrets: MemorySecretStore())
        let ig = try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "A", userID: "1"), handle: "@a")
        let tt = try accounts.addAccount(.tiktok, token: OAuthToken(accessToken: "B", userID: "2"), handle: "@b")
        let store = DraftStore(root: tmp)
        var forTikTok = try store.create(title: "T", caption: "", slides: [Slide(imagePath: "", text: "x")])
        forTikTok.platforms = ["TikTok"]; try store.save(forTikTok)
        let plain = try store.create(title: "P", caption: "", slides: [Slide(imagePath: "", text: "x")])
        store.assignAccounts(accounts)
        XCTAssertEqual(try store.get(forTikTok.id).accountID, tt.id)
        XCTAssertEqual(try store.get(plain.id).accountID, ig.id)
        store.assignAccounts(accounts)
        XCTAssertEqual(try store.get(forTikTok.id).accountID, tt.id)
    }

    func testPostGoesOutWithTheDraftsAccountToken() async throws {
        let accounts = AccountStore(root: tmp, secrets: MemorySecretStore())
        let a = try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "TOKEN-A", userID: "1"), handle: "@a")
        let b = try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "TOKEN-B", userID: "2"), handle: "@b")
        let store = DraftStore(root: tmp)
        let counter = Counter()
        let t = MockTransport { r in
            let u = r.url!.absoluteString
            if r.httpMethod == "PUT" { return (#"{"url":"https://p.example/i/\#(counter.next()).jpg"}"#, 201) }
            if u.contains("/media_publish") { return (#"{"id":"LIVE"}"#, 200) }
            if u.contains("status_code") { return (#"{"status_code":"FINISHED"}"#, 200) }
            return (#"{"id":"C\#(counter.next())"}"#, 200)
        }
        let coord = PostCoordinator(store: store, accounts: accounts, transport: t, sleep: { _ in })
        var d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")], accountID: b.id)
        let r1 = await coord.post(d, to: [.instagram])
        XCTAssertTrue(r1[0].posted)
        XCTAssertEqual(r1[0].accountID, b.id)
        let used = t.requests.compactMap { $0.url?.absoluteString }.joined(separator: " ") + t.requests.compactMap { $0.value(forHTTPHeaderField: "Authorization") }.joined(separator: " ")
        XCTAssertTrue(used.contains("TOKEN-B"))
        XCTAssertFalse(used.contains("TOKEN-A"))
        // An explicit account wins over the draft's own.
        d = try store.create(title: "T2", caption: "C", slides: [Slide(imagePath: "", text: "hi")], accountID: b.id)
        let r2 = await coord.post(d, to: [.instagram], accountID: a.id)
        XCTAssertEqual(r2[0].accountID, a.id)
    }

    func testListAccountsShowsIdsAndPostDraftTakesAnAccount() throws {
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["autoPost": false]).write(to: store.root.appendingPathComponent("settings.json"))
        let accounts = AccountStore(root: store.root, secrets: MemorySecretStore())
        let a = try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "A", userID: "1"), handle: "@a")
        let b = try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "B", userID: "2"), handle: "@b")
        let tools = MCPTools(store: store, approvedRoot: nil, accounts: accounts, transport: MockTransport { _ in ("{}", 500) })
        let list = tools.listAccounts()
        XCTAssertTrue(list.contains(a.id) && list.contains("@a") && list.contains(b.id) && list.contains("@b"))
        XCTAssertTrue(list.contains("(active)"))
        let d = try store.create(title: "T", caption: "", slides: [Slide(imagePath: "", text: "x")])
        let out = try tools.postDraft(["id": d.id, "account": b.id])
        XCTAssertTrue(out.contains("Nothing was posted"))
        XCTAssertNil(try store.get(d.id).accountID)
        XCTAssertThrowsError(try tools.postDraft(["id": d.id, "account": "missing"]))
    }

    func testDisconnectedDraftAccountNeverFallsBackToAnotherAccount() async throws {
        let accounts = AccountStore(root: tmp, secrets: MemorySecretStore())
        let a = try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "TOKEN-A", userID: "1"), handle: "@a")
        _ = try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "TOKEN-B", userID: "2"), handle: "@b")
        let store = DraftStore(root: tmp)
        let d = try store.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")], accountID: a.id)
        try accounts.disconnect(a.id)
        XCTAssertNil(accounts.account(for: d, on: .instagram))
        let t = MockTransport { _ in ("{}", 200) }
        let results = await PostCoordinator(store: store, accounts: accounts, transport: t, sleep: { _ in }).post(d, to: [.instagram])
        XCTAssertFalse(results[0].ok)
        XCTAssertTrue(t.requests.isEmpty)
        // An agent post through the tool: same answer, nothing sent.
        let root = tmp.appendingPathComponent("mcp")
        let mstore = DraftStore(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["autoPost": true, "autoApprove": true]).write(to: root.appendingPathComponent("settings.json"))
        let maccounts = AccountStore(root: root, secrets: MemorySecretStore())
        let ma = try maccounts.addAccount(.instagram, token: OAuthToken(accessToken: "TOKEN-A", userID: "1"))
        _ = try maccounts.addAccount(.instagram, token: OAuthToken(accessToken: "TOKEN-B", userID: "2"))
        let md = try mstore.create(title: "T", caption: "C", slides: [Slide(imagePath: "", text: "hi")], accountID: ma.id)
        try maccounts.disconnect(ma.id)
        let mt = MockTransport { _ in ("{}", 200) }
        let tools = MCPTools(store: mstore, approvedRoot: tmp.appendingPathComponent("ap"), accounts: maccounts, transport: mt)
        let out = try tools.postDraft(["id": md.id, "platforms": ["instagram"]])
        XCTAssertTrue(out.contains("failed"), out)
        XCTAssertTrue(mt.requests.isEmpty)
    }

    func testEmptyPlatformUserIDNeverMergesAccounts() throws {
        let store = AccountStore(root: tmp, secrets: MemorySecretStore())
        let a = try store.addAccount(.instagram, token: OAuthToken(accessToken: "A", userID: ""), handle: "@a")
        let b = try store.addAccount(.instagram, token: OAuthToken(accessToken: "B", userID: ""), handle: "@b")
        XCTAssertNotEqual(a.id, b.id)
    }

    func testPlanWhenAgentMayNotPostLeavesTheDraftsAccount() throws {
        let store = DraftStore(root: tmp.appendingPathComponent("s"))
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["autoPost": false]).write(to: store.root.appendingPathComponent("settings.json"))
        let accounts = AccountStore(root: store.root, secrets: MemorySecretStore())
        let a = try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "A", userID: "1"))
        let b = try accounts.addAccount(.instagram, token: OAuthToken(accessToken: "B", userID: "2"))
        let d = try store.create(title: "T", caption: "", slides: [Slide(imagePath: "", text: "x")], accountID: a.id)
        let tools = MCPTools(store: store, approvedRoot: nil, accounts: accounts, transport: MockTransport { _ in ("{}", 500) })
        _ = try tools.postDraft(["id": d.id, "account": b.id])
        XCTAssertEqual(try store.get(d.id).accountID, a.id)
    }

    func testLeftoverOldTokenIsOnlyDeletedAfterMigrationNeverReAddsADisconnectedAccount() throws {
        try writeOld()
        let secrets = MemorySecretStore()
        try secrets.set(tokenJSON("IG", user: "1"), for: "instagram.token")
        let store = AccountStore(root: tmp, secrets: secrets)
        store.migrate()
        let a = try XCTUnwrap(store.accounts(on: .instagram).first)
        try store.disconnect(a.id)
        try secrets.set(tokenJSON("IG", user: "1"), for: "instagram.token")
        store.migrate()
        XCTAssertTrue(store.accounts(on: .instagram).isEmpty)
        XCTAssertNil(secrets.get("instagram.token"))
        XCTAssertNil(secrets.get("instagram.\(a.id).token"))
    }

    func testMigrationSkipsWhileAnotherProcessHoldsTheLock() throws {
        try writeOld()
        let secrets = MemorySecretStore()
        try secrets.set(tokenJSON("IG", user: "1"), for: "instagram.token")
        let held = try XCTUnwrap(PostLock.acquire(root: tmp, id: "migrate"))
        let store = AccountStore(root: tmp, secrets: secrets)
        store.migrate()
        XCTAssertTrue(store.accounts().isEmpty)
        held.release()
        store.migrate()
        XCTAssertEqual(store.accounts(on: .instagram).count, 1)
    }
}
