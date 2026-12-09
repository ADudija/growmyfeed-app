import Foundation
import SQLite3

public enum StoreError: Error, CustomStringConvertible {
    case sqlite(String)
    case notFound(String)
    case render(String)
    case badInput(String)

    public var description: String {
        switch self {
        case .sqlite(let m): "database error: \(m)"
        case .notFound(let id): "no draft with id \(id)"
        case .render(let m): "render failed: \(m)"
        case .badInput(let m): m
        }
    }
}

/// Drafts live as folders (draft.json + slide PNGs) with one SQLite index next to them.
/// Every operation opens its own connection (WAL + busy timeout), so the app and the cli can write at once.
public struct DraftStore: Sendable {
    public let root: URL

    public init(root: URL = DraftStore.defaultRoot) {
        self.root = root
    }

    public static var defaultRoot: URL {
        if let override = ProcessInfo.processInfo.environment["GMF_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GrowMyFeed", isDirectory: true)
    }

    public var draftsFolder: URL { root.appendingPathComponent("Drafts", isDirectory: true) }
    var indexURL: URL { root.appendingPathComponent("index.sqlite") }

    public func folder(for id: String) -> URL { draftsFolder.appendingPathComponent(id, isDirectory: true) }
    public func slidePNG(draftID: String, index: Int) -> URL { folder(for: draftID).appendingPathComponent("slide-\(index + 1).png") }

    // MARK: Public API

    /// Creates a draft: copies the source images, renders every slide, writes draft.json, adds the index row.
    @discardableResult
    public func create(title: String, caption: String, why: String? = nil, slides: [Slide], accountID: String? = nil) throws -> Draft {
        guard !slides.isEmpty else { throw StoreError.badInput("a draft needs at least one slide") }
        let fm = FileManager.default
        try fm.createDirectory(at: draftsFolder, withIntermediateDirectories: true)
        var id = Self.newID()
        while fm.fileExists(atPath: folder(for: id).path) { id = Self.newID() }

        // Build in a hidden folder, then rename, so a folder watcher never sees half a draft.
        let tmp = draftsFolder.appendingPathComponent(".tmp-\(id)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        var stored: [Slide] = []
        do {
            for (i, slide) in slides.enumerated() {
                if slide.imagePath.isEmpty {
                    stored.append(slide)  // text-only slide on a colour background
                    continue
                }
                let src = URL(fileURLWithPath: (slide.imagePath as NSString).expandingTildeInPath)
                let ext = src.pathExtension.isEmpty ? "img" : src.pathExtension
                let copy = tmp.appendingPathComponent("source-\(i + 1).\(ext)")
                guard fm.fileExists(atPath: src.path) else { throw StoreError.badInput("image not found: \(slide.imagePath)") }
                try fm.copyItem(at: src, to: copy)
                stored.append(Slide(imagePath: "source-\(i + 1).\(ext)", text: slide.text, style: slide.style, position: slide.position))
            }
            var draft = Draft(id: id, title: title, caption: caption, slides: stored, why: why)
            draft.accountID = accountID
            try renderAll(&draft, in: tmp)
            try write(draft, to: tmp)
            try fm.moveItem(at: tmp, to: folder(for: id))
            try upsertIndex(draft)
            return draft
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    public func get(_ id: String) throws -> Draft {
        let url = folder(for: id).appendingPathComponent("draft.json")
        guard let data = try? Data(contentsOf: url) else { throw StoreError.notFound(id) }
        return try Self.decoder.decode(Draft.self, from: data)
    }

    /// All drafts from the index, newest first.
    /// Moves the draft folder to the Trash (recoverable) and drops it from the index.
    public func delete(_ id: String) throws {
        let dir = folder(for: id)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.trashItem(at: dir, resultingItemURL: nil)
        }
        let db = try openIndex()
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM drafts WHERE id = ?", -1, &stmt, nil) == SQLITE_OK else { throw lastError(db) }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id, -1, Self.transient)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
    }

    public func list(status: DraftStatus? = nil) throws -> [Draft] {
        let db = try openIndex()
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = status == nil ? "SELECT id FROM drafts ORDER BY created DESC"
                                : "SELECT id FROM drafts WHERE status = ? ORDER BY created DESC"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError(db) }
        defer { sqlite3_finalize(stmt) }
        if let status { sqlite3_bind_text(stmt, 1, status.rawValue, -1, Self.transient) }
        var out: [Draft] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = String(cString: sqlite3_column_text(stmt, 0))
            if let d = try? get(id) { out.append(d) }
        }
        return out
    }

