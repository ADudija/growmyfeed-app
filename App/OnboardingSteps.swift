import SwiftUI
import UniformTypeIdentifiers

/// Step 3: choose or drop a folder, see real thumbnails from it.
struct ImagesStep: View {
    @Environment(AppModel.self) private var model
    @State private var thumbs: [URL] = []
    @State private var targeted = false

    private var chosen: Bool { model.imageFolderPath != nil }

    var body: some View {
        StepLayout(eyebrow: OnboardingView.eyebrow(4), title: "Where should slides get their pictures?",
                   lede: "Your agent picks photos from one folder. They stay on your Mac until you post. No folder yet? Skip this: your agent can find pictures on Pinterest, or use colour backgrounds.") {
            VStack(alignment: .leading, spacing: Space.m) {
                if chosen { folderCard } else { dropZone }
                comingSoon
                ChatGPTTip()
            }
        } visual: {
            thumbGrid
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted, perform: drop)
        .task(id: model.imageFolderPath) { await loadThumbs() }
    }

    private var dropZone: some View {
        Button { model.pickImageFolder() } label: {
            VStack(spacing: Space.m) {
                Image(systemName: "folder.badge.plus").font(.system(size: 34, weight: .light)).foregroundStyle(targeted ? Brand.green : Brand.muted)
                Text("Drop a folder here or choose one").font(.gmfHeadline)
                Text("Choose a folder…").font(.gmfCallout.weight(.semibold)).foregroundStyle(Brand.green)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
            .padding(Space.xl)
            .background(RoundedRectangle(cornerRadius: Metric.cardRadius).fill(targeted ? Brand.green.opacity(0.08) : Brand.paper))
            .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius)
                .strokeBorder(targeted ? Brand.green : Brand.muted.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
            .hoverFill(radius: Metric.cardRadius)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var folderCard: some View {
        HStack(spacing: Space.l) {
            Image(systemName: "folder.fill").font(.system(size: 22)).foregroundStyle(Brand.green)
                .frame(width: 48, height: 48).background(RoundedRectangle(cornerRadius: 12).fill(Brand.green.opacity(0.14)))
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(model.imageFolderName).font(.gmfHeadline).lineLimit(1)
                Text(countText).font(.gmfCallout).foregroundStyle(model.imageCount == 0 ? Brand.amber : Brand.muted)
            }
            Spacer(minLength: Space.s)
            Button("Change folder") { model.pickImageFolder() }.buttonStyle(.gmf(.secondary))
        }
        .card()
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(targeted ? Brand.green : .clear, lineWidth: 1.5))
    }

    private var countText: String {
        guard let n = model.imageCount else { return "Counting photos…" }
        return n == 0 ? "No photos found here. Try another folder." : "\(n) photo\(n == 1 ? "" : "s")"
    }

    private var comingSoon: some View {
        HStack(spacing: Space.l) {
            Image(systemName: "sparkle.magnifyingglass").font(.system(size: 18)).foregroundStyle(Brand.coral)
                .frame(width: 48, height: 48).background(RoundedRectangle(cornerRadius: 12).fill(Brand.coral.opacity(0.14)))
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Find pictures on Pinterest").font(.gmfBody.weight(.semibold))
                Text("When your folder has nothing that fits, your agent finds matching pictures for you. You choose what gets posted.")
                    .font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            GMFToggle(on: Binding(get: { model.settings.pinterest }, set: { model.setPinterest($0) }), label: "Pinterest")
        }
        .card()
    }

    private var thumbGrid: some View {
        VStack(spacing: Space.l) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s), count: 3), spacing: Space.s) {
                ForEach(0..<9, id: \.self) { i in
                    Color.clear.aspectRatio(1, contentMode: .fit)
                        .overlay {
                            if thumbs.indices.contains(i) { ThumbView(url: thumbs[i], maxPixel: 360) }
                            else if model.settings.pinterest, let u = Showcase.shared.photo(i) { ThumbView(url: u, maxPixel: 360) }
                            else { Brand.soft }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Brand.line))
                }
            }
            Text(thumbs.isEmpty ? (model.settings.pinterest && !Showcase.shared.photos.isEmpty ? "No folder? Your agent finds pictures like these for you" : "Your photos will show here") : "\(model.imageCount ?? thumbs.count) photos found · your agent will choose from these")
                .font(.gmfCallout).foregroundStyle(Brand.muted)
        }
        .padding(Space.xl)
        .frame(maxWidth: 440)
    }

    private func loadThumbs() async {
        guard let url = model.imageFolderURL else { thumbs = []; return }
        thumbs = await Task.detached { Thumbs.files(in: url, limit: 9) }.value
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let p = providers.first else { return false }
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
            let folder = isDir.boolValue ? url : url.deletingLastPathComponent()
            Task { @MainActor in model.setImageFolder(folder) }
        }
        return true
    }
}

