import AppKit
import Foundation
import os

/// Connecting accounts and posting. The API is used when the account is connected; otherwise the phone and folder routes work with no setup.
extension AppModel {
    var coordinator: PostCoordinator { PostCoordinator(store: store, accounts: accountStore) }

    func isConnected(_ p: PostPlatform) -> Bool { _ = accountsTick; return accountStore.isConnected(p) }
    /// Every account in the list, connected or not (research only).
    var accounts: [Account] { _ = accountsTick; return accountStore.accounts() }
    /// The accounts that can post.
    var connectedAccounts: [Account] { accounts.filter { accountStore.isConnected($0) } }
    func accounts(on p: PostPlatform) -> [Account] { accounts.filter { $0.platform == p && accountStore.isConnected($0) } }
    /// The account the app is in. Saved; the first one until picked.
    var activeAccountID: String? {
        get { _ = accountsTick; return accountStore.activeAccount()?.id }
        set {
            do { try accountStore.setActive(newValue) } catch { errorMessage = Redact.error(error) }
            accountsTick += 1
        }
    }
    /// Whether this draft can go to the platform through the API, from the account it belongs to.
    func canPost(_ draft: Draft, on p: PostPlatform) -> Bool {
        _ = accountsTick
        return accountStore.account(for: draft, on: p).map { accountStore.isConnected($0) } ?? false
    }
    /// At least one account of any platform: the one rule that gates the app.
    var hasAccount: Bool { !connectedAccounts.isEmpty }
    /// The gate only applies once connecting actually works; an unreachable server never locks anyone out.
    var needsAccount: Bool { connectOpen && !hasAccount }
    func refreshConnectOpen() async {
        let h = await coordinator.health()
        connectOpen = (h?.tiktok ?? false) || (h?.instagram ?? false)
    }
    /// The name of the first connected account on a platform.
    func handle(_ p: PostPlatform) -> String? { accounts(on: p).first?.handle }
    /// Whether the server has GrowMyFeed's app keys for this platform. False when it cannot be reached.
    func platformReady(_ p: PostPlatform) async -> Bool { await coordinator.health()?.ready(p) ?? false }

    /// One Connect: log in once in GrowMyFeed's own browser, then say yes on the permission page in the same window. If the
    /// site will not work in that window, the system browser is used for the permission step instead. It always adds an
    /// account, with its own browser; connecting a platform user that is already in the list updates that account instead.
    func connect(_ p: PostPlatform) {
        guard research.beginConnect(p) else { return }
        accountMismatch = nil
        Task {
            defer { research.endConnect(p) }
            var prepared: Account?
            do {
                let coord = coordinator
                // A research-only account of this platform is filled in; otherwise a fresh one gets its own browser.
                let account = try accountStore.accounts(on: p).first { !accountStore.isConnected($0) } ?? accountStore.addResearchAccount(p)
                prepared = account
                guard await platformReady(p) else { throw PostingError.notReady(p) }
                let provider = coord.authProvider(p)
                let pkce = PKCE()
                let state = PKCE.randomString(bytes: 16)
                let url = try provider.authorizeURL(state: state, pkce: pkce)
                let back: URL
                if let embedded = await research.authorize(account, url: url) {
                    Self.connectLog.info("connect \(p.rawValue, privacy: .public): embedded browser")
                    back = embedded
                } else {
                    Self.connectLog.info("connect \(p.rawValue, privacy: .public): fell back to the system browser")
                    back = try await WebSignIn.run(url: url, redirect: ServerAuth.returnAddress(p))
                }
                let token = try await provider.token(fromCallback: back, state: state, pkce: pkce)
                let done = try await coord.finishSignIn(p, token: token, adopting: account.id)
                // The same platform user was already in the list: its account was updated, this prepared one is not needed.
                if done.id != account.id { await discard(account) }
                let before = accountStore.activeAccount()?.id
                try accountStore.setActive(done.id)
                // A second or later account has no feed yet: ask what it is about, starting from the account the user was in.
                if connectedAccounts.count >= 2, accountStore.config().feeds[done.id] == nil {
                    feedSetup = FeedSetup(accountID: done.id, sourceID: before == done.id ? nil : before)
                }
                switcherPlatform = nil
                accountMismatch = accountStore.account(done.id).flatMap { AccountMismatch.detect($0) }
            } catch {
                errorMessage = Redact.error(error)
                if let a = prepared, let now = accountStore.account(a.id), !accountStore.isConnected(now), !now.researchSignedIn { await discard(now) }
            }
            accountsTick += 1
        }
    }

