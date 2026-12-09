import Foundation
import Vision

/// Reads the text printed on slide pictures, so a TikTok photo post can become a blueprint.
enum SlideReader {
    /// One string per picture, top to bottom; empty when a picture cannot be downloaded or has no text.
    static func texts(_ urls: [String]) async -> [String] {
        var out: [String] = []
        for u in urls { out.append(await text(u)) }
        return out
    }

    static func text(_ urlString: String) async -> String {
        guard let url = URL(string: urlString), url.scheme == "https",
              let (data, _) = try? await URLSession.shared.data(from: url) else { return "" }
        return await Task.detached(priority: .utility) { read(data) }.value
    }

    static func read(_ data: Data) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        guard (try? VNImageRequestHandler(data: data).perform([request])) != nil else { return "" }
        let lines = (request.results ?? []).sorted { $0.boundingBox.minY > $1.boundingBox.minY }
        return lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }
}
