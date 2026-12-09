import Foundation

public enum SlideRole: String, Codable, Sendable, CaseIterable {
    case hook, point, proof, cta
}

public struct BlueprintSlide: Codable, Equatable, Sendable {
    public var role: SlideRole
    /// What the slide says, with [brackets] where the user's own topic goes.
    public var pattern: String

    public init(role: SlideRole, pattern: String) { self.role = role; self.pattern = pattern }

    /// Stored as a two-item list, ["hook", "text"], to keep the bundled list short.
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        let raw = try c.decode(String.self)
        guard let r = SlideRole(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "unknown slide role \(raw)")
        }
        role = r
        pattern = try c.decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(role.rawValue)
        try c.encode(pattern)
    }
}

/// A proven slideshow format the user or the agent can remake for their own feed.
public struct Blueprint: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var niche: String
    public var title: String
    /// The shape of the first slide, e.g. "[Number] [things] you are doing wrong".
    public var hook: String
    /// outline, shadow or box: how the text sits on the picture.
    public var style: String
    public var why: String
    public var slides: [BlueprintSlide]

    public var slideCount: Int { slides.count }

    public init(id: String, niche: String, title: String, hook: String, style: String = "outline", why: String, slides: [BlueprintSlide]) {
        self.id = id; self.niche = niche; self.title = title; self.hook = hook; self.style = style; self.why = why; self.slides = slides
    }

    /// The text for the agent: the whole format, so it can remake it in the user's own words and pictures.
    public var prompt: String {
        var lines = ["Make a slideshow for my feed using this proven format, \"\(title)\" (\(niche)). Keep the structure, write new words about my own business and voice, find fitting pictures, and say in why that it follows this format."]
        lines.append("Hook shape: \(hook)")
        lines.append("Text style: \(style)")
        lines.append("Why it works: \(why)")
        lines.append("Slides (\(slideCount)):")
        for (i, s) in slides.enumerated() { lines.append("\(i + 1). \(s.role.rawValue): \(s.pattern)") }
        return lines.joined(separator: "\n")
    }

    /// Plain text for MCP: everything about the blueprint.
    public var detail: String {
        var lines = ["id: \(id)", "niche: \(niche)", "title: \(title)", "hook: \(hook)", "slides: \(slideCount)", "style: \(style)", "why it works: \(why)"]
        for (i, s) in slides.enumerated() { lines.append("slide \(i + 1) (\(s.role.rawValue)): \(s.pattern)") }
        return lines.joined(separator: "\n")
    }
}

/// The starter blueprints that ship with the app, plus the ones the user imported (saved beside the drafts).
public struct BlueprintLibrary: Sendable {
    let root: URL?

    public init(storeRoot: URL? = nil) { root = storeRoot }

    static let savedName = "blueprints.json"

    public static func starters() -> [Blueprint] {
        (try? JSONDecoder().decode([Blueprint].self, from: Data(BlueprintData.json.utf8))) ?? []
    }

    public func saved() -> [Blueprint] {
        guard let root, let data = try? Data(contentsOf: root.appendingPathComponent(Self.savedName)) else { return [] }
        return (try? JSONDecoder().decode([Blueprint].self, from: data)) ?? []
    }

    public func all() -> [Blueprint] { saved() + Self.starters() }

    public var niches: [String] {
        var seen = Set<String>(), out: [String] = []
        for b in all() where seen.insert(b.niche).inserted { out.append(b.niche) }
        return out
    }

    /// Case-insensitive niche match; nil or empty means all.
    public func list(niche: String?) -> [Blueprint] {
        let n = niche?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return n.isEmpty ? all() : all().filter { $0.niche.lowercased() == n }
    }

    public func get(_ id: String) -> Blueprint? { all().first { $0.id == id } }

    public func save(_ b: Blueprint) throws {
        guard let root else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var list = saved().filter { $0.id != b.id }
        list.insert(b, at: 0)
        try JSONEncoder().encode(list).write(to: root.appendingPathComponent(Self.savedName), options: .atomic)
    }
}