    private static let connectLog = Logger(subsystem: "app.growmyfeed", category: "connect")

    /// Removes an account that never got connected, with its browser data.
    private func discard(_ a: Account) async {
        try? accountStore.disconnect(a.id)
        await research.signOut(a, delete: true)
        accountsTick += 1
    }

    /// Forgets this one account: its token and its saved sign-in in GrowMyFeed's browser. The others stay.
    func disconnect(_ a: Account) { Task { await disconnectNow(a) } }

    /// Its scheduled posts come off the server first. If that cannot be confirmed (offline) the account stays connected and the
    /// user chooses: try again online, or disconnect anyway (the cancel is repeated at every sync, but the server may post first).
    func disconnectNow(_ a: Account, force: Bool = false) async {
        let open = await scheduler.cancelAll(accountID: a.id)
        if open > 0 && !force {
            disconnectBlocked = a
            return
        }
        disconnectBlocked = nil
        do { try accountStore.disconnect(a.id) } catch { errorMessage = Redact.error(error) }
        if accountMismatch?.accountID == a.id { accountMismatch = nil }
        accountsTick += 1
        reload()
        await research.signOut(a, delete: true)
    }

    /// Mismatch choice "Use @b for both": the research browser signs out and back in, this time as the posting account.
    func useConnectedAccountForBoth(_ a: Account) {
        accountMismatch = nil
        Task {
            await research.signOut(a)
            research.signIn(a)
        }
    }

    /// Mismatch choice "Try again": forget this account and connect from the start.
    func retryConnect(_ a: Account) {
        Task {
            await disconnectNow(a)
            guard disconnectBlocked == nil else { return }
            connect(a.platform)
        }
    }

    func updateAccounts(_ change: (inout AccountsConfig) -> Void) {
        var c = accountStore.config()
        change(&c)
        do { try accountStore.save(c) } catch { errorMessage = Redact.error(error) }
        accountsTick += 1
    }

    func setAutoPost(_ on: Bool) {
        settings.autoPost = on
        writeStoreSettings()
    }

    // MARK: Posting

    /// Posts to each platform: the API where it is connected (and the image host is set up), the folder route for the rest.
    func post(_ draft: Draft, to platforms: [PostPlatform]) {
        guard !platforms.isEmpty, !postingIDs.contains(draft.id) else { return }
        let viaAPI = platforms.filter { canPost(draft, on: $0) }
        let manual = platforms.filter { !viaAPI.contains($0) }
        guard !viaAPI.isEmpty else {
            saveForUpload(draft)
            postNotice = "Your pictures are in a folder and the caption is copied. Connect \(platforms.map(\.label).joined(separator: " and ")) in Settings › Accounts to post from here."
            return
        }
        postingIDs.insert(draft.id)
        let coord = coordinator
        Task {
            let results = await coord.post(draft, to: viaAPI)
            postingIDs.remove(draft.id)
            reload()
            var lines = results.map { $0.outcome?.note ?? "\($0.platform.label) did not work. \($0.error ?? "")" }
            if results.contains(where: { $0.ok && !$0.posted }) { lines.append("Not marked as posted yet. Finish it in the app, then tap Mark posted.") }
            if !manual.isEmpty {
                saveForUpload(draft)
                lines.append("For \(manual.map(\.label).joined(separator: " and ")): your pictures are in a folder and the caption is copied.")
            }
            postNotice = lines.joined(separator: "\n")
        }
    }

    private func slideFiles(_ draft: Draft) -> [URL] { draft.slides.indices.map { slideURL(draft, $0) } }

    /// AirDrop the slide pictures; the caption is copied so it can be pasted on the phone.
    func sendToPhone(_ draft: Draft) {
        copyCaption(draft)
        let files = slideFiles(draft)
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: files) else {
            errorMessage = "AirDrop is not available on this Mac. Use Save for upload instead."
            return
        }
        service.perform(withItems: files)
    }

    /// Opens the folder with the pictures and copies the caption.
    func saveForUpload(_ draft: Draft) {
        copyCaption(draft)
        let folder = approvedFolder(draft)
        if FileManager.default.fileExists(atPath: folder.path) { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
        else { NSWorkspace.shared.activateFileViewerSelecting(slideFiles(draft)) }
    }
}
