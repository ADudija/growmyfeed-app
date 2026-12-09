import AppKit
import Foundation
import Observation
import os

/// The hidden signed-in browsers: sign-in state, and TikTok trends read in the background for the agent's find_trends.
@MainActor
@Observable
final class ResearchHub {
    private static let log = Logger(subsystem: "app.growmyfeed", category: "research")
    private let accounts: AccountStore
    private let storeRoot: URL
    @ObservationIgnored private var sessions: [String: SessionBrowser] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var refreshing = false
    /// Accounts (ids) whose sign-in window is open and waiting.
    private(set) var signingIn: Set<String> = []
    /// Platforms in the middle of Connect; their window stays open after the sign-in is seen.
    private var lock = ConnectLock()
    var connecting: ConnectLock { lock }
    var onHandleRead: (String) -> Void = { _ in }

    /// Marks Connect as running. False when it already is.
    func beginConnect(_ p: PostPlatform) -> Bool { lock.begin(p) }
    func endConnect(_ p: PostPlatform) { lock.end(p); onChange() }
    private(set) var refreshingTrends = false
    var onChange: () -> Void = {}

    init(accounts: AccountStore, storeRoot: URL) { self.accounts = accounts; self.storeRoot = storeRoot }

    func session(_ a: Account) -> SessionBrowser {
        if let s = sessions[a.id] { return s }
        let s = SessionBrowser(a)
        let id = a.id
        s.onCookiesChanged = { [weak self] in Task { await self?.cookiesChanged(id) } }
        sessions[id] = s
        return s
    }

    /// Reads the saved cookies of every account (no web view needed) and updates the saved state.
    func syncSignedIn() async {
        for a in accounts.accounts() {
            let now = BrowserSignIn.isSignedIn(a.platform, cookies: await SessionBrowser.cookies(a))
            if now != a.researchSignedIn { try? accounts.setBrowserSignIn(a.id, signedIn: now) }
        }
        onChange()
    }

    /// Opens the browser to log in. Used to sign in again as the account that is connected for posting.
    func signIn(_ a: Account) {
        let s = session(a)
        signingIn.insert(a.id)
        s.show(title: "Connect \(a.platform.label)")
        Task { await s.loadLogin() }
        onChange()
    }

    private final class Flag { var set = false }

    /// The first half of Connect: the person logs in here if needed, then this same browser loads the permission page and the return
    /// address is taken from it. Nil when the page does not work in an embedded browser, or the window is closed or too slow: the caller
    /// then uses the system browser instead.
    func authorize(_ a: Account, url: URL) async -> URL? {
        let p = a.platform
        let s = session(a)
        let closed = Flag()
        s.onUserClose = { closed.set = true }
        defer { s.onUserClose = nil; s.hide(); onChange() }
        let title = "Connect \(p.label). Having trouble? Close this window to sign in with Safari instead."
        s.show(title: title)
        if !(await s.signedIn()) {
            await s.loadLogin()
            let deadline = Date().addingTimeInterval(600)
            while !(await s.signedIn()) {
                if closed.set || Date() > deadline { return nil }
                try? await Task.sleep(for: .seconds(1))
            }
            try? await Task.sleep(for: .seconds(1.5))
        }
        s.setFooter(nil)
        let handle = await s.readHandle()
        try? accounts.setBrowserSignIn(a.id, signedIn: true, handle: handle)
        onChange()
        if closed.set { return nil }
        s.show(title: title)
        let back = await s.awaitCallback(from: url, matching: { ConnectFlow.isCallback($0, for: p) }, timeout: 120)
        if back != nil, handle == nil, let again = await s.readHandle() {
            try? accounts.setBrowserSignIn(a.id, signedIn: true, handle: again)
        }
        return back
    }

    /// Forgets the account's browser sign-in. `delete` also removes its saved data store, for an account that is gone.
    func signOut(_ a: Account, delete: Bool = false) async {
        await session(a).signOut()
        try? accounts.setBrowserSignIn(a.id, signedIn: false)
        signingIn.remove(a.id)
        session(a).hide()
        if delete {
            // The store cannot go while a web view still holds it: let the view close, then try again once.
            sessions[a.id] = nil
            if !(await SessionBrowser.deleteStore(a)) {
                try? await Task.sleep(for: .seconds(1))
                if !(await SessionBrowser.deleteStore(a)) { Self.log.error("could not delete a browser data store") }
            }
        }
        onChange()
    }

    private func cookiesChanged(_ id: String) async {
        guard let a = accounts.account(id) else { return }
        let p = a.platform
        let s = session(a)
        let now = await s.signedIn()
        guard now != a.researchSignedIn else { return }
        if now {
            try? accounts.setBrowserSignIn(id, signedIn: true)
            signingIn.remove(id)
            if !lock.contains(p) { s.hide() }
            onChange()
            let handle = await s.readHandle()
            try? accounts.setBrowserSignIn(id, signedIn: true, handle: handle)
            onHandleRead(id)
        } else {
            try? accounts.setBrowserSignIn(id, signedIn: false)
        }
        onChange()
    }

