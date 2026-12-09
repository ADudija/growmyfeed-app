import Foundation
import CryptoKit

/// One public post that is doing well for a topic.
public struct TrendItem: Codable, Equatable, Sendable, Identifiable {
    public var platform: String
    public var url: String
    public var hook: String
    public var slides: Int?
    public var views: Int?
    public var likes: Int?
    public var thumbnail: String?
    public var id: String { url }

    /// Ranking number: views when the platform shows them, else likes.
    public var engagement: Int { views ?? likes ?? 0 }
}

/// Which country the results come from. Platforms answer by the internet location of this Mac.
public struct RegionCheck: Codable, Equatable, Sendable {
    public var country: String?
    public var isUS: Bool { country?.uppercased() == "US" }
    public init(country: String?) { self.country = country?.uppercased() }
    public var note: String {
        guard let c = country else { return "Region unknown." }
        return isUS ? "Results come from the US." : "Results come from \(c), not the US. Turn on a US VPN to see US trends."
    }
}

public struct TrendResult: Codable, Equatable, Sendable {
    public var items: [TrendItem]
    public var region: RegionCheck
    /// Plain notes for the user or agent: what was unreachable and why.
    public var notes: [String]
    public var fetchedAt: Date
}

/// Finds what performs for a topic on public pages, with no login. Pinterest works; TikTok search needs a
/// signed request that a plain client cannot make, so it fails soft with a message.
public struct TrendSource: Sendable {
    public let cache: URL
    public static let maxAge: TimeInterval = 6 * 3600
    var timeout: TimeInterval = 15

    public init(storeRoot: URL) {
        cache = storeRoot.appendingPathComponent("Sources/trends", isDirectory: true)
    }

    public static let platforms = ["pinterest", "tiktok", "instagram"]

