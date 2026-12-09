import Foundation

/// Names and writes the PNGs a user downloads from a post: 1080x1920, one file per slide.
public enum SlideExport {
    /// Slide files inside a downloaded folder: 01.png, 02.png, ...
    public static func fileName(index: Int) -> String { String(format: "%02d.png", index + 1) }

    /// A post title that is safe as a file or folder name.
    public static func cleanTitle(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let cleaned = title.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "post" : String(cleaned.prefix(80))
    }

    /// Default name in the save panel for one slide, e.g. "Five tea tricks 02.png".
    public static func singleName(title: String, index: Int) -> String {
        "\(cleanTitle(title)) \(fileName(index: index))"
    }

    /// Writes 01.png... into `folder` (created if needed) and returns the files.
    @discardableResult
    public static func write(_ pngs: [Data], to folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try pngs.enumerated().map { i, data in
            let url = folder.appendingPathComponent(fileName(index: i))
            try data.write(to: url, options: .atomic)
            return url
        }
    }
}
