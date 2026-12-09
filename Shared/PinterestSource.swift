import Foundation
import CryptoKit
import ImageIO
import Vision

/// Finds pictures on Pinterest's public search (no login) and keeps them in a local cache,
/// so find_images can hand the agent ordinary file paths.
public struct PinterestSource: Sendable {
    public struct Pin: Equatable, Sendable {
        public var imageURL: URL
        public var pinURL: URL
        public var title: String
        public var width: Int
        public var height: Int
    }

    /// Where downloaded pictures live: <store>/Sources/pinterest.
    public let cache: URL
    var timeout: TimeInterval = 15

    public init(storeRoot: URL) {
        cache = storeRoot.appendingPathComponent("Sources/pinterest", isDirectory: true)
    }

    static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// Searches, downloads up to `limit` pictures (portrait first) and returns their local paths.
    public func find(_ query: String, limit: Int) throws -> [URL] {
        // Ask for photos, not other people's text slides; then drop any picture that already has words on it.
        let q = query.lowercased().contains("photo") ? query : query + " aesthetic photo"
        let pins = try search(q)
        var got: [(file: URL, ratio: Double)] = []
        var withText: [(file: URL, ratio: Double)] = []
        for pin in pins {
            if got.count >= limit { break }
            guard let file = try? download(pin) else { continue }
            if Self.hasText(file) { withText.append((file, ratio(pin))) } else { got.append((file, ratio(pin))) }
        }
        // Only fall back to text pictures when there is nothing clean at all.
        if got.isEmpty { got = Array(withText.prefix(limit)) }
        // Take the first N by Pinterest's relevance, then put the tall ones first.
        let out = got.enumerated().sorted { ($0.element.ratio, -$0.offset) > ($1.element.ratio, -$1.offset) }.map(\.element.file)
        if out.isEmpty { throw MCPToolError.bad("Pinterest returned no pictures that could be downloaded.") }
        return out
    }

    /// True when on-device text recognition finds real words on the picture (a slide, a quote, an infographic).
    /// Cached next to the file so each picture is read once.
    static func hasText(_ file: URL) -> Bool {
        let mark = file.appendingPathExtension("text")
        if let v = try? String(contentsOf: mark, encoding: .utf8) { return v == "1" }
        var found = false
        if let src = CGImageSourceCreateWithURL(file as CFURL, nil),
           let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                  kCGImageSourceThumbnailMaxPixelSize: 900] as CFDictionary) {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .fast
            req.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: img).perform([req])
            let letters = (req.results ?? []).compactMap { $0.topCandidates(1).first }
                .filter { $0.confidence > 0.4 }.map(\.string).joined().filter(\.isLetter).count
            found = letters >= 12
        }
        try? (found ? "1" : "0").write(to: mark, atomically: true, encoding: .utf8)
        return found
    }

    private func ratio(_ p: Pin) -> Double { p.width > 0 ? Double(p.height) / Double(p.width) : 1 }

    public func search(_ query: String) throws -> [Pin] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw MCPToolError.bad("topic is required") }
        let options: [String: Any] = ["options": ["query": q, "scope": "pins", "page_size": 25], "context": [:]]
        let data = String(decoding: try JSONSerialization.data(withJSONObject: options), as: UTF8.self)
        var c = URLComponents(string: "https://www.pinterest.com/resource/BaseSearchResource/get/")!
        c.queryItems = [URLQueryItem(name: "source_url", value: "/search/pins/?q=\(q)"), URLQueryItem(name: "data", value: data)]
        var req = URLRequest(url: c.url!, timeoutInterval: timeout)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("www/search/[scope].js", forHTTPHeaderField: "X-Pinterest-PWS-Handler")
        req.setValue(Self.agent, forHTTPHeaderField: "User-Agent")
        let body = try fetch(req)
        return try Self.parse(body)
    }

    /// Pulls picture pins out of a search response. Skips ads, videos and stories.
    static func parse(_ body: Data) throws -> [Pin] {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let resp = json["resource_response"] as? [String: Any],
              let data = resp["data"] as? [String: Any],
              let results = data["results"] as? [[String: Any]] else {
            throw MCPToolError.bad("Pinterest search changed or is blocked right now.")
        }
        return results.compactMap { r in
            guard (r["type"] as? String) == "pin", (r["is_promoted"] as? Bool) != true, r["videos"] as? [String: Any] == nil,
                  let images = r["images"] as? [String: Any],
                  let orig = (images["orig"] ?? images["736x"]) as? [String: Any],
                  let s = orig["url"] as? String, let url = URL(string: s),
                  let id = r["id"] as? String else { return nil }
            let title = (r["grid_title"] as? String) ?? (r["title"] as? String) ?? ""
            return Pin(imageURL: url, pinURL: URL(string: "https://www.pinterest.com/pin/\(id)/")!,
                       title: title, width: orig["width"] as? Int ?? 0, height: orig["height"] as? Int ?? 0)
        }
    }

    /// Downloads once; later calls reuse the cached file. A sidecar notes where it came from.
    func download(_ pin: Pin) throws -> URL {
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let name = SHA256.hash(data: Data(pin.imageURL.absoluteString.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let ext = ["jpg", "jpeg", "png", "webp"].contains(pin.imageURL.pathExtension.lowercased()) ? pin.imageURL.pathExtension.lowercased() : "jpg"
        let file = cache.appendingPathComponent("pin-\(name).\(ext)")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        var req = URLRequest(url: pin.imageURL, timeoutInterval: timeout)
        req.setValue(Self.agent, forHTTPHeaderField: "User-Agent")
        let data = try fetch(req)
        guard data.count > 2_000 else { throw MCPToolError.bad("empty image") }
        try data.write(to: file, options: .atomic)
        let note: [String: Any] = ["source": "pinterest", "pin": pin.pinURL.absoluteString, "title": pin.title, "image": pin.imageURL.absoluteString]
        try? JSONSerialization.data(withJSONObject: note, options: [.prettyPrinted])
            .write(to: file.appendingPathExtension("json"), options: .atomic)
        return file
    }

    /// A blocking fetch: the MCP tools run synchronously inside the gmf CLI.
    private func fetch(_ req: URLRequest) throws -> Data {
        let box = FetchBox()
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, error in
            box.set(data: data, status: (resp as? HTTPURLResponse)?.statusCode ?? 0, error: error)
            sem.signal()
        }.resume()
        guard sem.wait(timeout: .now() + timeout + 2) == .success else { throw MCPToolError.bad("Pinterest took too long to answer.") }
        let (data, status, error) = box.get()
        if let error { throw MCPToolError.bad("Couldn't reach Pinterest: \(error.localizedDescription)") }
        guard status == 200, let data else { throw MCPToolError.bad("Pinterest answered with status \(status).") }
        return data
    }
}

private final class FetchBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var status = 0
    private var error: Error?
    func set(data: Data?, status: Int, error: Error?) { lock.lock(); self.data = data; self.status = status; self.error = error; lock.unlock() }
    func get() -> (Data?, Int, Error?) { lock.lock(); defer { lock.unlock() }; return (data, status, error) }
}
