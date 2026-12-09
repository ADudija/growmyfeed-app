import SwiftUI

/// A slim tab row above a page that holds two or more views of the same thing (Posts, Calendar).
struct GroupTabs<Content: View>: View {
    enum Group { case posts, plan }
    @Environment(AppModel.self) private var model
    let group: Group
    @ViewBuilder var content: Content

    private struct Tab: Identifiable { let id: String; let title: String; var icon = "circle"; var tint = Brand.green; let count: Int?; let on: Bool; let go: () -> Void }
    @Namespace private var pill

    private var tabs: [Tab] {
        switch group {
        case .posts:
            let lib = model.screen == .library
            return [
                Tab(id: "swipe", title: "To swipe", icon: "hand.draw.fill", tint: Brand.green, count: model.waiting.count, on: !lib) { model.screen = .swipe },
            ] + LibraryView.Tab.allCases.map { t in
                Tab(id: t.rawValue, title: t.rawValue, icon: icon(t), tint: tint(t), count: count(t), on: lib && model.libraryTab == t) {
                    model.libraryTab = t; model.screen = .library
                }
            }
        case .plan:
            return [
                Tab(id: "week", title: "Week", icon: "calendar", tint: Brand.sky, count: nil, on: model.screen == .calendar) { model.screen = .calendar },
                Tab(id: "results", title: "Results", icon: "chart.bar.fill", tint: Brand.amber, count: nil, on: model.screen == .learn) { model.screen = .learn },
            ]
        }
    }

    private func icon(_ t: LibraryView.Tab) -> String {
        switch t { case .ready: "checkmark.seal.fill"; case .posted: "paperplane.fill"; case .skipped: "xmark.bin.fill" }
    }
    private func tint(_ t: LibraryView.Tab) -> Color {
        switch t { case .ready: Brand.violet; case .posted: Brand.sky; case .skipped: Brand.muted }
    }

    private func count(_ t: LibraryView.Tab) -> Int {
        switch t {
        case .ready: model.approved.count
        case .posted: model.posted.count
        case .skipped: model.skipped.count
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(tabs) { t in
                    Button { withAnimation(.spring(duration: 0.35, bounce: 0.2)) { t.go() } } label: {
                        HStack(spacing: 7) {
                            Image(systemName: t.icon).font(.system(size: 12, weight: .bold))
                                .foregroundStyle(t.on ? t.tint : Brand.muted)
                            Text(t.title).font(.gmfCallout.weight(t.on ? .semibold : .medium)).lineLimit(1).fixedSize()
                            if let c = t.count, c > 0 {
                                Text("\(c)").font(.system(size: 11, weight: .bold, design: .rounded)).monospacedDigit()
                                    .padding(.horizontal, 7).frame(height: 18)
                                    .background(Capsule().fill(t.on ? t.tint : Color.white.opacity(0.08)))
                                    .foregroundStyle(t.on ? Color.black : Brand.muted)
                                    .contentTransition(.numericText())
                            }
                        }
                        .foregroundStyle(t.on ? Brand.text : Brand.muted)
                        .padding(.horizontal, 14).frame(height: 34)
                        .background {
                            if t.on {
                                Capsule().fill(t.tint.opacity(0.14))
                                    .overlay(Capsule().strokeBorder(t.tint.opacity(0.45)))
                                    .shadow(color: t.tint.opacity(0.35), radius: 10)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(Capsule().fill(Brand.surface1).overlay(Capsule().strokeBorder(Brand.line)))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.xxl - Space.s).padding(.top, Space.m)
            content
        }
    }
}

/// Settings › Menu bar & Notch: both shortcut pages in one pane.
struct ShortcutsPane: View {
    @State private var notch = false
    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Seg(options: [false, true], selection: $notch) { $0 ? "Notch" : "Menu bar" }.frame(width: 260)
            if notch { NotchPage() } else { MenuBarPage() }
        }
        .frame(minHeight: 640, alignment: .top)
    }
}
