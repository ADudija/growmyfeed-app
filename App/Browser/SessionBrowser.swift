import AppKit
import WebKit

/// One hidden browser per account with its own saved sign-in. It is for reading (trends); the user signs in
/// in a visible window and we never type passwords or solve checks for them.
@MainActor
final class SessionBrowser: NSObject, WKNavigationDelegate, NSWindowDelegate {
    static let safariAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15"
    /// An account's id is the identifier of its data store (the first accounts keep the ids their stores always had).
    private static func storeID(_ a: Account) -> UUID { UUID(uuidString: a.id) ?? UUID(uuidString: Account.legacyID(a.platform))! }

    /// The saved sign-in of an account; reading its cookies needs no web view.
    static func dataStore(_ a: Account) -> WKWebsiteDataStore { WKWebsiteDataStore(forIdentifier: storeID(a)) }

    static func cookies(_ a: Account) async -> [BrowserSignIn.Cookie] {
        await dataStore(a).httpCookieStore.allCookies().map { .init(name: $0.name, domain: $0.domain, value: $0.value) }
    }

    /// Deletes an account's saved sign-in for good (the store itself), for an account that is gone.
    static func deleteStore(_ a: Account) async -> Bool {
        do { try await WKWebsiteDataStore.remove(forIdentifier: storeID(a)); return true } catch { return false }
    }

    let account: Account
    var platform: PostPlatform { account.platform }
    let webView: WKWebView
    private let window: NSWindow
    var onCookiesChanged: (() -> Void)?
    private var loadContinuation: CheckedContinuation<Void, Never>?
    private var callbackContinuation: CheckedContinuation<URL?, Never>?
    private var callbackMatcher: ((URL) -> Bool)?
    /// Called when the person closes the window.
    var onUserClose: (() -> Void)?

    init(_ account: Account) {
        self.account = account
        let config = WKWebViewConfiguration()
        config.websiteDataStore = Self.dataStore(account)
        config.userContentController.addUserScript(WKUserScript(source: BrowserScripts.helpers, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800), configuration: config)
        webView.customUserAgent = Self.safariAgent
        window = NSWindow(contentRect: webView.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        webView.navigationDelegate = self
        buildContent()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.stationary, .ignoresCycle]
        hide()
        config.websiteDataStore.httpCookieStore.add(self)
    }

    // MARK: Footer line under the window

    private let footerRow = NSStackView()
    private let footerLabel = NSTextField(labelWithString: "")
    private let footerLink = NSButton(title: "", target: nil, action: nil)
    private var showingQR = false

    private func buildContent() {
        footerLabel.font = .systemFont(ofSize: 12)
        footerLabel.textColor = .secondaryLabelColor
        footerLink.isBordered = false
        footerLink.font = .systemFont(ofSize: 12)
        footerLink.contentTintColor = .linkColor
        footerLink.target = self
        footerLink.action = #selector(footerLinkClicked)
        footerRow.orientation = .horizontal
        footerRow.spacing = 0
        footerRow.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        footerRow.addArrangedSubview(footerLabel)
        footerRow.addArrangedSubview(footerLink)
        footerRow.isHidden = true
        let column = NSStackView(views: [webView, footerRow])
        column.orientation = .vertical
        column.spacing = 0
        column.alignment = .leading
        webView.setContentHuggingPriority(.defaultLow, for: .vertical)
        webView.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        window.contentView = column
    }

    /// Shows the line under the window, or removes it with nil.
    func setFooter(_ text: (text: String, link: String?)?) {
        guard let text else { footerRow.isHidden = true; return }
        footerLabel.stringValue = text.text
        footerLink.title = text.link ?? ""
        footerLink.isHidden = text.link == nil
        footerRow.isHidden = false
    }

    @objc private func footerLinkClicked() {
        showingQR = false
        setFooter(BrowserSignIn.footer(platform, qr: false))
        webView.load(URLRequest(url: BrowserSignIn.loginURL(platform)))
    }

    /// Opens the login page. On TikTok that is the QR code page; if it cannot be reached or shows no code, the normal login
    /// loads instead, without a word.
    func loadLogin() async {
        showingQR = false
        if let qr = BrowserSignIn.qrLoginURL(platform) {
            await load(qr, timeout: 15)
            var found = false
            for _ in 0..<6 where !found {
                found = (await run("return !!document.querySelector('canvas, img[src*=\"qr\" i], [data-e2e*=\"qr\" i], [class*=\"qrcode\" i]')")) == "true"
                if !found { try? await Task.sleep(for: .seconds(0.5)) }
            }
            showingQR = BrowserSignIn.qrPageUsable(finalURL: webView.url, hasQRElement: found)
        }
        if !showingQR { webView.load(URLRequest(url: BrowserSignIn.loginURL(platform))) }
        setFooter(BrowserSignIn.footer(platform, qr: showingQR))
    }