/// Two bundled sample drafts with a real swipe (drag, buttons or arrow keys). Nothing is saved.
struct SampleSwipe: View {
    let eyebrow: String

    private struct Sample: Identifiable { let id: Int; let title: String; let slides: [(String, [Color])] }
    private let samples = [
        Sample(id: 0, title: "3 tea mistakes", slides: [("Boiling water", SampleGradients.coral), ("Old leaves", SampleGradients.brown), ("Too long", SampleGradients.blue), ("Do this instead", SampleGradients.green)]),
        Sample(id: 1, title: "Morning brew", slides: [("One pot", SampleGradients.green), ("80°", SampleGradients.violet), ("3 minutes", SampleGradients.brown), ("A habit", SampleGradients.blue)]),
    ]
    @Environment(AppModel.self) private var model
    @State private var index = 0
    @State private var offset: CGFloat = 0
    /// The user's real first drafts (made by their agent after the brief step); samples only until they arrive.
    @State private var realIDs: [String] = []
    private var real: [Draft] { realIDs.compactMap { model.draft($0) } }
    private var useReal: Bool { !realIDs.isEmpty }
    private var total: Int { useReal ? realIDs.count : samples.count }
    @State private var message = "Drag a card, press the buttons, or use the arrow keys."
    @FocusState private var focused: Bool

    private var done: Bool { index >= total }

    private func pickReal() {
        guard realIDs.isEmpty, index == 0 else { return }
        let w = model.waiting.prefix(2).map(\.id)
        if !w.isEmpty { withAnimation { realIDs = w } }
    }

