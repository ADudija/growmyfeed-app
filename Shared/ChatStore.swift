import Foundation

struct RunLine: Identifiable, Equatable, Codable {
    let id: Int
    let text: String
}

struct PastTurn: Identifiable, Equatable, Codable {
    var id: Date { started }
    var prompt: String
    var log: [RunLine]
    var started: Date
    var ended: Date
    var ok: Bool
    var cancelled: Bool
    /// The last log line of a failed turn, so the reason survives in the transcript.
    var error: String?
}

/// One Magic conversation, saved as magic/<id>.json (same shape as the old single magic.json, plus a few fields).
struct SavedChat: Codable, Equatable {
    var id: String?
    /// Set when the user renames the chat; otherwise the title is the first message.
    var title: String?
    var created: Date?
    var updated: Date?
    var prompt: String
    var log: [RunLine]
    var started: Date?
    var ok: Bool?          // nil while running
    var cancelled: Bool
    var past: [PastTurn]?

    /// The first message the user sent.
    var firstMessage: String { past?.first?.prompt ?? prompt }

    var displayTitle: String {
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        let flat = firstMessage.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        if flat.isEmpty { return "New chat" }
        return flat.count > 60 ? String(flat.prefix(59)) + "…" : flat
    }

    /// The time ranges in which this chat's runs started drafts.
    var windows: [(from: Date, to: Date)] {
        var w = (past ?? []).map { ($0.started.addingTimeInterval(-1), $0.ended) }
        if let s = started { w.append((s.addingTimeInterval(-1), (updated ?? Date()).addingTimeInterval(5))) }
        return w
    }

    func draftCount(created dates: [Date]) -> Int {
        let w = windows
        return dates.filter { d in w.contains { d >= $0.from && d < $0.to } }.count
    }
}

struct ChatSummary: Identifiable, Equatable {
    let id: String
    let title: String
    let updated: Date
    let draftCount: Int
}

/// Magic conversations as files under <store root>/magic/. Nothing is lost when a new chat starts.
struct ChatStore {
    let root: URL

    var folder: URL { root.appendingPathComponent("magic", isDirectory: true) }
    func url(_ id: String) -> URL { folder.appendingPathComponent("\(id).json") }
    private var legacyURL: URL { root.appendingPathComponent("magic.json") }

    static func validID(_ id: String) -> Bool { UUID(uuidString: id) != nil }
    static func newID() -> String { UUID().uuidString.lowercased() }

    func load(_ id: String) -> SavedChat? {
        guard Self.validID(id), let data = try? Data(contentsOf: url(id)) else { return nil }
        return try? JSONDecoder().decode(SavedChat.self, from: data)
    }

    func save(_ chat: SavedChat, id: String) {
        guard Self.validID(id) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(chat) { try? data.write(to: url(id), options: .atomic) }
    }

    func delete(_ id: String) {
        guard Self.validID(id) else { return }
        try? FileManager.default.removeItem(at: url(id))
    }

    func rename(_ id: String, to title: String) {
        guard var c = load(id) else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        c.title = t.isEmpty ? nil : String(t.prefix(80))
        save(c, id: id)
    }

    /// Chat ids, newest activity first.
    func ids() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let found = files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }.filter(Self.validID)
        let dated = found.map { ($0, load($0)?.updated ?? .distantPast) }
        return dated.sorted { $0.1 > $1.1 }.map(\.0)
    }

    func summaries(draftDates: [Date]) -> [ChatSummary] {
        ids().compactMap { id in
            guard let c = load(id) else { return nil }
            return ChatSummary(id: id, title: c.displayTitle, updated: c.updated ?? c.started ?? .distantPast,
                               draftCount: c.draftCount(created: draftDates))
        }
    }

    /// Moves the old single magic.json into magic/<uuid>.json. Returns the new id, or nil when there was nothing to move.
    @discardableResult
    func migrateLegacy() -> String? {
        guard let data = try? Data(contentsOf: legacyURL), var c = try? JSONDecoder().decode(SavedChat.self, from: data) else { return nil }
        let id = Self.newID()
        c.id = id
        c.created = c.started ?? Date()
        c.updated = (try? legacyURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? c.started ?? Date()
        save(c, id: id)
        guard load(id) != nil else { return nil }
        try? FileManager.default.removeItem(at: legacyURL)
        return id
    }
}
