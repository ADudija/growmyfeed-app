import SwiftUI
import UniformTypeIdentifiers

/// Download one slide or the whole post as 1080x1920 PNGs. Renders from the slides given, so unsaved edits are included.
struct DownloadMenu: View {
    @Environment(AppModel.self) private var model
    let draft: Draft
    /// The slide shown in the editor; nil in the Library, which offers each slide in a submenu.
    var current: Int?

    var body: some View {
        Menu {
            if let current {
                Button("Download this slide") { saveOne(current) }
            } else if draft.slides.count > 1 {
                Menu("Download one slide") {
                    ForEach(draft.slides.indices, id: \.self) { i in Button("Slide \(i + 1)") { saveOne(i) } }
                }
            } else {
                Button("Download slide") { saveOne(0) }
            }
            Button("Download all (\(draft.slides.count))") { saveAll() }
        } label: {
            Image(systemName: "arrow.down.circle").font(.system(size: 14, weight: .medium))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Download as PNG, 1080 × 1920")
    }

    private func renderPNGs(_ indices: [Int]) async -> [Data] {
        let jobs = indices.filter { draft.slides.indices.contains($0) }.map { ($0, draft.slides[$0], model.sourcePath(draft, draft.slides[$0])) }
        return await Task.detached(priority: .userInitiated) {
            jobs.compactMap { i, s, path in
                SlideRenderer.render(imagePath: path, text: s.text, style: s.style, position: s.position, index: i, textScale: CGFloat(s.textScale))
                    .flatMap(SlideRenderer.pngData)
            }
        }.value
    }

    private func panel() -> NSSavePanel {
        let p = NSSavePanel()
        p.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        p.canCreateDirectories = true
        return p
    }

    private func saveOne(_ i: Int) {
        let p = panel()
        p.allowedContentTypes = [.png]
        p.nameFieldStringValue = SlideExport.singleName(title: draft.title, index: i)
        guard p.runModal() == .OK, let url = p.url else { return }
        Task {
            guard let data = await renderPNGs([i]).first else { model.errorMessage = "Couldn't make that picture."; return }
            do { try data.write(to: url, options: .atomic) } catch { model.errorMessage = "Couldn't save: \(error.localizedDescription)" }
        }
    }

    /// The name typed in the panel becomes a folder holding 01.png, 02.png...
    private func saveAll() {
        let p = panel()
        p.message = "Choose where to save the folder of pictures."
        p.nameFieldStringValue = SlideExport.cleanTitle(draft.title)
        guard p.runModal() == .OK, let url = p.url else { return }
        Task {
            let pngs = await renderPNGs(Array(draft.slides.indices))
            guard pngs.count == draft.slides.count else { model.errorMessage = "Couldn't make every picture."; return }
            do { try SlideExport.write(pngs, to: url); NSWorkspace.shared.activateFileViewerSelecting([url]) }
            catch { model.errorMessage = "Couldn't save: \(error.localizedDescription)" }
        }
    }
}
