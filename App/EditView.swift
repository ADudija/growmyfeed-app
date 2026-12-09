import SwiftUI

private struct RenderBox: @unchecked Sendable { let image: CGImage? }

/// Keyed by the draft id, so opening another draft starts a fresh editor.
struct EditView: View {
    @Environment(AppModel.self) private var model

    var body: some View { Editor(draftID: model.editDraftID, startSlide: model.editSlide, onClose: nil).id(model.editDraftID ?? "") }
}

/// The editor as a panel over Magic, so editing never leaves the conversation.
struct EditSheet: View {
    let draftID: String
    var slide = 0
    let close: () -> Void

    var body: some View {
        Editor(draftID: draftID, startSlide: slide, onClose: close)
            .frame(minWidth: 1040, idealWidth: 1120, minHeight: 680, idealHeight: 760)
            .background(Brand.win)
    }
}

private struct Editor: View {
    @Environment(AppModel.self) private var model
    let draftID: String?
    let startSlide: Int
    /// Set when shown as a panel; otherwise Save/Cancel go back to the screen it came from.
    let onClose: (() -> Void)?
    @State private var draft: Draft?
    @State private var original: [Slide] = []
    @State private var confirmDiscard = false
    @State private var sel = 0
    @State private var previews: [Int: NSImage] = [:]
    @State private var feed = false
    @State private var showSafe = true
    @FocusState private var editingText: Bool
    @State private var files: [URL] = []

