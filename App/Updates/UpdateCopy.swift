import Foundation

/// Every word the update UI says, in one place.
enum UpdateCopy {
    static let offTitle = "Updates are off in this build"
    static let offText = "This copy of GrowMyFeed can't update itself. Released versions check for updates on their own and install them with one click."

    static let busyTitle = "Posts are being made"
    static let busyText = "Install the update once they are done. Nothing was stopped."

    static let checking = "Checking…"
    static let upToDateTitle = "You're up to date"
    static func upToDateText(_ v: String) -> String { "GrowMyFeed \(v) is the latest version." }
    static let failedTitle = "Couldn't check for updates"
    static let failedText = "Check your connection and try again later."
    static func foundTitle(_ v: String) -> String { "GrowMyFeed \(v) is available" }
    static let foundText = "Download it now? You choose when to install it."
    static let check = "Check now"
    static let tryAgain = "Try again"
    static let download = "Download"
    static let installRestart = "Restart to install"
    static let later = "Later"
    static let automatic = "Install updates automatically"
    static let automaticDetail = "Downloads in the background and installs when you quit."
    static let aboutDetail = "GrowMyFeed checks once a day."

    static func version(_ v: String) -> String { "Version \(v)" }
    static func available(_ v: String) -> String { "Update \(v) is available" }
    static let ready = "Update ready"
    static func readyDetail(_ v: String) -> String { "\(v) is downloaded. Restart to install." }
    static func downloading(_ v: String) -> String { "Downloading \(v)…" }
    static func installing(_ v: String) -> String { "Installing \(v)…" }
    static let preparing = "Getting it ready…"
    static func updatedTo(_ v: String) -> String { "Updated to \(v)" }

    // Errors, in plain words.
    static let errorOffline = "Couldn't reach the update server. Check your internet connection and try again."
    static let errorDownload = "The download stopped. Check your internet connection and try again."
    static let errorSignature = "The update didn't pass its safety check, so nothing was changed."
    static let errorInstall = "The update couldn't be installed. Nothing was changed."
    static let errorOther = "Something went wrong with the update. Nothing was changed."
}
