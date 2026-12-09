import Foundation

public enum PostPlatform: String, Codable, CaseIterable, Sendable {
    case instagram, tiktok

    public var label: String { self == .instagram ? "Instagram" : "TikTok" }

    /// Accepts "Instagram", "tiktok", " TikTok " and the like.
    public init?(name: String) {
        self.init(rawValue: name.trimmingCharacters(in: .whitespaces).lowercased())
    }
}

public enum PostingError: Error, CustomStringConvertible, Sendable {
    case notConnected(PostPlatform)
    case notReady(PostPlatform?)
    case api(String)

    public var description: String {
        switch self {
        case .notConnected(let p): "\(p.label) is not connected. Connect it in Settings › Accounts."
        case .notReady(let p): "Coming soon: connect will work once GrowMyFeed's \(p?.label ?? "TikTok and Instagram") app is approved. Until then, use Send to phone."
        case .api(let m): Redact.text(m)
        }
    }
}

/// TikTok only: send straight to the profile, or to the TikTok inbox as a draft to finish in the app.
public enum PostMode: String, Sendable { case direct, inboxDraft }

public struct PostOutcome: Equatable, Sendable {
    public var platform: PostPlatform
    public var id: String
    /// Short plain sentence for the user.
    public var note: String
    /// The platform took it but it is not live yet (TikTok inbox, still processing). The draft is not marked posted.
    public var pending: Bool
    /// Pending because the post waits in the platform's drafts (TikTok inbox), not because it is still processing.
    public var inbox: Bool
    public init(platform: PostPlatform, id: String, note: String, pending: Bool = false, inbox: Bool = false) {
        self.platform = platform; self.id = id; self.note = note; self.pending = pending; self.inbox = inbox
    }
}

public protocol PostingService: Sendable {
    var platform: PostPlatform { get }
    /// `imageURLs` are public JPEG URLs, in slide order.
    func post(title: String, caption: String, imageURLs: [URL], mode: PostMode) async throws -> PostOutcome
}

/// The network, so tests can answer without one.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}
    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

enum HTTP {
    static func escape(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func form(_ items: [(String, String)]) -> Data {
        Data(items.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&").utf8)
    }

    static func request(_ url: String, method: String = "GET", query: [(String, String)] = [],
                        headers: [String: String] = [:], body: Data? = nil) throws -> URLRequest {
        guard var comps = URLComponents(string: url) else { throw PostingError.api("Bad address: \(url)") }
        if !query.isEmpty { comps.percentEncodedQuery = query.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&") }
        guard let u = comps.url else { throw PostingError.api("Bad address: \(url)") }
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.timeoutInterval = 60
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = body
        return r
    }

    static func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
