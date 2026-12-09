import Foundation

/// Publishes a slideshow as an Instagram carousel (or a single photo for one slide).
/// https://developers.facebook.com/docs/instagram-platform/content-publishing
///   POST /<IG_ID>/media           image_url [+ is_carousel_item=true]  -> item container
///   POST /<IG_ID>/media           media_type=CAROUSEL children=a,b,... caption -> carousel container
///   GET  /<CONTAINER_ID>?fields=status_code   (FINISHED when ready)
///   POST /<IG_ID>/media_publish   creation_id=<container>
/// Up to 20 items per carousel, JPEG only.
public struct InstagramPoster: PostingService {
    public let platform = PostPlatform.instagram
    let token: OAuthToken
    let transport: HTTPTransport
    let sleep: @Sendable (TimeInterval) async -> Void
    let pollEvery: TimeInterval
    let maxPolls: Int

    static let graph = "https://graph.instagram.com/v21.0"

    public init(token: OAuthToken, transport: HTTPTransport = URLSessionTransport(),
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
                pollEvery: TimeInterval = 5, maxPolls: Int = 36) {
        self.token = token; self.transport = transport; self.sleep = sleep; self.pollEvery = pollEvery; self.maxPolls = maxPolls
    }

    func call(_ path: String, method: String = "POST", _ params: [(String, String)]) async throws -> [String: Any] {
        // The token travels in the Authorization header, never in the address or body.
        let auth = ["Authorization": "Bearer \(token.accessToken)"]
        let req = method == "GET"
            ? try HTTP.request(Self.graph + path, query: params, headers: auth)
            : try HTTP.request(Self.graph + path, method: "POST", headers: auth.merging(["Content-Type": "application/x-www-form-urlencoded"]) { a, _ in a }, body: HTTP.form(params))
        let (data, status) = try await transport.send(req)
        let json = HTTP.json(data)
        guard (200..<300).contains(status), json["error"] == nil else {
            throw PostingError.api("Instagram said no: \(Self.message(json))")
        }
        return json
    }

    static func message(_ json: [String: Any]) -> String {
        if let m = json["error_message"] as? String { return m }
        if let e = json["error"] as? [String: Any], let m = e["message"] as? String { return m }
        return "no details"
    }

    func createContainer(_ params: [(String, String)]) async throws -> String {
        let json = try await call("/\(token.userID.isEmpty ? "me" : token.userID)/media", params)
        guard let id = json["id"] as? String else { throw PostingError.api("Instagram did not return a container id.") }
        return id
    }

    func waitUntilReady(_ id: String) async throws {
        for _ in 0..<maxPolls {
            let json = try await call("/\(id)", method: "GET", [("fields", "status_code")])
            switch json["status_code"] as? String {
            case "FINISHED", "PUBLISHED": return
            case "ERROR", "EXPIRED": throw PostingError.api("Instagram could not process the pictures (\(json["status_code"] as? String ?? "")).")
            default: await sleep(pollEvery)
            }
        }
        throw PostingError.api("Instagram is taking too long to process the pictures. Check your profile in a few minutes.")
    }

    public func post(title: String, caption: String, imageURLs: [URL], mode: PostMode) async throws -> PostOutcome {
        guard !imageURLs.isEmpty else { throw PostingError.api("Nothing to post: the draft has no slides.") }
        guard imageURLs.count <= 20 else { throw PostingError.api("Instagram takes at most 20 slides.") }
        let me = token.userID.isEmpty ? "me" : token.userID
        let container: String
        if imageURLs.count == 1 {
            container = try await createContainer([("image_url", imageURLs[0].absoluteString), ("caption", caption)])
        } else {
            var children: [String] = []
            for u in imageURLs { children.append(try await createContainer([("image_url", u.absoluteString), ("is_carousel_item", "true")])) }
            for c in children { try await waitUntilReady(c) }
            container = try await createContainer([("media_type", "CAROUSEL"), ("children", children.joined(separator: ",")), ("caption", caption)])
        }
        try await waitUntilReady(container)
        // Called once and never repeated. Only a clear 4xx answer says nothing was posted; a 5xx, a lost connection or an
        // unreadable answer may have posted it, so the user is told to look (pending), never "failed".
        let unsure = PostOutcome(platform: .instagram, id: "", note: "Sent to Instagram. Check Instagram before trying again.", pending: true)
        let req = try HTTP.request(Self.graph + "/\(me)/media_publish", method: "POST",
                                   headers: ["Authorization": "Bearer \(token.accessToken)", "Content-Type": "application/x-www-form-urlencoded"],
                                   body: HTTP.form([("creation_id", container)]))
        guard let (data, status) = try? await transport.send(req), status < 500 else { return unsure }
        let json = HTTP.json(data)
        if let e = json["error"] as? [String: Any] {
            // Only a clear refusal (4xx, not transient, not an internal-error code) means nothing was posted. An error that
            // comes with a 200 answer, or says it is transient (codes 1, 2, -2), may have posted it.
            let code = e["code"] as? Int ?? 0
            let transient = e["is_transient"] as? Bool ?? false
            if !(400..<500).contains(status) || transient || [1, 2, -2].contains(code) { return unsure }
            throw PostingError.api("Instagram said no: \(Self.message(json))")
        }
        if (400..<500).contains(status) { throw PostingError.api("Instagram said no: \(Self.message(json))") }
        guard let id = json["id"] as? String, !id.isEmpty else { return unsure }
        return PostOutcome(platform: .instagram, id: id, note: "Posted on Instagram.")
    }
}