    // MARK: Showing and hiding

    /// Hidden but "on screen" (invisible, click-through) so pages keep running as if someone looked at them.
    func hide() {
        setFooter(nil)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: 0, y: 0))
        window.orderFrontRegardless()
    }

    /// For sign-in, or when a step needs the user (a check, a code).
    func show(title: String) {
        window.title = title
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    var isShown: Bool { window.alphaValue > 0 }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        resolveCallback(nil)
        onUserClose?()
        return false
    }

    /// Loads `url` in this view and waits for a navigation to an address `matching` accepts. That navigation is cancelled and its
    /// address returned. Nil when the page refuses, errors, the window is closed, or nothing arrives in time.
    func awaitCallback(from url: URL, matching: @escaping (URL) -> Bool, timeout: TimeInterval) async -> URL? {
        resolveCallback(nil)
        let timer = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(timeout))) != nil else { return }
            self?.resolveCallback(nil)
        }
        let found = await withCheckedContinuation { (c: CheckedContinuation<URL?, Never>) in
            callbackContinuation = c
            callbackMatcher = matching
            webView.load(URLRequest(url: url))
        }
        timer.cancel()
        if found == nil {
            webView.stopLoading()
            webView.load(URLRequest(url: URL(string: "about:blank")!))
        }
        return found
    }

    private func resolveCallback(_ url: URL?) {
        callbackMatcher = nil
        callbackContinuation?.resume(returning: url)
        callbackContinuation = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = navigationAction.request.url, callbackMatcher?(url) == true {
            decisionHandler(.cancel)
            resolveCallback(url)
        } else { decisionHandler(.allow) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if callbackContinuation != nil, navigationResponse.isForMainFrame,
           let status = (navigationResponse.response as? HTTPURLResponse)?.statusCode, status >= 400 { resolveCallback(nil) }
        decisionHandler(.allow)
    }

    // MARK: Loading and scripts

    func load(_ url: URL, timeout: TimeInterval = 30) async {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            self?.finishLoad()
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            loadContinuation = c
            webView.load(URLRequest(url: url))
        }
        timer.cancel()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoad()
        if callbackContinuation != nil { Task { await self.resolveIfUnsupportedPage() } }
    }

    /// An authorize page that says the browser is not supported, or shows nothing, will never come back: give up early.
    private func resolveIfUnsupportedPage() async {
        func pageText() async -> String {
            ((await run("return (document.body && document.body.innerText) || ''")) ?? "").lowercased()
        }
        guard callbackContinuation != nil, webView.url?.scheme != "about" else { return }
        let lower = await pageText()
        if lower.contains("not supported") || lower.contains("unsupported browser") { resolveCallback(nil); return }
        // Instagram and TikTok fill the page with scripts after didFinish: only an empty page that STAYS empty counts.
        guard lower.trimmingCharacters(in: .whitespacesAndNewlines).count < 20 else { return }
        guard (try? await Task.sleep(nanoseconds: 6_000_000_000)) != nil, callbackContinuation != nil else { return }
        if await pageText().trimmingCharacters(in: .whitespacesAndNewlines).count < 20 { resolveCallback(nil) }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishLoad() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { resolveCallback(nil) }
        finishLoad()
    }
    private func finishLoad() { loadContinuation?.resume(); loadContinuation = nil }

    /// Runs a script body (it may `return` a value and `await`) and gives back the result as text.
    func run(_ body: String) async -> String? {
        let any = try? await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
        if let s = any as? String { return s }
        if let b = any as? Bool { return b ? "true" : "false" }
        return any.map { "\($0)" }
    }

    func signedIn() async -> Bool { BrowserSignIn.isSignedIn(platform, cookies: await Self.cookies(account)) }

    /// Best-effort account name, read from the site's own page.
    func readHandle() async -> String? {
        if webView.url?.host?.hasSuffix(platform == .instagram ? "instagram.com" : "tiktok.com") != true {
            await load(platform == .instagram ? URL(string: "https://www.instagram.com/")! : URL(string: "https://www.tiktok.com/")!)
        }
        let h = await run(BrowserScripts.handle(platform))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (h?.isEmpty ?? true) ? nil : h
    }

    /// Forgets the sign-in: all saved site data for this account.
    func signOut() async {
        let store = webView.configuration.websiteDataStore
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        webView.load(URLRequest(url: URL(string: "about:blank")!))
    }
}

extension SessionBrowser: WKHTTPCookieStoreObserver {
    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in self.onCookiesChanged?() }
    }
}
