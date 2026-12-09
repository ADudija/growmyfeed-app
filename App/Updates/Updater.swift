import AppKit
import os
import Sparkle

/// Sparkle with our own user driver (`UpdateDriver.swift`): Sparkle's windows never appear, every state shows in the
/// sidebar line and Settings › About. Without SUPublicEDKey the updater never starts and every entry point says once,
/// in an alert, that this build does not update itself.
/// Debug builds: `-demoUpdate checking|uptodate|available|downloading|ready|installing|error` fakes a state.
@MainActor
final class Updater: NSObject, ObservableObject {
    static let shared = Updater()
    static let log = Logger(subsystem: "app.growmyfeed", category: "updates")

    /// A newer release from the appcast.
    struct Release: Equatable {
        var version: String
        /// One short line from the appcast item's description.
        var notes: String?
    }

    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        /// `progress` is 0…1, nil while the download is unpacked.
        case downloading(Release, progress: Double?)
        case ready(Release)
        case installing(Release)
        case failed(String)
    }

    @Published var status: Status = .idle
    @Published private(set) var automatic = false
    /// An update that was on its way when an error ended it: the line stays to offer "Try again".
    @Published var failedVersion: String?
    let isConfigured: Bool
    let demo: Bool

    var updater: SPUUpdater?
    /// True while the agent is making posts; set by the app. An install waits for it to end.
    var postsBeingMade: () -> Bool = { false }
    // Sparkle's pending answers; at most one of them is waiting at a time.
    var foundReply: ((SPUUserUpdateChoice) -> Void)?
    var readyReply: ((SPUUserUpdateChoice) -> Void)?
    var installOnQuitNow: (() -> Void)?
    var cancelDownload: (() -> Void)?
    var expectedBytes: UInt64 = 0
    var receivedBytes: UInt64 = 0
    /// The running check was started from a menu.
    var announceResult = false

    var release: Release? {
        switch status {
        case .available(let r), .ready(let r), .installing(let r), .downloading(let r, _): r
        default: nil
        }
    }

    /// The automatic toggle works only once Sparkle has started (or in a demo).
    var canSetAutomatic: Bool { demo || updater != nil }

    var installedVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    private override init() {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        var demoState: String?
        #if DEBUG
        demoState = UserDefaults.standard.string(forKey: "demoUpdate")
        #endif
        demo = demoState != nil
        isConfigured = demo || !key.trimmingCharacters(in: .whitespaces).isEmpty
        super.init()
        if let demoState {
            status = Self.demoStatus(demoState)
            automatic = true
            #if DEBUG
            if demoState == "error" { failedVersion = Self.demoRelease.version }
            #endif
        }
    }

    /// Call once at launch: starts Sparkle and its daily background check.
    func start() {
        guard isConfigured, !demo, updater == nil else { return }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        #if !DEBUG
        // A feed address saved in the app's preferences would outrank the built-in one: drop it.
        _ = updater.clearFeedURLFromUserDefaults()
        #endif
        do {
            try updater.start()
            self.updater = updater
            automatic = updater.automaticallyDownloadsUpdates
            announceIfUpdated()
        } catch {
            Self.log.error("updater did not start: \(error.localizedDescription, privacy: .private)")
            status = .failed(Self.plainWords(error))
        }
    }

    // MARK: Actions

    /// "Check for Updates…" in a menu: nothing on screen shows the result there, so it gets its own message.
    func checkFromMenu() {
        switch status {
        case .available: announceFound(); return
        case .checking, .downloading, .installing, .ready: return
        default: break
        }
        announceResult = true
        checkForUpdates()
    }

    /// Every "Check for Updates" in the app comes here.
    func checkForUpdates() {
        guard isConfigured else { announceOff(); return }
        switch status {
        case .checking, .downloading, .installing, .available, .ready: return
        default: break
        }
        if demo { demoCheck(); return }
        if updater == nil { start() }
        guard let updater else { return }
        status = .checking
        updater.checkForUpdates()
    }

    /// "Download" on an available update.
    func download() {
        guard case .available(let r) = status else { return }
        if demo { demoDownload(r); return }
        guard let reply = foundReply else { return }
        foundReply = nil
        status = .downloading(r, progress: 0)
        reply(.install)
    }

    /// "Restart to install". On an update that is only available it starts the download first.
    func installAndRestart() {
        guard isConfigured else { announceOff(); return }
        if case .available = status { download(); return }
        guard case .ready(let r) = status else { return }
        guard InstallGuard.canInstall(postsBeingMade: postsBeingMade()) else {
            UpdateAlert.show(UpdateCopy.busyTitle, UpdateCopy.busyText)
            return
        }
        status = .installing(r)
        if demo { return }
        UserDefaults.standard.set(r.version, forKey: Self.pendingKey)
        if let reply = readyReply {
            readyReply = nil
            reply(.install)
        } else if let reply = foundReply {
            foundReply = nil
            reply(.install)
        } else if let now = installOnQuitNow {
            installOnQuitNow = nil
            now()
        } else {
            failed(UpdateCopy.errorInstall)
        }
    }

    func setAutomatic(_ on: Bool) {
        guard isConfigured else { return }
        updater?.automaticallyChecksForUpdates = true
        updater?.automaticallyDownloadsUpdates = on
        automatic = on
    }

    /// An error ends the attempt.
    func failed(_ text: String) {
        if let version = release?.version { failedVersion = version }
        status = .failed(text)
        UserDefaults.standard.removeObject(forKey: Self.pendingKey)
    }

    // MARK: Messages

    func announceFound() {
        guard case .available(let r) = status else { return }
        if UpdateAlert.confirm(UpdateCopy.foundTitle(r.version), UpdateCopy.foundText, action: UpdateCopy.download, cancel: UpdateCopy.later) { download() }
    }

    private func announceOff() { UpdateAlert.show(UpdateCopy.offTitle, UpdateCopy.offText) }

    static let pendingKey = "updatePendingVersion"

    /// After the relaunch: a short note when this launch is the update that was installed.
    private func announceIfUpdated() {
        let defaults = UserDefaults.standard
        guard let pending = defaults.string(forKey: Self.pendingKey) else { return }
        defaults.removeObject(forKey: Self.pendingKey)
        guard pending == installedVersion else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            UpdateAlert.show(UpdateCopy.updatedTo(installedVersion), "")
        }
    }

    // MARK: Helpers

    static func release(from item: SUAppcastItem) -> Release {
        Release(version: item.displayVersionString, notes: shortNotes(item.itemDescription))
    }

    /// The appcast description as one short plain line (tags and extra space removed, at most ~140 characters).
    static func shortNotes(_ text: String?) -> String? {
        guard let text else { return nil }
        let plain = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else { return nil }
        guard plain.count > 140 else { return plain }
        return String(plain.prefix(139)).trimmingCharacters(in: .whitespaces) + "…"
    }

    static func plainWords(_ error: Error) -> String {
        let e = error as NSError
        guard e.domain == SUSparkleErrorDomain else { return UpdateCopy.errorOffline }
        switch e.code {
        case 1000, 1002, 1004: return UpdateCopy.errorOffline
        case 2000, 2001: return UpdateCopy.errorDownload
        case 3000, 3001, 3002, 4009: return UpdateCopy.errorSignature
        case 4000...4999: return UpdateCopy.errorInstall
        default: return UpdateCopy.errorOther
        }
    }
}

/// Plain system alerts for the few messages a menu item needs.
@MainActor
enum UpdateAlert {
    static func show(_ title: String, _ text: String) { _ = confirm(title, text, action: "OK", cancel: nil) }

    /// True when the action button was chosen.
    static func confirm(_ title: String, _ text: String, action: String, cancel: String?) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: action)
        if let cancel { alert.addButton(withTitle: cancel) }
        return alert.runModal() == .alertFirstButtonReturn
    }
}
