import Foundation

/// Reads Instagram carousel posts out of the JSON the website loads (hashtag, explore and search pages).
public enum InstagramTrendParser {
    /// Finds every carousel-shaped object (shortcode, slides, likes) anywhere in the JSON, so a small change in the page's layout does not break it.
    public static func items(fromJSON texts: [String]) -> [TrendItem] {
        var best: [String: TrendItem] = [:]
        func walk(_ v: Any) {
            if let d = v as? [String: Any] {
                if let item = item(from: d), item.engagement >= (best[item.url]?.engagement ?? -1) { best[item.url] = item }
                for x in d.values { walk(x) }
            } else if let a = v as? [Any] {
                for x in a { walk(x) }
            }
        }
        for t in texts {
            if let data = t.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) { walk(json) }
        }
        return best.values.sorted { $0.engagement > $1.engagement }
    }

    static func item(from d: [String: Any]) -> TrendItem? {
        guard let code = d["code"] as? String, !code.isEmpty,
              let slides = d["carousel_media"] as? [Any], !slides.isEmpty,
              let likes = TikTokTrendParser.number(d["like_count"]) else { return nil }
        let caption = ((d["caption"] as? [String: Any])?["text"] as? String) ?? ""
        let hook = caption.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let candidates = ((d["image_versions2"] as? [String: Any])?["candidates"] as? [[String: Any]])
            ?? (((slides.first as? [String: Any])?["image_versions2"] as? [String: Any])?["candidates"] as? [[String: Any]])
        return TrendItem(platform: "instagram", url: "https://www.instagram.com/p/\(code)/", hook: hook,
                         slides: slides.count, views: nil, likes: likes, thumbnail: candidates?.first?["url"] as? String)
    }
}
