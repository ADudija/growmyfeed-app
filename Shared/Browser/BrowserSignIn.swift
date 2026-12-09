import Foundation

/// Signed in or not, from the cookies the site's own page keeps.
public enum BrowserSignIn {
    public struct Cookie: Sendable, Equatable {
        public var name: String, domain: String, value: String
        public init(name: String, domain: String, value: String) { self.name = name; self.domain = domain; self.value = value }
    }

    public static func isSignedIn(_ p: PostPlatform, cookies: [Cookie]) -> Bool {
        let (domain, names): (String, Set<String>) = p == .instagram ? ("instagram.com", ["sessionid"]) : ("tiktok.com", ["sessionid", "sid_tt"])
        return cookies.contains { names.contains($0.name) && !$0.value.isEmpty && $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).hasSuffix(domain) }
    }

    public static func loginURL(_ p: PostPlatform) -> URL { URL(string: p == .instagram ? "https://www.instagram.com/accounts/login/" : "https://www.tiktok.com/login")! }

    /// TikTok's "Use QR code" login page. Instagram has no web QR login.
    public static func qrLoginURL(_ p: PostPlatform) -> URL? { p == .tiktok ? URL(string: "https://www.tiktok.com/login/qrcode") : nil }

    /// Whether the QR page that loaded is really showing a QR code: still on a login page of the site, and a QR element is there.
    /// Anything else (redirected away, layout changed, nothing to scan) means the normal login stays.
    public static func qrPageUsable(finalURL: URL?, hasQRElement: Bool) -> Bool {
        guard hasQRElement, let url = finalURL, url.host?.hasSuffix("tiktok.com") == true else { return false }
        return url.path.contains("login")
    }

    /// The line under the connect window while logging in. `qr` is true while TikTok's QR page is showing.
    public static func footer(_ p: PostPlatform, qr: Bool) -> (text: String, link: String?) {
        if p == .tiktok && qr { return ("Scan with the TikTok app: Profile \u{203A} \u{2630} \u{203A} Scan, or ", "log in with a password instead") }
        return ("Log in to \(p.label) here. Closing this window signs in with Safari instead.", nil)
    }
}
