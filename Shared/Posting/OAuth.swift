import CryptoKit
import Foundation
import Security

/// PKCE (RFC 7636), S256.
public struct PKCE: Sendable {
    public let verifier: String
    public var challenge: String { Self.challenge(for: verifier) }

    public init() { verifier = Self.randomString(bytes: 48) }
    public init(verifier: String) { self.verifier = verifier }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public static func randomString(bytes n: Int) -> String {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return base64URL(Data(b))
    }
}

/// What a platform needs to sign a user in and keep the token fresh.
public protocol OAuthProvider: Sendable {
    var platform: PostPlatform { get }
    func authorizeURL(state: String, pkce: PKCE) throws -> URL
    func token(fromCallback url: URL, state: String, pkce: PKCE) async throws -> OAuthToken
    func refreshed(_ token: OAuthToken) async throws -> OAuthToken
    /// Same, for an account the server holds scheduled posts for: the server's copy of the refresh token follows.
    func refreshed(_ token: OAuthToken, link: AccountLink?) async throws -> OAuthToken
    /// The account name to show ("@name").
    func handle(for token: OAuthToken) async -> String?
}

extension OAuthProvider {
    public func refreshed(_ token: OAuthToken, link: AccountLink?) async throws -> OAuthToken { try await refreshed(token) }
}

enum OAuthCallback {
    /// The `code` from the return address, after checking `state` and looking for an error.
    static func code(from url: URL, state: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ n: String) -> String? { items.first { $0.name == n }?.value }
        if let err = value("error") {
            throw PostingError.api("Sign-in was not completed: \(value("error_description") ?? err)")
        }
        guard value("state") == state else { throw PostingError.api("Sign-in came back with the wrong state. Try again.") }
        guard var code = value("code"), !code.isEmpty else { throw PostingError.api("Sign-in came back without a code.") }
        // Instagram appends "#_" to the code.
        if code.hasSuffix("#_") { code = String(code.dropLast(2)) }
        return code
    }
}