    /// Ranked by engagement, cached for 6 hours. `platform` nil means all.
    public func find(_ topic: String, platform: String? = nil, limit: Int = 10, now: Date = Date()) throws -> TrendResult {
        let q = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw MCPToolError.bad("topic is required") }
        let wanted = platform.map { [$0.lowercased()] } ?? Self.platforms
        guard wanted.allSatisfy(Self.platforms.contains) else { throw MCPToolError.bad("platform must be one of: \(Self.platforms.joined(separator: ", "))") }
        var items: [TrendItem] = []
        var notes: [String] = []
        var country: String?
        for p in wanted {
            let r = (p != "pinterest" ? nil : cached(q, p, now: now)) ?? fresh(q, p, now: now)
            items += r.items
            notes += r.notes
            country = country ?? r.region.country
        }
        items.sort { $0.engagement > $1.engagement }
        return TrendResult(items: Array(items.prefix(max(1, limit))), region: RegionCheck(country: country), notes: notes, fetchedAt: now)
    }

    private func fresh(_ q: String, _ platform: String, now: Date) -> TrendResult {
        var result = TrendResult(items: [], region: RegionCheck(country: nil), notes: [], fetchedAt: now)
        guard platform == "pinterest" else { return platform == "tiktok" ? tiktok(q, now: now) : instagram(q, now: now) }
        do {
            let parsed = try Self.parsePinterest(try fetch(Self.pinterestRequest(q, timeout: timeout)))
            result.items = parsed.items
            result.region = RegionCheck(country: parsed.country)
        } catch {
            result.notes.append("Pinterest trends are not available right now: \(error)")
            return result // a failure is not cached
        }
        if result.items.isEmpty { result.notes.append("Pinterest found nothing for \"\(q)\".") }
        store(result, q, platform)
        return result
    }

    /// TikTok is read by the GrowMyFeed app through its signed-in research browser and saved here; this only reads the saved copy.
    private func tiktok(_ q: String, now: Date) -> TrendResult {
        var result = TrendResult(items: [], region: RegionCheck(country: nil), notes: [], fetchedAt: now)
        guard let saved = stored(q, "tiktok") else {
            result.notes.append("No TikTok data yet. In GrowMyFeed, connect TikTok (Settings › Accounts) and keep the app open: it reads trends in the background.")
            return result
        }
        result = saved
        let age = now.timeIntervalSince(saved.fetchedAt)
        if age >= Self.maxAge {
            result.notes.append("TikTok results are \(Int(age / 3600)) hours old. Open GrowMyFeed (signed in to TikTok) to refresh them.")
        }
        return result
    }

    /// Instagram is read the same way as TikTok. Nothing saved is not an error: it is only read when signed in.
    private func instagram(_ q: String, now: Date) -> TrendResult {
        guard var saved = stored(q, "instagram") else {
            return TrendResult(items: [], region: RegionCheck(country: nil), notes: [], fetchedAt: now)
        }
        let age = now.timeIntervalSince(saved.fetchedAt)
        if age >= Self.maxAge { saved.notes.append("Instagram results are \(Int(age / 3600)) hours old. Open GrowMyFeed (signed in to Instagram) to refresh them.") }
        return saved
    }

    func stored(_ q: String, _ platform: String) -> TrendResult? {
        guard let data = try? Data(contentsOf: file(q, platform)) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(TrendResult.self, from: data)
    }

    // MARK: cache

    func file(_ q: String, _ platform: String) -> URL {
        let h = SHA256.hash(data: Data(q.lowercased().utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return cache.appendingPathComponent("\(platform)-\(h).json")
    }

    func cached(_ q: String, _ platform: String, now: Date) -> TrendResult? {
        guard let data = try? Data(contentsOf: file(q, platform)) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let r = try? d.decode(TrendResult.self, from: data), now.timeIntervalSince(r.fetchedAt) < Self.maxAge else { return nil }
        return r
    }

    func store(_ r: TrendResult, _ q: String, _ platform: String) {
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        if let data = try? e.encode(r) { try? data.write(to: file(q, platform), options: .atomic) }
    }

    // MARK: Pinterest

    static func pinterestRequest(_ q: String, timeout: TimeInterval) -> URLRequest {
        let options: [String: Any] = ["options": ["query": q, "scope": "pins", "page_size": 50], "context": [:]]
        let data = String(decoding: (try? JSONSerialization.data(withJSONObject: options)) ?? Data(), as: UTF8.self)
        var c = URLComponents(string: "https://www.pinterest.com/resource/BaseSearchResource/get/")!
        c.queryItems = [URLQueryItem(name: "source_url", value: "/search/pins/?q=\(q)"), URLQueryItem(name: "data", value: data)]
        var req = URLRequest(url: c.url!, timeoutInterval: timeout)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("www/search/[scope].js", forHTTPHeaderField: "X-Pinterest-PWS-Handler")
        req.setValue(PinterestSource.agent, forHTTPHeaderField: "User-Agent")
        return req
    }

    /// Pins with their like count (the sum of reactions), plus the country Pinterest saw the request come from.
    static func parsePinterest(_ body: Data) throws -> (items: [TrendItem], country: String?) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let resp = json["resource_response"] as? [String: Any],
              let data = resp["data"] as? [String: Any],
              let results = data["results"] as? [[String: Any]] else {
            throw MCPToolError.bad("Pinterest search changed or is blocked right now.")
        }
        let ctx = json["client_context"] as? [String: Any]
        let country = (ctx?["country_from_ip"] as? String) ?? (ctx?["country"] as? String)
        let items: [TrendItem] = results.compactMap { r in
            guard (r["type"] as? String) == "pin", (r["is_promoted"] as? Bool) != true, let id = r["id"] as? String,
                  let images = r["images"] as? [String: Any] else { return nil }
            let img = (images["474x"] ?? images["236x"] ?? images["orig"]) as? [String: Any]
            let hook = [r["grid_title"], r["title"], r["seo_alt_text"], r["description"]]
                .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
            let likes = (r["reaction_counts"] as? [String: Any])?.values.compactMap { $0 as? Int }.reduce(0, +)
            let carousel = (r["carousel_data"] as? [String: Any])?["carousel_slots"] as? [Any]
            return TrendItem(platform: "pinterest", url: "https://www.pinterest.com/pin/\(id)/", hook: hook,
                             slides: carousel?.count, views: nil, likes: likes, thumbnail: img?["url"] as? String)
        }
        return (items, country)
    }

    // MARK: network

    private func fetch(_ req: URLRequest) throws -> Data {
        let box = TrendFetchBox()
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, error in
            box.set(data: data, status: (resp as? HTTPURLResponse)?.statusCode ?? 0, error: error)
            sem.signal()
        }.resume()
        guard sem.wait(timeout: .now() + timeout + 2) == .success else { throw MCPToolError.bad("it took too long to answer.") }
        let (data, status, error) = box.get()
        if let error { throw MCPToolError.bad("couldn't connect (\(error.localizedDescription)).") }
        guard status == 200, let data else { throw MCPToolError.bad("it answered with status \(status).") }
        return data
    }
}

private final class TrendFetchBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var status = 0
    private var error: Error?
    func set(data: Data?, status: Int, error: Error?) { lock.lock(); self.data = data; self.status = status; self.error = error; lock.unlock() }
    func get() -> (Data?, Int, Error?) { lock.lock(); defer { lock.unlock() }; return (data, status, error) }
}

extension TrendResult {
    /// Compact ranked list for the agent.
    public var agentText: String {
        var out = [region.note]
        if items.isEmpty { out.append("No trending posts found.") }
        for (i, t) in items.enumerated() {
            var nums: [String] = []
            if let v = t.views { nums.append("\(v) views") }
            if let l = t.likes { nums.append("\(l) likes") }
            if let s = t.slides { nums.append("\(s) slides") }
            let hook = MCPTools.oneLine(t.hook.isEmpty ? "(no caption)" : t.hook, max: 120)
            out.append("\(i + 1). [\(t.platform)] \(hook) | \(nums.joined(separator: ", ")) | \(t.url)")
        }
        out += notes
        if !items.isEmpty {
            out.append("made_like: pick one or two of these and keep what makes them work (hook shape, slide count, tone), but write new words and use your own pictures. Do not copy captions. Put the url of the trend the draft follows in why.")
        }
        return out.joined(separator: "\n")
    }
}
