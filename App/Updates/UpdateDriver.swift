import AppKit
import Sparkle

/// Sparkle's user driver: every callback turns into a `Status`; nothing here opens a window.
/// Sparkle calls these on the main thread.
extension Updater: SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Info.plist already turns daily checks on; this only runs if that key is ever removed.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        status = .checking
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let r = Self.release(from: appcastItem)
        guard !appcastItem.isInformationOnlyUpdate else { reply(.dismiss); status = .idle; return }
        foundReply = reply
        switch state.stage {
        case .notDownloaded: status = .available(r)
        case .downloaded: status = .ready(r)
        case .installing: status = .installing(r)
        @unknown default: status = .available(r)
        }
        if announceResult { announceResult = false; announceFound() }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        status = .upToDate
        if announceResult {
            announceResult = false
            UpdateAlert.show(UpdateCopy.upToDateTitle, UpdateCopy.upToDateText(installedVersion))
        }
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        Self.log.error("update error: \((error as NSError).description, privacy: .private)")
        failed(Self.plainWords(error))
        if announceResult { announceResult = false; UpdateAlert.show(UpdateCopy.failedTitle, UpdateCopy.failedText) }
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        cancelDownload = cancellation
        expectedBytes = 0
        receivedBytes = 0
        if let r = release { status = .downloading(r, progress: 0) }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expectedBytes = expectedContentLength
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        receivedBytes += length
        guard let r = release else { return }
        let progress = expectedBytes > 0 ? min(1, Double(receivedBytes) / Double(expectedBytes)) : 0
        status = .downloading(r, progress: progress)
    }

    func showDownloadDidStartExtractingUpdate() {
        cancelDownload = nil
        if let r = release { status = .downloading(r, progress: nil) }
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard let r = release else { reply(.dismiss); return }
        readyReply = reply
        status = .ready(r)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        if let r = release { status = .installing(r) }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        status = .idle
        acknowledgement()
    }

    func showUpdateInFocus() {
        NSApp.activate()
    }

    /// The update session ended (dismissed, cancelled, finished). An update waiting to install on quit stays.
    func dismissUpdateInstallation() {
        foundReply = nil
        readyReply = nil
        cancelDownload = nil
        switch status {
        case .ready where installOnQuitNow != nil: break
        case .installing:
            // The session ended without the app quitting: Sparkle may be about to quit it, so wait before calling it a failure.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard let self, case .installing = self.status else { return }
                self.failed(UpdateCopy.errorInstall)
            }
        case .checking, .available, .downloading, .ready: status = .idle
        default: break
        }
    }
}

extension Updater: SPUUpdaterDelegate {
    /// The feed named in this build's Info.plist (a test build can point it at the fixed local feed, see UpdateFeed).
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        UpdateFeed.url(plistFeed: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, defaults: .standard)
    }

    /// "Install automatically": Sparkle downloaded the update in the background and installs it when the app quits.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        installOnQuitNow = immediateInstallHandler
        status = .ready(Self.release(from: item))
        return true
    }
}

#if DEBUG
/// `-demoUpdate <state>`: the states for screenshots, and a fake check / download that move between them.
extension Updater {
    static let demoRelease = Release(version: "1.1.0", notes: "Faster Make and a calmer Today screen.")

    static func demoStatus(_ name: String) -> Status {
        switch name {
        case "checking": .checking
        case "uptodate": .upToDate
        case "available": .available(demoRelease)
        case "downloading": .downloading(demoRelease, progress: 0.42)
        case "ready": .ready(demoRelease)
        case "installing": .installing(demoRelease)
        case "error": .failed(UpdateCopy.errorOffline)
        default: .idle
        }
    }

    func demoCheck() {
        status = .checking
        Task {
            try? await Task.sleep(for: .seconds(1))
            status = .available(Self.demoRelease)
        }
    }

    func demoDownload(_ r: Release) {
        Task {
            for step in 0...10 {
                status = .downloading(r, progress: Double(step) / 10)
                try? await Task.sleep(for: .milliseconds(200))
            }
            status = .ready(r)
        }
    }
}
#else
extension Updater {
    static func demoStatus(_ name: String) -> Status { .idle }
    func demoCheck() {}
    func demoDownload(_ r: Release) {}
}
#endif
