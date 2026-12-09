import Foundation

/// Reads TikTok posts out of the JSON the website loads (search and tag pages, or the embedded page data).
public enum TikTokTrendParser {
    /// Finds every post-shaped object (id, author, stats) anywhere in the JSON, so a small change in the page's layout does not break it.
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

    static func number(_ v: Any?) -> Int? {
        if let n = v as? Int { return n }
        if let s = v as? String { return Int(s) }
        return (v as? Double).map(Int.init)
    }

    static func item(from d: [String: Any]) -> TrendItem? {
        guard let id = (d["id"] as? String) ?? (d["id"] as? Int).map(String.init), !id.isEmpty,
              let stats = (d["stats"] ?? d["statsV2"]) as? [String: Any], let author = d["author"] else { return nil }
        let handle = (author as? [String: Any])?["uniqueId"] as? String ?? (author as? String) ?? ""
        guard !handle.isEmpty else { return nil }
        let views = number(stats["playCount"])
        let likes = number(stats["diggCount"])
        guard views != nil || likes != nil else { return nil }
        let photo = d["imagePost"] as? [String: Any]
        let images = photo?["images"] as? [Any]
        var thumb = (d["video"] as? [String: Any])?["cover"] as? String
        if thumb == nil || thumb?.isEmpty == true {
            let cover = (photo?["cover"] as? [String: Any])?["imageURL"] as? [String: Any]
            thumb = (cover?["urlList"] as? [String])?.first
        }
        return TrendItem(platform: "tiktok", url: "https://www.tiktok.com/@\(handle)/\(photo != nil ? "photo" : "video")/\(id)",
                         hook: ((d["desc"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                         slides: images?.count, views: views, likes: likes, thumbnail: thumb)
    }
}
