import SwiftUI

/// The menu bar icon: the mark as a template image plus the waiting count.
struct MenuBarLabel: View {
    let count: Int
    /// "7/10" while a batch is being made.
    var progress: String?

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: Self.mark)
            if let progress { Text(progress).monospacedDigit() } else if count > 0 { Text("\(count)") }
        }
    }

    @MainActor static let mark: NSImage = {
        let view = ZStack {
            MarkShape(part: .slide1).fill(.black.opacity(0.5))
            MarkShape(part: .slide2).fill(.black.opacity(0.75))
            MarkShape(part: .leaf).fill(.black)
        }
        .frame(width: 16, height: 16)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let img = renderer.nsImage ?? NSImage(size: NSSize(width: 16, height: 16))
        img.isTemplate = true
        return img
    }()
}

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    private var running: Bool { if case .running = model.runState { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack {
                Text(model.waiting.isEmpty ? "Nothing to swipe" : "\(model.waiting.count) post\(model.waiting.count == 1 ? "" : "s") to swipe")
                    .font(.gmfHeadline)
                Spacer()
                if let a = model.activeAgent { Pill(text: a.name, tone: .ok) }
            }
            if let d = model.queue.first {
                SlideGrid(draft: d, columns: min(4, d.slides.count), spacing: 4)
                Text(d.title).font(.gmfCallout).lineLimit(2)
                HStack(spacing: Space.s) {
                    Button { model.skip(d) } label: { Text("✕ Skip").frame(maxWidth: .infinity) }.buttonStyle(.gmf(.secondary))
                    Button { model.approve(d) } label: { Text("✓ Keep").frame(maxWidth: .infinity) }.buttonStyle(.gmf(.primary))
                }
            }
            if let u = model.undo {
                HStack {
                    Text(u.message).font(.gmfCallout).lineLimit(1)
                    Spacer()
                    Button("Undo") { model.undoLast() }.buttonStyle(.gmf(.secondary))
                }
            }
            Divider().overlay(Brand.line)
            VStack(alignment: .leading, spacing: Space.xs) {
                menuRow(model.batchProgress ?? (running ? "Making posts…" : "Make 3 posts now")) { model.makeDraftsNow(); open() }
                    .disabled(running || !model.canRunAgent)
                if model.batchRunning { menuRow("Cancel the rest") { model.cancelRun() } }
                if !model.canRunAgent {
                    Text("Pick an agent in Settings › Agent to make posts.")
                        .font(.gmfCaption).foregroundStyle(Brand.muted).padding(.horizontal, Space.s)
                }
                menuRow("Open GrowMyFeed") { open() }
                menuRow("Send feedback…") { model.openFeedback(); open() }
                menuRow("Quit", muted: true) { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(Space.m)
        .frame(width: 320)
        .background(Brand.win)
    }

    private func open() {
        openWindow(id: "main")
        NSApp.activate()
    }

    private func menuRow(_ title: String, muted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.gmfCallout).foregroundStyle(muted ? Brand.muted : Brand.text)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.s).frame(height: Metric.regular).hoverFill(radius: 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
