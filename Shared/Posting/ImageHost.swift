import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Instagram and TikTok fetch pictures from a public address. An ImageHost puts a file there.
public protocol ImageHost: Sendable {
    /// Uploads and returns the public address.
    func upload(_ data: Data, key: String, contentType: String) async throws -> URL
}

/// GrowMyFeed's own server keeps pictures for a day: one PUT per file, the answer is the public address.
public struct WorkerImageHost: ImageHost {
    let server: ServerConfig
    let transport: HTTPTransport

    public init(server: ServerConfig, transport: HTTPTransport = URLSessionTransport()) {
        self.server = server; self.transport = transport
    }

    public func upload(_ data: Data, key: String, contentType: String) async throws -> URL {
        let name = UUID().uuidString.lowercased() + ".jpg"
        let (body, status) = try await transport.send(HTTP.request(server.url("/upload/\(name)"), method: "PUT",
                                                                    headers: ["Content-Type": "image/jpeg"].merging(server.licenseHeaders) { a, _ in a }, body: data))
        guard (200..<300).contains(status) else {
            if status == 402, let m = HTTP.json(body)["error"] as? String { throw PostingError.api(m) }
            if status == 429 { throw PostingError.api("Too many pictures were uploaded in the last hour. Try again later.") }
            throw PostingError.api("The picture upload was refused (\(status)). \(String(decoding: body.prefix(200), as: UTF8.self))")
        }
        guard let u = (HTTP.json(body)["url"] as? String).flatMap(URL.init(string:)), u.scheme == "https" else {
            throw PostingError.api("The picture upload did not return an address.")
        }
        return u
    }
}

enum JPEG {
    /// Instagram and TikTok take JPEG; slides are PNG.
    static func data(fromImageAt url: URL, quality: Double = 0.9) throws -> Data {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw PostingError.api("A slide picture could not be opened: \(url.lastPathComponent)")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PostingError.api("Could not prepare the picture for upload.")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw PostingError.api("Could not prepare the picture for upload.") }
        return out as Data
    }
}
