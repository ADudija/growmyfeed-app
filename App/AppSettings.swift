import Foundation
import Observation

/// Small settings in UserDefaults. With GMF_HOME set (tests, scratch runs) a separate suite is used.
@MainActor
@Observable
final class AppSettings {
    private let defaults: UserDefaults

    var onboarded: Bool { didSet { defaults.set(onboarded, forKey: "onboarded") } }
    var imageFolderPath: String? { didSet { defaults.set(imageFolderPath, forKey: "imageFolderPath") } }
    var imageFolderBookmark: Data? { didSet { defaults.set(imageFolderBookmark, forKey: "imageFolderBookmark") } }
    var morningDrafts: Bool { didSet { defaults.set(morningDrafts, forKey: "morningDrafts") } }
    /// When "Make drafts every morning" last ran.
    var lastMorningRun: Date? { didSet { defaults.set(lastMorningRun?.timeIntervalSince1970, forKey: "lastMorningRun") } }
    var showMenuBar: Bool { didSet { defaults.set(showMenuBar, forKey: "showMenuBar") } }
    var showNotch: Bool { didSet { defaults.set(showNotch, forKey: "showNotch") } }
    /// find_images may search Pinterest when the folder has nothing that fits.
    var pinterest: Bool { didSet { defaults.set(pinterest, forKey: "pinterest") } }
    /// make_slideshow remakes Pinterest pictures as original images with the user's OpenAI key.
    var redraw: Bool { didSet { defaults.set(redraw, forKey: "redraw") } }
    /// The agent may approve and skip drafts itself (approve_draft, skip_draft).
    var autoApprove: Bool { didSet { defaults.set(autoApprove, forKey: "autoApprove") } }
    /// The agent's post_draft tool may post for real (default off).
    var autoPost: Bool { didSet { defaults.set(autoPost, forKey: "autoPost") } }
    var licenseKey: String? { didSet { defaults.set(licenseKey, forKey: "licenseKey") } }
    /// Dodo's id for this Mac's activation, and when the server last confirmed it.
    var licenseInstanceID: String? { didSet { defaults.set(licenseInstanceID, forKey: "licenseInstanceID") } }
    /// Seats that could not be freed yet (offline): "key\tinstanceID", retried later.
    var pendingReleases: [String] { didSet { defaults.set(pendingReleases, forKey: "pendingLicenseReleases") } }
    var licenseCheckedAt: Date? { didSet { defaults.set(licenseCheckedAt?.timeIntervalSince1970, forKey: "licenseCheckedAt") } }

    init() {
        if let override = ProcessInfo.processInfo.environment["GMF_HOME"], !override.isEmpty,
           let suite = UserDefaults(suiteName: "app.growmyfeed.scratch") {
            defaults = suite
        } else {
            defaults = .standard
        }
        let d = defaults
        onboarded = d.bool(forKey: "onboarded")
        imageFolderPath = d.string(forKey: "imageFolderPath")
        imageFolderBookmark = d.data(forKey: "imageFolderBookmark")
        morningDrafts = d.bool(forKey: "morningDrafts")
        lastMorningRun = (d.object(forKey: "lastMorningRun") as? Double).map { Date(timeIntervalSince1970: $0) }
        showMenuBar = d.object(forKey: "showMenuBar") as? Bool ?? true
        showNotch = d.object(forKey: "showNotch") as? Bool ?? true
        pinterest = d.object(forKey: "pinterest") as? Bool ?? true
        redraw = d.object(forKey: "redraw") as? Bool ?? true
        autoApprove = d.bool(forKey: "autoApprove")
        autoPost = d.bool(forKey: "autoPost")
        licenseKey = d.string(forKey: "licenseKey")
        licenseInstanceID = d.string(forKey: "licenseInstanceID")
        pendingReleases = d.stringArray(forKey: "pendingLicenseReleases") ?? []
        licenseCheckedAt = (d.object(forKey: "licenseCheckedAt") as? Double).map { Date(timeIntervalSince1970: $0) }
    }
}