    var body: some View {
        VStack(spacing: 0) {
            if let d = draft, d.slides.indices.contains(sel) {
                PageHead(title: "Edit slide \(sel + 1) of \(d.slides.count)", subtitle: d.title) {
                    HStack {
                        Button("Cancel") { if dirty { confirmDiscard = true } else { leave() } }
                            .buttonStyle(.gmf).keyboardShortcut(.cancelAction)
                        Button("Save") { if model.saveEdits(d.id, original: original, edited: d.slides) { leave() } }
                            .buttonStyle(.gmf(.primary)).keyboardShortcut("s", modifiers: .command)
                    }
                }
                HStack(spacing: 0) {
                    film(d)
                    Rectangle().fill(Brand.line).frame(width: 1)
                    canvas(d)
                    Rectangle().fill(Brand.line).frame(width: 1)
                    inspector(d).frame(width: 280)
                }
            } else {
                EmptyState(title: "Nothing to edit", text: "Pick a post in Posts, then press E.", button: "Go to Posts") { model.screen = .swipe }
            }
        }
        .task(id: renderKey) { await render() }
        .onKeyPress(.leftArrow) { if editingText { return .ignored }; step(-1); return .handled }
        .onKeyPress(.rightArrow) { if editingText { return .ignored }; step(1); return .handled }
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard) {
            Button("Discard changes", role: .destructive) { leave() }
            Button("Keep editing", role: .cancel) {}
        } message: { Text("Your edits to this post are not saved yet.") }
        .onAppear {
            draft = model.draft(draftID)
            original = draft?.slides ?? []
            sel = min(startSlide, max(0, (draft?.slides.count ?? 1) - 1))
            loadFiles()
        }
    }

    private func leave() {
        if let onClose { onClose() } else { model.screen = model.editReturn }
    }

    private var dirty: Bool { draft.map { $0.slides != original } ?? false }

    private var slide: Slide? { draft.flatMap { $0.slides.indices.contains(sel) ? $0.slides[sel] : nil } }

    private func binding<T>(_ keyPath: WritableKeyPath<Slide, T>, fallback: T) -> Binding<T> {
        Binding(get: { slide?[keyPath: keyPath] ?? fallback },
                set: { v in draft?.slides[sel][keyPath: keyPath] = v })
    }

    // MARK: Parts

    private func film(_ d: Draft) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: Space.m) {
                        ForEach(d.slides.indices, id: \.self) { i in
                            thumb(d, i).id(i)
                        }
                        Button { addSlide() } label: {
                            VStack(spacing: 4) {
                                Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
                                Text("Slide").font(.gmfCaption)
                            }
                            .foregroundStyle(Brand.muted)
                            .frame(maxWidth: .infinity).frame(height: 64)
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Brand.line, style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).hoverFill(radius: 8)
                        .disabled(d.slides.count >= 10)
                        .help(d.slides.count >= 10 ? "10 slides is the most" : "Add a slide after this one")
                    }
                    .padding(Space.l)
                }
                .scrollIndicators(.hidden)
                .onChange(of: sel) { _, n in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(n, anchor: .center) } }
            }
        }
        .frame(width: 132)
    }

    private func thumb(_ d: Draft, _ i: Int) -> some View {
        Button { withAnimation(.snappy(duration: 0.2)) { sel = i } } label: {
            Color.clear.aspectRatio(9.0 / 16.0, contentMode: .fit)
                .overlay {
                    if let p = previews[i] {
                        Image(nsImage: p).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        AsyncSlideImage(url: model.slideURL(d, i), stamp: d.slides[i])
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottomLeading) {
                    Text("\(i + 1)").font(.gmfCaption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(.black.opacity(0.6))).foregroundStyle(.white).padding(6)
                }
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(i == sel ? Brand.green : Brand.line, lineWidth: i == sel ? 2.5 : 1))
                .shadow(color: i == sel ? Brand.green.opacity(0.35) : .clear, radius: 8)
                .scaleEffect(i == sel ? 1 : 0.94)
                .opacity(i == sel ? 1 : 0.7)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Duplicate") { duplicate(i) }.disabled(d.slides.count >= 10)
            Button("Move up") { move(i, by: -1) }.disabled(i == 0)
            Button("Move down") { move(i, by: 1) }.disabled(i == d.slides.count - 1)
            Divider()
            Button("Delete slide", role: .destructive) { remove(i) }.disabled(d.slides.count <= 1)
        }
    }

    private func canvas(_ d: Draft) -> some View {
        let ratio: CGFloat = feed ? 4.0 / 5.0 : 9.0 / 16.0
        return VStack(spacing: Space.m) {
            HStack(spacing: Space.s) {
                IconButton(symbol: "chevron.left", tip: "Previous slide (←)") { step(-1) }.disabled(sel == 0)
                Text("Slide \(sel + 1) of \(d.slides.count)").font(.gmfCallout.weight(.semibold)).monospacedDigit()
                IconButton(symbol: "chevron.right", tip: "Next slide (→)") { step(1) }.disabled(sel >= d.slides.count - 1)
                Spacer()
                slideTools(d)
                DownloadMenu(draft: d, current: sel)
                Seg(options: [false, true], selection: $feed) { $0 ? "Feed 4:5" : "Reels 9:16" }.frame(width: 190)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 18).fill(Brand.green.opacity(0.08)).blur(radius: 40).padding(-20)
                Color.clear
                    .aspectRatio(ratio, contentMode: .fit)
                    .overlay {
                        ZStack {
                            if let img = canvasImage() {
                                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                                    .transition(.opacity)
                                    .id(sel)
                            } else {
                                Brand.surface2.overlay(ProgressView().controlSize(.small))
                            }
                            if !feed && showSafe { SafeAreaStripes().transition(.opacity) }
                            if !feed, let s = slide {
                                TextHandles(slide: s, scale: binding(\.textScale, fallback: 1))
                            }
                        }
                        .animation(.easeOut(duration: 0.18), value: sel)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: Space.s) {
                Toggle("Show app buttons area", isOn: $showSafe).toggleStyle(.checkbox).font(.gmfCaption)
                Spacer()
                Text("← → to move between slides · ⌘S saves").font(.gmfCaption).foregroundStyle(Brand.muted)
            }
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Brand.soft)
    }

    private func slideTools(_ d: Draft) -> some View {
        HStack(spacing: 2) {
            IconButton(symbol: "arrow.up", tip: "Move slide earlier") { move(sel, by: -1) }.disabled(sel == 0)
            IconButton(symbol: "arrow.down", tip: "Move slide later") { move(sel, by: 1) }.disabled(sel >= d.slides.count - 1)
            IconButton(symbol: "plus.square.on.square", tip: "Duplicate slide") { duplicate(sel) }.disabled(d.slides.count >= 10)
            IconButton(symbol: "trash", tip: "Delete slide") { remove(sel) }.disabled(d.slides.count <= 1)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 10).fill(Brand.paper))
    }

    private func inspector(_ d: Draft) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                field("Text", trailing: "\(slide?.text.count ?? 0)/220") {
                    TextEditor(text: binding(\.text, fallback: "")).focused($editingText).editorField(height: 92)
                }
                field("Style") {
                    HStack(spacing: Space.s) {
                        ForEach(SlideStyle.allCases, id: \.self) { st in styleChip(st) }
                    }
                }
                field("Position") {
                    HStack(spacing: Space.s) {
                        ForEach(SlidePosition.allCases, id: \.self) { p in positionChip(p) }
                    }
                }
                field("Picture") {
                    PicturePicker(query: pictureQuery(d), current: slide?.imagePath ?? "", folderFiles: files,
                                  pick: { url in withAnimation { draft?.slides[sel].imagePath = url.path } },
                                  clear: { withAnimation { draft?.slides[sel].imagePath = "" } },
                                  chooseFolder: { model.pickImageFolder(); loadFiles() })
                }
            }
            .padding(Space.l)
        }
        .scrollIndicators(.never)
    }

    private func styleChip(_ st: SlideStyle) -> some View {
        let on = slide?.style == st
        return Button { withAnimation(.snappy(duration: 0.15)) { draft?.slides[sel].style = st } } label: {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(LinearGradient(colors: [Brand.hex(0x3A5A40), Brand.hex(0x1B2A1F)], startPoint: .top, endPoint: .bottom))
                    sample(st)
                }
                .frame(height: 40)
                Text(st.label).font(.gmfCaption.weight(on ? .semibold : .regular))
            }
            .padding(5)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 10).fill(on ? Brand.green.opacity(0.14) : Brand.paper))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Brand.green : Brand.line, lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func sample(_ st: SlideStyle) -> some View {
        switch st {
        case .outline: Text("Aa").font(.system(size: 16, weight: .black)).foregroundStyle(.white).shadow(color: .black, radius: 0, x: 1, y: 1).shadow(color: .black, radius: 0, x: -1, y: -1)
        case .shadow: Text("Aa").font(.system(size: 16, weight: .black)).foregroundStyle(.white).shadow(color: .black.opacity(0.8), radius: 3, y: 2)
        case .box: Text("Aa").font(.system(size: 14, weight: .black)).foregroundStyle(.black).padding(.horizontal, 5).background(.white)
        }
    }

    private func positionChip(_ p: SlidePosition) -> some View {
        let on = slide?.position == p
        let align: Alignment = p == .top ? .top : p == .middle ? .center : .bottom
        return Button { withAnimation(.snappy(duration: 0.15)) { draft?.slides[sel].position = p } } label: {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 5).stroke(on ? Brand.green : Brand.muted.opacity(0.6), lineWidth: 1.2)
                    .frame(width: 22, height: 38)
                    .overlay(alignment: align) { Capsule().fill(on ? Brand.green : Brand.muted).frame(width: 14, height: 4).padding(.vertical, 6) }
                Text(p.label).font(.gmfCaption.weight(on ? .semibold : .regular))
            }
            .padding(6)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 10).fill(on ? Brand.green.opacity(0.14) : Brand.paper))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Brand.green : Brand.line, lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func field<C: View>(_ label: String, trailing: String? = nil, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                Eyebrow(label)
                Spacer()
                if let trailing { Text(trailing).font(.gmfCaption).foregroundStyle(Brand.muted).monospacedDigit() }
            }
            content()
        }
    }

    /// What to search for: the slide's own words, else the draft title.
    private func pictureQuery(_ d: Draft) -> String {
        let text: String = slide?.text ?? ""
        let words = text.split(whereSeparator: { (c: Character) in !c.isLetter }).map(String.init).filter { $0.count > 3 }.prefix(4).joined(separator: " ")
        return words.isEmpty ? d.title : words
    }

    // MARK: Slide list edits

    private func step(_ n: Int) {
        guard let d = draft else { return }
        let next = sel + n
        guard d.slides.indices.contains(next) else { return }
        withAnimation(.snappy(duration: 0.2)) { sel = next }
    }

    private func addSlide() {
        guard var d = draft, d.slides.count < 10 else { return }
        let base = d.slides[sel]
        d.slides.insert(Slide(imagePath: base.imagePath, text: "New slide", style: base.style, position: base.position), at: sel + 1)
        withAnimation { draft = d; previews = [:]; sel += 1 }
    }

    private func duplicate(_ i: Int) {
        guard var d = draft, d.slides.count < 10, d.slides.indices.contains(i) else { return }
        d.slides.insert(d.slides[i], at: i + 1)
        withAnimation { draft = d; previews = [:]; sel = i + 1 }
    }

    private func remove(_ i: Int) {
        guard var d = draft, d.slides.count > 1, d.slides.indices.contains(i) else { return }
        d.slides.remove(at: i)
        withAnimation { draft = d; previews = [:]; sel = min(sel, d.slides.count - 1) }
    }

    private func move(_ i: Int, by n: Int) {
        guard var d = draft, d.slides.indices.contains(i), d.slides.indices.contains(i + n) else { return }
        d.slides.swapAt(i, i + n)
        withAnimation { draft = d; previews = [:]; sel = i + n }
    }

    // MARK: Rendering

    /// Any change to any slide re-renders the previews (selected slide first), so the strip never shows stale pictures.
    private var renderKey: String {
        guard let d = draft else { return "" }
        return "\(sel)#" + d.slides.map { "\($0.text)|\($0.style)|\($0.position)|\($0.textScale)|\($0.imagePath)" }.joined(separator: "§")
    }

    private func render() async {
        guard let d = draft else { return }
        try? await Task.sleep(for: .milliseconds(120))
        if Task.isCancelled { return }
        let order = [sel] + d.slides.indices.filter { $0 != sel }
        for index in order where d.slides.indices.contains(index) {
            let s = d.slides[index]
            let path = model.sourcePath(d, s)
            let box = await Task.detached(priority: .userInitiated) { () -> RenderBox in
                RenderBox(image: SlideRenderer.render(imagePath: path, text: s.text, style: s.style, position: s.position, index: index, textScale: CGFloat(s.textScale)))
            }.value
            if Task.isCancelled { return }
            if let cg = box.image {
                withAnimation(.easeOut(duration: 0.15)) {
                    previews[index] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
            }
        }
    }

    /// The 9:16 preview, or its 4:5 crop when the toggle is on.
    private func canvasImage() -> NSImage? {
        guard let img = previews[sel] else { return nil }
        guard feed, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil), let crop = SlideRenderer.feedCrop(cg) else { return img }
        return NSImage(cgImage: crop, size: NSSize(width: crop.width, height: crop.height))
    }

    private func loadFiles() {
        guard let folder = model.imageFolderURL else { files = []; return }
        Task {
            files = await Task.detached { Thumbs.files(in: folder, limit: 120) }.value
        }
    }
}