    // MARK: TikTok trends

    /// Refreshes once now if the saved copy is old, then every 6 hours while the app is open.
    func startTrendRefresh(topic: @escaping @MainActor () -> String) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: TrendSource.maxAge, repeats: true) { _ in
            Task { @MainActor in await self.refreshTikTok(topic()) }
        }
        Task {
            await syncSignedIn()
            let t = topic()
            let saved = TrendSource(storeRoot: storeRoot).stored(t, "tiktok")
            if saved == nil || Date().timeIntervalSince(saved!.fetchedAt) >= TrendSource.maxAge { await refreshTikTok(t) }
        }
    }

    /// Reads TikTok search for the topic in the hidden browser and saves it where find_trends reads. Returns a plain note on failure.
    @discardableResult
    func refreshTikTok(_ topic: String) async -> String? {
        var comps = URLComponents(string: "https://www.tiktok.com/search")!
        comps.queryItems = [URLQueryItem(name: "q", value: topic.trimmingCharacters(in: .whitespacesAndNewlines))]
        return await refresh(.tiktok, topic, comps.url!, parse: TikTokTrendParser.items(fromJSON:))
    }

    /// Reads the Instagram hashtag page for the topic, only when signed in. Returns a plain note on failure.
    @discardableResult
    func refreshInstagram(_ topic: String) async -> String? {
        let tag = String(topic.lowercased().filter { $0.isLetter || $0.isNumber })
        guard accounts.isSignedIn(.instagram), !tag.isEmpty,
              let url = URL(string: "https://www.instagram.com/explore/tags/\(tag)/") else { return nil }
        return await refresh(.instagram, topic, url, parse: InstagramTrendParser.items(fromJSON:))
    }

    // MARK: Photo posts

    struct PhotoPostFailure: Error { let message: String }

    /// Opens one TikTok photo post in the signed-in hidden browser and reads its caption and slide pictures.
    func readPhotoPost(_ url: URL) async -> Result<TikTokPhotoPost, PhotoPostFailure> {
        guard let account = accounts.researchAccount(.tiktok) else { return .failure(.init(message: "Connect TikTok first, in Settings › Accounts.")) }
        guard !refreshing else { return .failure(.init(message: "TikTok is busy reading trends. Try again in a moment.")) }
        refreshing = true
        defer { refreshing = false }
        let s = session(account)
        await s.load(url, timeout: 30)
        for _ in 0..<8 {
            try? await Task.sleep(for: .seconds(1.5))
            var texts: [String] = []
            if let embedded = await s.run(BrowserScripts.embeddedData), !embedded.isEmpty { texts.append(embedded) }
            if let post = TikTokPostParser.photoPost(fromJSON: texts) { return .success(post) }
        }
        if !(await s.signedIn()) {
            try? accounts.setBrowserSignIn(account.id, signedIn: false); onChange()
            return .failure(.init(message: "TikTok asked you to sign in again."))
        }
        return .failure(.init(message: "That link is not a photo post, or TikTok did not show it. Paste the link of a slideshow post."))
    }

    private func refresh(_ p: PostPlatform, _ topic: String, _ url: URL, parse: ([String]) -> [TrendItem]) async -> String? {
        let q = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !refreshing else { return nil }
        guard let account = accounts.researchAccount(p) else { return "Connect \(p.label) in Settings › Accounts first." }
        refreshing = true; refreshingTrends = true
        defer { refreshing = false; refreshingTrends = false }
        let s = session(account)
        await s.load(url, timeout: 30)
        var items: [TrendItem] = []
        var stable = 0
        for _ in 0..<12 {
            try? await Task.sleep(for: .seconds(1.5))
            _ = await s.run(BrowserScripts.scroll)
            var texts: [String] = []
            if let captured = await s.run(BrowserScripts.capturedData), let data = captured.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [String] { texts += arr }
            if let embedded = await s.run(BrowserScripts.embeddedData), !embedded.isEmpty { texts.append(embedded) }
            let found = parse(texts)
            stable = found.count == items.count && !found.isEmpty ? stable + 1 : 0
            items = found
            if stable >= 2 { break }
        }
        guard !items.isEmpty else {
            if !(await s.signedIn()) { try? accounts.setBrowserSignIn(account.id, signedIn: false); onChange(); return "\(p.label) asked you to sign in again." }
            return "\(p.label) showed no results for \"\(q)\", or it asked for a check. Try again later."
        }
        let result = TrendResult(items: Array(items.prefix(40)), region: RegionCheck(country: nil), notes: [], fetchedAt: Date())
        TrendSource(storeRoot: storeRoot).store(result, q, p.rawValue)
        return nil
    }
}
