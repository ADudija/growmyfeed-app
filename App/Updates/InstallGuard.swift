import Foundation

/// When an update must wait: restarting while the agent is making posts would cut the run short.
enum InstallGuard {
    static func canInstall(postsBeingMade: Bool) -> Bool { !postsBeingMade }
}
