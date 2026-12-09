import Foundation

/// What the agent reads before every draft. Lives at `<store root>/brief.json`.
public struct FeedBrief: Codable, Equatable, Sendable {
    public var about: String
    public var voice: [String]
    public var platforms: [String]
    public var language: String

    public init(about: String = "", voice: [String] = [], platforms: [String] = ["Instagram", "TikTok"], language: String = "English") {
        self.about = about
        self.voice = voice
        self.platforms = platforms
        self.language = language
    }

    public static func url(in root: URL) -> URL { root.appendingPathComponent("brief.json") }

    public static func load(from root: URL) -> FeedBrief? {
        guard let data = try? Data(contentsOf: url(in: root)) else { return nil }
        return try? JSONDecoder().decode(FeedBrief.self, from: data)
    }

    public func save(to root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: Self.url(in: root), options: .atomic)
    }

    /// Plain text for an agent prompt.
    public var promptText: String {
        var lines = ["About the feed: \(about.isEmpty ? "(not written yet)" : about)"]
        if !voice.isEmpty { lines.append("Voice: \(voice.joined(separator: ", "))") }
        if !platforms.isEmpty { lines.append("Posts on: \(platforms.joined(separator: ", "))") }
        lines.append("Language: \(language)")
        return lines.joined(separator: "\n")
    }
}