    public func setStatus(_ id: String, _ status: DraftStatus) throws {
        var draft = try get(id)
        draft.status = status
        let now = Date()
        draft.decided = status == .waiting ? nil : now
        switch status {
        case .waiting, .skipped:
            draft.approvedAt = nil
            draft.postedAt = nil
        case .approved:
            draft.approvedAt = draft.approvedAt ?? now
            draft.postedAt = nil
        case .posted:
            draft.approvedAt = draft.approvedAt ?? draft.decided
            draft.postedAt = now
        }
        try write(draft, to: folder(for: id))
        try upsertIndex(draft)
    }

    /// Writes draft.json and the index row without re-rendering (caption, platforms).
    public func save(_ draft: Draft) throws {
        try write(draft, to: folder(for: draft.id))
        try upsertIndex(draft)
    }

    /// Saves edited text/style/position/image and re-renders every slide.
    /// A slide whose imagePath is absolute gets its image copied into the draft folder first.
    @discardableResult
    public func update(_ draft: Draft) throws -> Draft {
        var d = draft
        let fm = FileManager.default
        let dir = folder(for: d.id)
        for i in d.slides.indices where d.slides[i].imagePath.hasPrefix("/") || d.slides[i].imagePath.hasPrefix("~") {
            let src = URL(fileURLWithPath: (d.slides[i].imagePath as NSString).expandingTildeInPath)
            guard fm.fileExists(atPath: src.path) else { throw StoreError.badInput("image not found: \(src.path)") }
            let ext = src.pathExtension.isEmpty ? "img" : src.pathExtension
            var name = "source-\(i + 1).\(ext)"
            var n = 2
            while fm.fileExists(atPath: dir.appendingPathComponent(name).path) { name = "source-\(i + 1)-\(n).\(ext)"; n += 1 }
            try fm.copyItem(at: src, to: dir.appendingPathComponent(name))
            d.slides[i].imagePath = name
        }
        try renderAll(&d, in: dir)
        try write(d, to: folder(for: d.id))
        try upsertIndex(d)
        return d
    }

    // MARK: Files

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    static func newID() -> String {
        String(UUID().uuidString.lowercased().prefix(8))
    }

    func write(_ draft: Draft, to folder: URL) throws {
        try Self.encoder.encode(draft).write(to: folder.appendingPathComponent("draft.json"), options: .atomic)
    }

    func renderAll(_ draft: inout Draft, in folder: URL) throws {
        for (i, slide) in draft.slides.enumerated() {
            let source = slide.imagePath.isEmpty ? "" : folder.appendingPathComponent(slide.imagePath).path
            guard let img = SlideRenderer.render(imagePath: source, text: slide.text, style: slide.style, position: slide.position, index: i, textScale: slide.textScale),
                  let png = SlideRenderer.pngData(img) else { throw StoreError.render("slide \(i + 1)") }
            try png.write(to: folder.appendingPathComponent("slide-\(i + 1).png"), options: .atomic)
        }
    }

    // MARK: SQLite

    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    func lastError(_ db: OpaquePointer?) -> StoreError {
        .sqlite(db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown")
    }

    func openIndex() throws -> OpaquePointer {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open_v2(indexURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let db else {
            let e = lastError(db)
            sqlite3_close(db)
            throw e
        }
        sqlite3_busy_timeout(db, 5000)
        let setup = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS drafts (
          id TEXT PRIMARY KEY, title TEXT NOT NULL, status TEXT NOT NULL, created REAL NOT NULL);
        """
        guard sqlite3_exec(db, setup, nil, nil, nil) == SQLITE_OK else {
            let e = lastError(db)
            sqlite3_close(db)
            throw e
        }
        return db
    }

    func upsertIndex(_ d: Draft) throws {
        let db = try openIndex()
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = "INSERT INTO drafts (id, title, status, created) VALUES (?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET title=excluded.title, status=excluded.status"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError(db) }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, d.id, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, d.title, -1, Self.transient)
        sqlite3_bind_text(stmt, 3, d.status.rawValue, -1, Self.transient)
        sqlite3_bind_double(stmt, 4, d.created.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
    }
}