/// One picture in the Replace image grid, with hover and selected states.
private struct ImageChoice: View {
    let url: URL
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Color.clear.aspectRatio(9.0 / 16.0, contentMode: .fit)
                .overlay { ThumbView(url: url) }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(hovering && !selected ? 0.12 : 0)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Brand.green : hovering ? Brand.text.opacity(0.5) : .clear, lineWidth: 2))
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.green, Brand.onGreen).padding(4)
                    }
                }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(url.lastPathComponent)
    }
}


/// Pictures for the slide without any work: suggestions found on Pinterest for the slide's words,
/// a search box to look for something else, and the user's own folder if they have one.
private struct PicturePicker: View {
    @Environment(AppModel.self) private var model
    let query: String
    let current: String
    let folderFiles: [URL]
    let pick: (URL) -> Void
    let clear: () -> Void
    let chooseFolder: () -> Void

    enum Tab: Hashable { case suggested, folder }
    @State private var tab: Tab = .suggested
    @State private var search = ""
    @State private var results: [URL] = []
    @State private var loading = false
    @State private var problem: String?
    @State private var searched = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Seg(options: [Tab.suggested, .folder], selection: $tab) { $0 == .suggested ? "Suggested" : "My folder" }
            if tab == .suggested { suggested } else { folder }
            Button { clear() } label: { Label("No picture (colour background)", systemImage: "square.slash") }
                .buttonStyle(.gmf(.plain)).disabled(current.isEmpty)
        }
        .task(id: query) { if search.isEmpty { await find(query) } }
    }

    @ViewBuilder private var suggested: some View {
        if !model.settings.pinterest {
            VStack(alignment: .leading, spacing: Space.s) {
                Text("Pinterest pictures are off.").font(.gmfCallout).foregroundStyle(Brand.muted)
                Button("Turn on") { model.setPinterest(true); Task { await find(query) } }.buttonStyle(.gmf(.secondary))
            }
        } else {
            HStack(spacing: Space.s) {
                Image(systemName: "magnifyingglass").foregroundStyle(Brand.muted)
                TextField("Search pictures…", text: $search)
                    .textFieldStyle(.plain)
                    .onSubmit { Task { await find(search.isEmpty ? query : search) } }
                if loading { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, Space.s).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9).fill(Brand.paper))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Brand.line))
            if let problem {
                Text(problem).font(.gmfCaption).foregroundStyle(Brand.amber).fixedSize(horizontal: false, vertical: true)
                Button("Try again") { Task { await find(searched.isEmpty ? query : searched) } }.buttonStyle(.gmf(.plain))
            }
            grid(results, placeholders: loading && results.isEmpty ? 8 : 0)
            if !searched.isEmpty && !loading && problem == nil {
                Text("For “\(searched)” · from Pinterest, remixed into your own when Remix is set up")
                    .font(.gmfCaption).foregroundStyle(Brand.muted).lineLimit(2)
            }
        }
    }

    @ViewBuilder private var folder: some View {
        if folderFiles.isEmpty {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(model.imageFolderPath == nil ? "Pick a folder of your own photos." : "No pictures in that folder.")
                    .font(.gmfCallout).foregroundStyle(Brand.muted)
                Button(model.imageFolderPath == nil ? "Choose folder…" : "Choose another…") { chooseFolder() }.buttonStyle(.gmf(.secondary))
            }
        } else {
            grid(folderFiles, placeholders: 0)
            Text(model.imageFolderLabel).font(.gmfCaption).foregroundStyle(Brand.muted).lineLimit(1)
        }
    }

    private func grid(_ urls: [URL], placeholders: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(urls, id: \.self) { url in
                ImageChoice(url: url, selected: current == url.path || URL(fileURLWithPath: current).lastPathComponent == url.lastPathComponent) { pick(url) }
            }
            ForEach(0..<placeholders, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 6).fill(Brand.surface2).aspectRatio(9.0 / 16.0, contentMode: .fit)
                    .overlay(ProgressView().controlSize(.mini))
            }
        }
    }

    private func find(_ q: String) async {
        let text = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, model.settings.pinterest else { return }
        loading = true; problem = nil; searched = text
        let root = model.store.root
        let out: Result<[URL], Error> = await Task.detached(priority: .userInitiated) {
            Result { try PinterestSource(storeRoot: root).find(text, limit: 9) }
        }.value
        loading = false
        switch out {
        case .success(let urls): withAnimation(.easeOut(duration: 0.2)) { results = urls }
        case .failure(let e): problem = "Couldn't load pictures: \(e)"; results = []
        }
    }
}
