import AppKit
import AuthenticationServices

/// Runs the browser sign-in and hands back the address it returned to (growmyfeed://oauth/... or an https return address).
@MainActor
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private static var current: WebSignIn?
    private var session: ASWebAuthenticationSession?

    static func run(url: URL, redirect: String) async throws -> URL {
        let flow = WebSignIn()
        current = flow
        defer { current = nil }
        return try await flow.start(url: url, redirect: redirect)
    }

    private func start(url: URL, redirect: String) async throws -> URL {
        guard let r = URL(string: redirect), let scheme = r.scheme else { throw PostingError.api("The return address is not valid: \(redirect)") }
        let callback: ASWebAuthenticationSession.Callback = scheme == "https"
            ? .https(host: r.host ?? "", path: r.path)
            : .customScheme(scheme)
        return try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: url, callback: callback) { result, error in
                if let result { cont.resume(returning: result) }
                else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { cont.resume(throwing: PostingError.api("Sign-in was cancelled.")) }
                else { cont.resume(throwing: error ?? PostingError.api("Sign-in did not finish.")) }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            session = s
            if !s.start() { cont.resume(throwing: PostingError.api("The sign-in window could not open.")) }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }
}