    var body: some View {
        StepLayout(eyebrow: eyebrow, title: "Swipe your first posts",
                   lede: useReal ? "Your agent made these for you. Right keeps a post, left skips it."
                                 : "Right keeps a post, left skips it.") {
            VStack(alignment: .leading, spacing: Space.l) {
                if !useReal && model.isRunning {
                    HStack(spacing: Space.m) {
                        AnimatedMark(size: 26, working: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Your agent is making your first 2 posts…").font(.gmfBody.weight(.semibold))
                            Text("They replace these samples as soon as they're ready.").font(.gmfCallout).foregroundStyle(Brand.muted)
                        }
                    }
                    .card()
                }
                VStack(spacing: Space.s) {
                    keyRow("→", "Keep", "Ready to post. Saved in Posts › Ready", Brand.green) { swipe(keep: true) }
                    keyRow("←", "Skip", "Not posted. Your agent learns from what you skip", Brand.coral) { swipe(keep: false) }
                    keyRow("E", "Edit", "Change words, style or picture first", Brand.violet) { edit() }
                }
                if done {
                    HStack(spacing: Space.s) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.green)
                        Text("Nice. That's the whole habit.").font(.gmfBody.weight(.medium))
                    }
                } else {
                    Text(message).font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
        } visual: {
            deck
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { swipe(keep: false); return .handled }
        .onKeyPress(.rightArrow) { swipe(keep: true); return .handled }
        .onKeyPress("e") { edit(); return .handled }
        .onAppear { focused = true; pickReal() }
        .onChange(of: model.waiting.count) { pickReal() }
    }

    private func keyRow(_ key: String, _ title: String, _ text: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Space.l) {
                Text(key).font(.gmfHeadline).foregroundStyle(tint)
                    .frame(width: 40, height: 40).background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.14)))
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(title).font(.gmfBody.weight(.semibold))
                    Text(text).font(.gmfCallout).foregroundStyle(Brand.muted)
                }
                Spacer(minLength: 0)
            }
            .card(padding: Space.m)
            .hoverFill(radius: Metric.cardRadius)
        }
        .buttonStyle(.plain)
        .disabled(done)
    }

    private var deck: some View {
        GeometryReader { geo in
            let layout = DeckLayout.best(in: CGSize(width: geo.size.width - 2 * Space.xl, height: geo.size.height - 2 * Space.xl - Space.xl), count: 4, maxWidth: 200)
            ZStack {
                if useReal {
                    ForEach(Array(real.enumerated()).reversed().filter { $0.offset >= index }, id: \.element.id) { pair in
                        realCard(pair.element, width: layout.width, cols: layout.cols)
                            .scaleEffect(pair.offset == index ? 1 : 0.94)
                            .offset(x: pair.offset == index ? offset : 0, y: pair.offset == index ? 0 : 14)
                            .rotationEffect(.degrees(pair.offset == index ? Double(offset) / 30 : 0))
                            .opacity(pair.offset == index ? 1 : 0.55)
                            .overlay(alignment: .topTrailing) { stamp("KEEP", Brand.green, show: pair.offset == index && offset > 30) }
                            .overlay(alignment: .topLeading) { stamp("SKIP", Brand.coral, show: pair.offset == index && offset < -30) }
                            .gesture(DragGesture(minimumDistance: 10)
                                .onChanged { if pair.offset == index { offset = $0.translation.width } }
                                .onEnded { v in
                                    if v.translation.width > 100 { swipe(keep: true) }
                                    else if v.translation.width < -100 { swipe(keep: false) }
                                    else { withAnimation(.spring) { offset = 0 } }
                                })
                    }
                }
                ForEach(useReal ? [] : samples.reversed().filter { $0.id >= index }) { s in
                    card(s, width: layout.width, cols: layout.cols)
                        .scaleEffect(s.id == index ? 1 : 0.94)
                        .offset(x: s.id == index ? offset : 0, y: s.id == index ? 0 : 14)
                        .rotationEffect(.degrees(s.id == index ? Double(offset) / 30 : 0))
                        .opacity(s.id == index ? 1 : 0.55)
                        .overlay(alignment: .topTrailing) { stamp("KEEP", Brand.green, show: s.id == index && offset > 30) }
                        .overlay(alignment: .topLeading) { stamp("SKIP", Brand.coral, show: s.id == index && offset < -30) }
                        .gesture(DragGesture(minimumDistance: 10)
                            .onChanged { if s.id == index { offset = $0.translation.width } }
                            .onEnded { v in
                                if v.translation.width > 100 { swipe(keep: true) }
                                else if v.translation.width < -100 { swipe(keep: false) }
                                else { withAnimation(.spring) { offset = 0 } }
                            })
                }
                if done {
                    VStack(spacing: Space.m) {
                        BrandMark(size: 56, slides: Brand.text, leaf: Brand.green)
                        Text("Both swiped").font(.gmfTitle)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func stamp(_ text: String, _ color: Color, show: Bool) -> some View {
        Text(text).font(.gmfTitle).foregroundStyle(color)
            .padding(.horizontal, Space.s)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(color, lineWidth: 3))
            .padding(Space.l).opacity(show ? 1 : 0)
    }

    private func card(_ s: Sample, width: CGFloat, cols: Int) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(s.title).font(.gmfCallout.weight(.bold))
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: DeckLayout.gap), count: cols), spacing: DeckLayout.gap) {
                ForEach(s.slides.indices, id: \.self) { i in SampleSlide(colors: s.slides[i].1, text: s.slides[i].0, photo: 3 + s.id * 4 + i) }
            }
        }
        .padding(DeckLayout.pad)
        .background(RoundedRectangle(cornerRadius: 16).fill(Brand.win))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
    }

    private func realCard(_ d: Draft, width: CGFloat, cols: Int) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(d.title).font(.gmfCallout.weight(.bold)).lineLimit(1)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: DeckLayout.gap), count: cols), spacing: DeckLayout.gap) {
                ForEach(d.slides.indices.prefix(4), id: \.self) { i in SlideFace(draft: d, index: i, radius: 8) }
            }
        }
        .padding(DeckLayout.pad)
        .background(RoundedRectangle(cornerRadius: 16).fill(Brand.win))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Brand.line))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
    }

    private func edit() { message = "On your real posts, Edit opens the slide editor." }

    private func swipe(keep: Bool) {
        guard index < total else { return }
        if useReal, real.indices.contains(index) {
            let d = real[index]
            if keep { _ = model.approve(d) } else { model.skip(d) }
        }
        withAnimation(.easeIn(duration: 0.3)) { offset = keep ? 800 : -800 }
        message = keep ? "Kept. Your real posts land in Ready, and their pictures in Pictures/GrowMyFeed/Approved." : "Skipped. Your agent learns from what you skip."
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            index += 1
            offset = 0
        }
    }
}
