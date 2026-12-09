import Foundation

/// A TikTok photo post as the page describes it: the caption and the address of each slide's picture.
public struct TikTokPhotoPost: Equatable, Sendable {
    public var caption: String
    public var imageURLs: [String]
    public init(caption: String, imageURLs: [String]) { self.caption = caption; self.imageURLs = imageURLs }
}

public enum TikTokPostParser {
    /// The URL when it is a TikTok address (including the short vm. and vt. links) that is not just the home page.
    public static func postURL(_ s: String) -> URL? {
        guard let url = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https" || url.scheme == "http",
              let host = url.host?.lowercased(), host == "tiktok.com" || host.hasSuffix(".tiktok.com"),
              url.path.count > 1 else { return nil }
        return url
    }

    /// Finds the post that has pictures (imagePost) anywhere in the page data.
    public static func photoPost(fromJSON texts: [String]) -> TikTokPhotoPost? {
        var found: TikTokPhotoPost?
        func walk(_ v: Any) {
            guard found == nil else { return }
            if let d = v as? [String: Any] {
                if let p = post(from: d) { found = p; return }
                for x in d.values { walk(x) }
            } else if let a = v as? [Any] {
                for x in a { walk(x) }
            }
        }
        for t in texts {
            if let data = t.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) { walk(json) }
        }
        return found
    }

    static func post(from d: [String: Any]) -> TikTokPhotoPost? {
        guard let photo = d["imagePost"] as? [String: Any], let images = photo["images"] as? [[String: Any]], !images.isEmpty else { return nil }
        let urls = images.compactMap { ($0["imageURL"] as? [String: Any])?["urlList"] as? [String] }.compactMap(\.first)
        let caption = (d["desc"] as? String) ?? (photo["title"] as? String) ?? ""
        return TikTokPhotoPost(caption: caption, imageURLs: urls.isEmpty ? Array(repeating: "", count: images.count) : urls)
    }

    /// Turns what was read from a post into a blueprint: first slide is the hook, the last is the call to action, the rest are points.
    /// `slideTexts` is the text read from each picture; a slide with no readable text keeps a plain description of its role.
    public static func blueprint(from post: TikTokPhotoPost, slideTexts: [String], url: String, niche: String = "Imported") -> Blueprint {
        let n = max(post.imageURLs.count, 1)
        let slides: [BlueprintSlide] = (0..<n).map { i in
            let role: SlideRole = i == 0 ? .hook : (i == n - 1 && n >= 3 ? .cta : .point)
            let text = i < slideTexts.count ? slideTexts[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return BlueprintSlide(role: role, pattern: text.isEmpty ? "(no readable text on this slide)" : text)
        }
        let caption = post.caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = slides.first.map { $0.pattern.hasPrefix("(") ? "" : $0.pattern } ?? ""
        let title = String((first.isEmpty ? caption : first).prefix(60))
        let id = "imp-" + String(url.utf8.reduce(UInt32(5381)) { $0 &* 33 &+ UInt32($1) }, radix: 36)
        return Blueprint(id: id, niche: niche, title: title.isEmpty ? "Imported TikTok post" : title,
                         hook: first.isEmpty ? caption : first, style: "outline",
                         why: caption.isEmpty ? "Imported from a TikTok photo post (\(url))." : "Caption: \(caption) (imported from \(url))",
                         slides: slides)
    }
}
