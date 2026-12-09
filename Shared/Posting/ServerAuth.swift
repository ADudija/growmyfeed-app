import Foundation

/// GrowMyFeed's own server (Cloudflare Pages Functions): sign-in with the vendor's TikTok and Instagram apps, and picture hosting.
public struct ServerConfig: Equatable, Sendable {
    public static let defaultBase = "https://growmyfeed-auth.pages.dev"
    public let base: String
    /// Sent as X-License-Key (and X-License-Instance when known) on sign-in, refresh and upload.
    public var licenseKey: String?
    /// This Mac's activation id, sent as X-License-Instance so a copied key alone does not pass.
    public var licenseInstance: String?

    public init(base: String = ServerConfig.defaultBase, licenseKey: String? = nil, licenseInstance: String? = nil) {
        self.base = base.hasSuffix("/") ? String(base.dropLast()) : base
        self.licenseKey = licenseKey
        self.licenseInstance = licenseInstance
    }

    /// settings.json "server" overrides the address for testing (https, or http on this Mac).
    public static func load(root: URL) -> ServerConfig {
        let json = (try? Data(contentsOf: root.appendingPathComponent("settings.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let key = (json?["licenseKey"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let instance = (json?["licenseInstance"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        // Only a server on this Mac may replace the real one (testing); anything else could steal tokens and the license key.
        guard let s = json?["server"] as? String, let u = URL(string: s), let host = u.host,
              ["http", "https"].contains(u.scheme ?? ""), ["localhost", "127.0.0.1"].contains(host) else { return ServerConfig(licenseKey: key, licenseInstance: instance) }
        return ServerConfig(base: s, licenseKey: key, licenseInstance: instance)
    }

    var licenseHeaders: [String: String] {
        guard let key = licenseKey else { return [:] }
        var h = ["X-License-Key": key]
        if let instance = licenseInstance { h["X-License-Instance"] = instance }
        return h
    }

    public func url(_ path: String) -> String { base + path }
}

/// Which platforms the server has keys for (GET /health). nil when the server cannot be reached.
public struct ServerHealth: Equatable, Sendable {
    public var tiktok: Bool
    public var instagram: Bool
    public func ready(_ p: PostPlatform) -> Bool { p == .tiktok ? tiktok : instagram }

    public static func fetch(_ server: ServerConfig, transport: HTTPTransport) async -> ServerHealth? {
        guard let req = try? HTTP.request(server.url("/health")), let (data, status) = try? await transport.send(req),
              (200..<300).contains(status) else { return nil }
        let j = HTTP.json(data)
        return ServerHealth(tiktok: j["tiktok"] as? Bool ?? false, instagram: j["instagram"] as? Bool ?? false)
    }
}

/// Signs a user in through the server: the app never holds an app secret.
public struct ServerAuth: OAuthProvider {
    public let platform: PostPlatform
    let server: ServerConfig
    let transport: HTTPTransport
    let now: @Sendable () -> Date

    /// Where the server sends the browser back to (it forwards to this address).
    public static func returnAddress(_ p: PostPlatform) -> String { "growmyfeed://oauth/\(p.rawValue)" }

    public init(platform: PostPlatform, server: ServerConfig = ServerConfig(), transport: HTTPTransport = URLSessionTransport(),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.platform = platform; self.server = server; self.transport = transport; self.now = now
    }

    public func authorizeURL(state: String, pkce: PKCE) throws -> URL {
        try HTTP.request(server.url("/oauth/\(platform.rawValue)/start"), query: [("state", state), ("challenge", pkce.challenge)]).url!
    }

    func call(_ action: String, _ body: [String: String]) async throws -> OAuthToken {
        let (data, status) = try await transport.send(HTTP.request(server.url("/oauth/\(platform.rawValue)/\(action)"), method: "POST",
            headers: ["Content-Type": "application/json"].merging(server.licenseHeaders) { a, _ in a }, body: try JSONSerialization.data(withJSONObject: body)))
        let json = HTTP.json(data)
        guard (200..<300).contains(status), let access = json["access_token"] as? String else {
            if status == 402, let m = json["error"] as? String { throw PostingError.api(m) }
            if status == 503 { throw PostingError.notReady(platform) }
            throw PostingError.api("\(platform.label) sign-in failed: \((json["error"] as? String) ?? "status \(status)")")
        }
        return OAuthToken(accessToken: access, refreshToken: json["refresh_token"] as? String,
                          expiresAt: now().addingTimeInterval((json["expires_in"] as? Double) ?? 7200),
                          userID: (json["user_id"] as? String) ?? "", issuedAt: now())
    }

    public func token(fromCallback url: URL, state: String, pkce: PKCE) async throws -> OAuthToken {
        try await call("token", ["code": try OAuthCallback.code(from: url, state: state), "code_verifier": pkce.verifier])
    }

    /// TikTok sends its refresh token. Instagram refreshes the long-lived access token itself.
    public func refreshed(_ token: OAuthToken) async throws -> OAuthToken { try await refreshed(token, link: nil) }

    /// With a link (TikTok only) the server also replaces its sealed copy of the account's refresh token.
    public func refreshed(_ token: OAuthToken, link: AccountLink?) async throws -> OAuthToken {
        guard let secret = platform == .tiktok ? token.refreshToken : token.accessToken else { throw PostingError.notConnected(platform) }
        var body = ["refresh_token": secret]
        if platform == .tiktok, let link, let ref = link.ref { body["accountRef"] = ref; body["accountSecret"] = link.secret }
        var t = try await call("refresh", body)
        if t.userID.isEmpty { t.userID = token.userID }
        if t.refreshToken == nil { t.refreshToken = token.refreshToken }
        return t
    }

    /// The account name to show, asked from the platform with the user's own token.
    public func handle(for token: OAuthToken) async -> String? {
        switch platform {
        case .instagram:
            guard let req = try? HTTP.request("https://graph.instagram.com/v21.0/me", query: [("fields", "user_id,username")],
                                              headers: ["Authorization": "Bearer \(token.accessToken)"]),
                  let (data, status) = try? await transport.send(req), (200..<300).contains(status) else { return nil }
            return (HTTP.json(data)["username"] as? String).map { "@" + $0 }
        case .tiktok:
            guard let req = try? HTTP.request("https://open.tiktokapis.com/v2/user/info/", query: [("fields", "display_name,username")],
                                              headers: ["Authorization": "Bearer \(token.accessToken)"]),
                  let (data, status) = try? await transport.send(req), (200..<300).contains(status) else { return nil }
            let user = ((HTTP.json(data)["data"] as? [String: Any])?["user"] as? [String: Any]) ?? [:]
            if let u = user["username"] as? String, !u.isEmpty { return "@" + u }
            return user["display_name"] as? String
        }
    }
}
