import Foundation
import CryptoKit

/// Remakes a picture as a new, original image with the user's own OpenAI key (they pay, not us).
/// Used for Pinterest pictures so what gets posted is not someone else's photo.
public struct ImageRedraw: Sendable {
    public let storeRoot: URL
    public let key: String
    var timeout: TimeInterval = 120
    static let model = "gpt-image-1"

    public var cache: URL { storeRoot.appendingPathComponent("Sources/redrawn", isDirectory: true) }

    /// The user's key: OPENAI_API_KEY, else secrets.json the app writes (owner-only file).
    public static func apiKey(storeRoot: URL) -> String? {
        if let k = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !k.isEmpty { return k }
        guard let data = try? Data(contentsOf: storeRoot.appendingPathComponent("secrets.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let k = json["openaiKey"] as? String, !k.isEmpty else { return nil }
        return k
    }

    public static func saveKey(_ key: String?, storeRoot: URL) throws {
        let url = storeRoot.appendingPathComponent("secrets.json")
        guard let key, !key.isEmpty else { try? FileManager.default.removeItem(at: url); return }
        try FileManager.default.createDirectory(at: storeRoot, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["openaiKey": key]).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public init(storeRoot: URL, key: String) { self.storeRoot = storeRoot; self.key = key }

    static func prompt(_ hint: String) -> String {
        """
        Create a new, original vertical photo inspired by the mood, subject and colours of this reference. \
        Change the composition, objects and details so it is clearly a different picture, not a copy. \
        No text, no logos, no watermarks, no people's faces from the reference. Natural light, realistic photo, \
        calm empty space in the middle third for a caption.\(hint.isEmpty ? "" : " Topic: \(hint).")
        """
    }

    /// Redraws once per source picture; later calls reuse the result.
    public func redraw(_ source: URL, hint: String = "") throws -> URL {
        let src = try Data(contentsOf: source)
        let name = SHA256.hash(data: src).prefix(8).map { String(format: "%02x", $0) }.joined()
        let out = cache.appendingPathComponent("redraw-\(name).png")
        if FileManager.default.fileExists(atPath: out.path) { return out }

        let boundary = "gmf-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", Self.model)
        field("prompt", Self.prompt(hint))
        field("size", "1024x1536")
        field("quality", "medium")
        let ext = source.pathExtension.lowercased()
        let mime = ext == "png" ? "image/png" : ext == "webp" ? "image/webp" : "image/jpeg"
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"ref.\(ext.isEmpty ? "jpg" : ext)\"\r\nContent-Type: \(mime)\r\n\r\n".utf8))
        body.append(src)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/images/edits")!, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, status) = try BlockingFetch.run(req, timeout: timeout)
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard status == 200 else {
            let msg = ((json?["error"] as? [String: Any])?["message"] as? String) ?? "status \(status)"
            throw MCPToolError.bad(status == 401 ? "The OpenAI key was refused. Check it in GrowMyFeed Settings › Images." : "Redraw failed: \(msg)")
        }
        guard let items = json?["data"] as? [[String: Any]], let b64 = items.first?["b64_json"] as? String,
              let png = Data(base64Encoded: b64) else { throw MCPToolError.bad("Redraw returned no image.") }
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try png.write(to: out, options: .atomic)
        return out
    }
}

/// A synchronous URL fetch for the MCP tools, which run synchronously in the gmf CLI.
enum BlockingFetch {
    static func run(_ req: URLRequest, timeout: TimeInterval) throws -> (Data, Int) {
        final class Box: @unchecked Sendable { var data: Data?; var status = 0; var error: Error? }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { d, r, e in
            box.data = d; box.status = (r as? HTTPURLResponse)?.statusCode ?? 0; box.error = e
            sem.signal()
        }.resume()
        guard sem.wait(timeout: .now() + timeout + 5) == .success else { throw MCPToolError.bad("The request took too long.") }
        if let e = box.error { throw MCPToolError.bad("Network error: \(e.localizedDescription)") }
        return (box.data ?? Data(), box.status)
    }
}
