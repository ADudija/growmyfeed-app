import SwiftUI
import ImageIO
import AppKit

/// Thumbnails from disk for the image picker and onboarding.
enum Thumbs {
    nonisolated(unsafe) private static let cache = NSCache<NSString, NSImage>()
    static let extensions: Set<String> = ["jpg", "jpeg", "png", "heic", "webp", "tif", "tiff"]

    static func image(_ url: URL, maxPixel: Int = 240) -> NSImage? {
        let key = "\(url.path)#\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: key)
        return img
    }

    /// Image files directly inside `folder` (then one level down), up to `limit`.
    static func files(in folder: URL, limit: Int) -> [URL] {
        guard let en = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [URL] = []
        for case let url as URL in en {
            if en.level > 2 { en.skipDescendants(); continue }
            if extensions.contains(url.pathExtension.lowercased()) {
                out.append(url)
                if out.count >= limit { break }
            }
        }
        return out
    }
}

struct ThumbView: View {
    let url: URL
    var maxPixel = 240
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) } else { Brand.surface2 }
        }
        .task(id: url) {
            let u = url, px = maxPixel
            image = await Task.detached { Thumbs.image(u, maxPixel: px) }.value
        }
    }
}

/// A slide drawn in SwiftUI (gradient plus text) for sample decks and previews that have no PNG yet.
struct SampleSlide: View {
    let colors: [Color]
    let text: String
    var radius: CGFloat = 8
    /// Index into the real showcase photos; the gradient only shows until they load (or with no internet).
    var photo: Int? = nil

    var body: some View {
        Color.clear
            .aspectRatio(9.0 / 16.0, contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    ZStack {
                        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                        if let url = Showcase.shared.photo(photo) {
                            ThumbView(url: url, maxPixel: 600)
                                .frame(width: geo.size.width, height: geo.size.height).clipped()
                                .overlay(LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.35)], startPoint: .top, endPoint: .bottom))
                                .transition(.opacity)
                        }
                        Text(text)
                            .font(.system(size: max(10, geo.size.width * 0.12), weight: .heavy, design: .rounded))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                            .padding(geo.size.width * 0.08)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius))
    }
}

enum SampleGradients {
    static let brown = [Brand.hex(0xE9C38E), Brand.hex(0x8B5A2B), Brand.hex(0x3E2614)]
    static let blue = [Brand.hex(0xBFDDF2), Brand.hex(0x3C6E98), Brand.hex(0x1B3550)]
    static let green = [Brand.hex(0xC6E8B3), Brand.hex(0x3F7F4B), Brand.hex(0x183A22)]
    static let coral = [Brand.hex(0xF3D2C4), Brand.hex(0xB0614A), Brand.hex(0x4D2418)]
    static let violet = [Brand.hex(0xD9CFF2), Brand.hex(0x6A57A8), Brand.hex(0x2C2350)]
}


/// Real pictures for onboarding visuals instead of colour placeholders: the user's own draft pictures
/// first, then matching photos from Pinterest (photos only, no text pictures). Loads once, in the background.
@MainActor
@Observable
final class Showcase {
    static let shared = Showcase()
    private(set) var photos: [URL] = []
    private var started = false

    func photo(_ i: Int?) -> URL? {
        guard let i, !photos.isEmpty else { return nil }
        return photos[i % photos.count]
    }

    func load(_ model: AppModel) {
        guard !started else { return }
        started = true
        var own: [URL] = []
        for d in model.drafts {
            for s in d.slides where !s.imagePath.isEmpty {
                let u = URL(fileURLWithPath: model.sourcePath(d, s))
                if FileManager.default.fileExists(atPath: u.path), !own.contains(u) { own.append(u) }
            }
        }
        if own.count >= 8 { withAnimation(.easeOut(duration: 0.4)) { photos = own }; return }
        let root = model.store.root
        let topic = model.brief.about.split(separator: " ").prefix(4).joined(separator: " ")
        Task {
            let found = await Task.detached(priority: .utility) { () -> [URL] in
                (try? PinterestSource(storeRoot: root).find(topic.isEmpty ? "loose leaf tea morning" : topic, limit: 12)) ?? []
            }.value
            withAnimation(.easeOut(duration: 0.4)) { photos = own + found }
        }
    }
}
