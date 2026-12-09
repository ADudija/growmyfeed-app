import Foundation

/// One lock file per draft (<store root>/posting/<id>.lock), so the app and the agent tool process
/// never post the same draft at the same time. Created with O_EXCL; a lock older than 10 minutes is stale and taken over.
public struct PostLock: Sendable {
    public static let staleAfter: TimeInterval = 600
    let url: URL

    public static func url(root: URL, id: String) -> URL {
        root.appendingPathComponent("posting", isDirectory: true).appendingPathComponent("\(id).lock")
    }

    /// Takes the lock, or returns nil when someone else holds a fresh one.
    public static func acquire(root: URL, id: String, now: Date = Date()) -> PostLock? {
        let fm = FileManager.default
        let url = url(root: root, id: id)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        for _ in 0..<2 {
            let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            if fd >= 0 {
                let pid = "\(ProcessInfo.processInfo.processIdentifier)\n"
                _ = pid.withCString { write(fd, $0, strlen($0)) }
                close(fd)
                return PostLock(url: url)
            }
            guard errno == EEXIST else { return nil }
            let made = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            guard let made, now.timeIntervalSince(made) > staleAfter else { return nil }
            try? fm.removeItem(at: url)
        }
        return nil
    }

    public func release() { try? FileManager.default.removeItem(at: url) }
}
