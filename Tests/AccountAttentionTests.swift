import XCTest

final class AccountAttentionTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func store(_ token: OAuthToken?, research: Bool, handle: String = "@me", researchHandle: String? = nil) throws -> (AccountStore, Account) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-attn-\(UUID().uuidString)")
        let s = AccountStore(root: root, secrets: MemorySecretStore())
        var a = Account(platform: .tiktok, handle: handle, researchSignedIn: research, researchHandle: researchHandle)
        a.platformUserID = "u1"
        var c = AccountsConfig(); c.accounts = [a]; try s.save(c)
        try s.setToken(token, for: a)
        return (s, a)
    }

    func testHealthyAccountHasNoIssue() throws {
        let (s, a) = try store(OAuthToken(accessToken: "x", userID: "u1"), research: true)
        XCTAssertNil(s.issue(a, now: now))
        XCTAssertTrue(s.accountsNeedingAttention(now: now).isEmpty)
    }

    func testExpiredTokenWithoutRefreshNeedsReconnect() throws {
        let t = OAuthToken(accessToken: "x", expiresAt: now.addingTimeInterval(-60), userID: "u1")
        let (s, a) = try store(t, research: true)
        XCTAssertEqual(s.issue(a, now: now), .reconnect)
    }

    func testExpiredTokenWithRefreshIsFine() throws {
        let t = OAuthToken(accessToken: "x", refreshToken: "r", expiresAt: now.addingTimeInterval(-60), userID: "u1")
        let (s, a) = try store(t, research: true)
        XCTAssertNil(s.issue(a, now: now))
    }

    func testResearchNotSignedIn() throws {
        let (s, a) = try store(OAuthToken(accessToken: "x", userID: "u1"), research: false)
        XCTAssertEqual(s.issue(a, now: now), .researchSignIn)
    }

    func testMismatchBeatsResearch() throws {
        let (s, a) = try store(OAuthToken(accessToken: "x", userID: "u1"), research: true, handle: "@me", researchHandle: "@other")
        XCTAssertEqual(s.issue(a, now: now), .mismatch)
    }

    func testAccountWithoutTokenIsNotListed() throws {
        let (s, _) = try store(nil, research: false)
        XCTAssertTrue(s.accountsNeedingAttention(now: now).isEmpty)
    }
}
