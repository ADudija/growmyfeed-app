import Foundation
import ImageIO

public struct Approver: Sendable {
    public let store: DraftStore
    public let outputRoot: URL

    public init(store: DraftStore,
                outputRoot: URL = Approver.defaultOutput) {
        self.store = store
        self.outputRoot = outputRoot
    }

    /// ~/Pictures/GrowMyFeed/Approved, or inside GMF_HOME for test copies so they never write to the real Pictures folder.
    public static var defaultOutput: URL {
        if let o = ProcessInfo.processInfo.environment["GMF_HOME"], !o.isEmpty {
            return URL(fileURLWithPath: o, isDirectory: true).appendingPathComponent("Approved", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/GrowMyFeed/Approved", isDirectory: true)
    }

    public static func slug(_ title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        var out = ""
        var lastDash = true
        for ch in folded where ch.isASCII {
            if ch.isLetter || ch.isNumber { out.append(ch); lastDash = false }
            else if !lastDash { out.append("-"); lastDash = true }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "post" : String(out.prefix(60))
    }

    public func folderURL(for draft: Draft) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return outputRoot.appendingPathComponent("\(f.string(from: draft.created))-\(Self.slug(draft.title))", isDirectory: true)
    }

    /// The folder a draft was exported to, if it still exists.
    public func exportedFolder(for draft: Draft) -> URL? {
        guard let path = draft.approvedFolderPath else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func freshFolder(for draft: Draft) -> URL {
        let fm = FileManager.default
        let base = folderURL(for: draft)
        var dest = base
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent)-\(n)", isDirectory: true)
            n += 1
        }
        return dest
    }

    /// Writes the slides (9:16 and 4:5) and caption.txt into dest, replacing what an earlier export left there.
    private func export(_ draft: Draft, into dest: URL) throws {
        let fm = FileManager.default
        let feed = dest.appendingPathComponent("feed-4x5", isDirectory: true)
        if fm.fileExists(atPath: dest.path) {
            for f in (try? fm.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix("slide-") {
                try? fm.removeItem(at: f)
            }
            try? fm.removeItem(at: feed)
        }
        try fm.createDirectory(at: feed, withIntermediateDirectories: true)
        for i in draft.slides.indices {
            let name = "slide-\(i + 1).png"
            let src = store.slidePNG(draftID: draft.id, index: i)
            try fm.copyItem(at: src, to: dest.appendingPathComponent(name))
            if let data = try? Data(contentsOf: src),
               let provider = CGImageSourceCreateWithData(data as CFData, nil),
               let full = CGImageSourceCreateImageAtIndex(provider, 0, nil),
               let crop = SlideRenderer.feedCrop(full),
               let png = SlideRenderer.pngData(crop) {
                try png.write(to: feed.appendingPathComponent(name))
            }
        }
        try draft.caption.write(to: dest.appendingPathComponent("caption.txt"), atomically: true, encoding: .utf8)
    }

    /// Exports a waiting (or skipped) draft into a new folder and marks it approved.
    /// Does nothing for a draft that is already approved or posted, so a double tap makes no "-2" folder.
    @discardableResult
    public func approve(_ id: String) throws -> URL {
        let draft = try store.get(id)
        guard draft.status == .waiting || draft.status == .skipped else {
            return exportedFolder(for: draft) ?? folderURL(for: draft)
        }
        let dest = freshFolder(for: draft)
        do { try export(draft, into: dest) } catch {
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
        try store.setStatus(id, .approved)
        var d = try store.get(id)
        d.approvedFolderPath = dest.path
        try store.save(d)
        return dest
    }

    /// Refreshes the slides and caption.txt of an approved draft in its own folder.
    public func reexport(_ id: String) throws {
        let draft = try store.get(id)
        guard draft.status == .approved else { return }
        let dest = exportedFolder(for: draft) ?? freshFolder(for: draft)
        try export(draft, into: dest)
        if draft.approvedFolderPath != dest.path {
            var d = try store.get(id)
            d.approvedFolderPath = dest.path
            try store.save(d)
        }
    }

    /// Puts an approved draft back to `status` (default waiting) and moves its exported folder to the Trash.
    public func unapprove(_ id: String, to status: DraftStatus = .waiting) throws {
        let draft = try store.get(id)
        guard draft.status == .approved else { return }
        if let folder = exportedFolder(for: draft) {
            try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        }
        try store.setStatus(id, status)
        var d = try store.get(id)
        d.approvedFolderPath = nil
        try store.save(d)
    }
}
