import Foundation

/// One update line for the sidebar and Settings › About: what it says and its one button.
struct UpdateNote: Equatable {
    enum Action: Equatable { case check, download, install }

    var text: String
    var sub: String?
    var button: String?
    var action: Action?
    /// 0…1 while downloading; nil otherwise.
    var progress: Double?
    var busy = false
    var isError = false
}

extension Updater {
    /// The line for the current state; nil when there is nothing to say (idle, up to date).
    var line: UpdateNote? {
        switch status {
        case .idle, .upToDate:
            return nil
        case .checking:
            return UpdateNote(text: UpdateCopy.checking, busy: true)
        case .available(let r):
            return UpdateNote(text: UpdateCopy.available(r.version), sub: r.notes, button: UpdateCopy.download, action: .download)
        case .downloading(let r, let progress):
            let text = progress == nil ? UpdateCopy.preparing : UpdateCopy.downloading(r.version)
            return UpdateNote(text: text, sub: progress.map { "\(Int(($0 * 100).rounded()))%" }, progress: progress ?? 1, busy: progress == nil)
        case .ready(let r):
            return UpdateNote(text: UpdateCopy.ready, sub: UpdateCopy.readyDetail(r.version), button: UpdateCopy.installRestart, action: .install)
        case .installing(let r):
            return UpdateNote(text: UpdateCopy.installing(r.version), busy: true)
        case .failed(let text):
            return UpdateNote(text: text, button: UpdateCopy.tryAgain, action: .check, isError: true)
        }
    }

    /// The sidebar shows the line only while an update is on its way or failed after one was found.
    var sidebarLine: UpdateNote? {
        guard release != nil || failedVersion != nil else { return nil }
        return line
    }

    func perform(_ action: UpdateNote.Action) {
        switch action {
        case .check: retry()
        case .download: download()
        case .install: installAndRestart()
        }
    }

    /// "Try again" after an error: a fresh check.
    func retry() {
        failedVersion = nil
        status = .idle
        checkForUpdates()
    }
}
