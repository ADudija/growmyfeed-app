import SwiftUI

/// The Blueprints tab of Ideas: proven slideshow formats to remake, plus "Import from TikTok link".
struct BlueprintsView: View {
    @Environment(AppModel.self) private var model
    var compact = false
    @State private var niche: String?
    @State private var link = ""
    @State private var importing = false
    @State private var note: String?
    @State private var reload = 0

    private var library: BlueprintLibrary { _ = reload; return BlueprintLibrary(storeRoot: model.store.root) }

    var body: some View {
        let lib = library
        VStack(alignment: .leading, spacing: Space.l) {
            importRow
            if let note { Text(note).font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true) }
            chips(lib.niches)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 280 : 260), spacing: Space.l, alignment: .top)], spacing: Space.l) {
                ForEach(lib.list(niche: niche)) { BlueprintCard(blueprint: $0) }
            }
        }
    }

    private func chips(_ niches: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s) {
                chip("All", on: niche == nil) { niche = nil }
                ForEach(niches, id: \.self) { n in chip(n, on: niche == n) { niche = n } }
            }
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.gmfCallout.weight(.semibold)).lineLimit(1).fixedSize()
                .padding(.horizontal, 11).frame(height: 26)
                .background(Capsule().fill(on ? Brand.green : Brand.soft))
                .foregroundStyle(on ? Brand.onGreen : Brand.text)
        }
        .buttonStyle(.plain)
    }

    private var importRow: some View {
        HStack(spacing: Space.s) {
            TextField("Paste a TikTok photo post link", text: $link)
                .textFieldStyle(.plain).padding(.horizontal, Space.m).frame(height: Metric.regular)
                .background(RoundedRectangle(cornerRadius: 9).fill(Brand.soft))
                .onSubmit { Task { await importLink() } }
            Button(importing ? "Reading…" : "Import from TikTok link") { Task { await importLink() } }
                .buttonStyle(.gmf(.secondary)).fixedSize()
                .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty || importing)
        }
        .frame(maxWidth: 620)
    }

    private func importLink() async {
        guard let url = TikTokPostParser.postURL(link) else { note = "That is not a TikTok link."; return }
        guard model.accountStore.isSignedIn(.tiktok) else { note = "Connect TikTok first, in Settings › Accounts. Reading a post needs your TikTok sign-in."; return }
        importing = true; note = "Reading the post…"
        defer { importing = false }
        switch await model.research.readPhotoPost(url) {
        case .failure(let f): note = f.message
        case .success(let post):
            let texts = await SlideReader.texts(post.imageURLs)
            let b = TikTokPostParser.blueprint(from: post, slideTexts: texts, url: url.absoluteString)
            do {
                try BlueprintLibrary(storeRoot: model.store.root).save(b)
                note = "Saved \"\(b.title)\" with \(b.slideCount) slides. It is first in All."
                link = ""; niche = nil; reload += 1
            } catch { note = "Could not save the blueprint." }
        }
    }
}

private struct BlueprintCard: View {
    @Environment(AppModel.self) private var model
    let blueprint: Blueprint
    @State private var sent = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            BlueprintPreview(blueprint: blueprint)
            HStack {
                Pill(text: blueprint.niche, tone: .mute)
                Spacer()
                Text("\(blueprint.slideCount) slides").font(.gmfCaption).foregroundStyle(Brand.muted)
            }
            Text(blueprint.title).font(.gmfHeadline).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Text(blueprint.hook).font(.gmfCallout).foregroundStyle(Brand.text.opacity(0.85)).lineLimit(2)
            Text(blueprint.why).font(.gmfCaption).foregroundStyle(Brand.muted).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if !sent { CountChips(count: Bindable(model).askCount) }
            Button {
                model.send(blueprint.prompt, count: model.askCount); model.askCount = 1
                withAnimation(.spring(duration: 0.35)) { sent = true }
            } label: {
                Label(sent ? "Sent to Magic" : "Remake for my feed", systemImage: sent ? "checkmark.circle.fill" : "wand.and.stars")
            }
            .buttonStyle(.gmf(.secondary))
            .disabled(sent || model.isRunning || !model.canRunAgent)
        }
        .card()
    }
}

/// A row of small 9:16 tiles, one per slide, tinted by what the slide does.
private struct BlueprintPreview: View {
    let blueprint: Blueprint
    private let shown = 5

    static func tint(_ r: SlideRole) -> Color {
        switch r {
        case .hook: Brand.coral
        case .point: Brand.violet
        case .proof: Brand.sky
        case .cta: Brand.green
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(blueprint.slides.prefix(shown).enumerated()), id: \.offset) { _, s in
                VStack(spacing: 3) {
                    Text(s.role.rawValue.uppercased()).font(.system(size: 7, weight: .heavy)).foregroundStyle(Self.tint(s.role))
                    Text(s.pattern).font(.system(size: 6.5, weight: .semibold)).multilineTextAlignment(.center).lineLimit(5).foregroundStyle(.white)
                }
                .padding(4)
                .frame(maxWidth: .infinity)
                .aspectRatio(9.0 / 16.0, contentMode: .fit)
                .background(RoundedRectangle(cornerRadius: 6).fill(LinearGradient(colors: [Self.tint(s.role).opacity(0.45), Brand.surface2], startPoint: .top, endPoint: .bottom)))
            }
            if blueprint.slideCount > shown {
                Text("+\(blueprint.slideCount - shown)").font(.gmfCaption).foregroundStyle(Brand.muted).frame(width: 26)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(blueprint.slideCount) slides: " + blueprint.slides.map(\.role.rawValue).joined(separator: ", "))
    }
}
