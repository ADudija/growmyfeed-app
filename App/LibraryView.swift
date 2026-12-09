import SwiftUI

struct LibraryView: View {
    enum Tab: String, CaseIterable { case ready = "Ready", posted = "Posted", skipped = "Skipped" }

    @Environment(AppModel.self) private var model
    private var tab: Tab { model.libraryTab }

    private var items: [Draft] { items(for: tab) }

    private func items(for tab: Tab) -> [Draft] {
        switch tab {
        case .ready: model.approved
        case .posted: model.posted
        case .skipped: model.skipped
        }
    }

    /// Where kept posts are exported, e.g. ~/Pictures/GrowMyFeed/Approved.
    private var exportFolder: String { (Approver(store: model.store).outputRoot.path as NSString).abbreviatingWithTildeInPath }

    var body: some View {
        VStack(spacing: 0) {
            PageHead(title: tab.rawValue, subtitle: tab == .skipped ? nil : exportFolder) { EmptyView() }
            if items.isEmpty {
                emptyState
            } else {
                ScrollView { PostGrid(items: items).padding(.horizontal, Space.xxl).padding(.vertical, Space.xl) }
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        switch tab {
        case .ready:
            EmptyState(title: "Nothing ready yet", text: "Swipe right on a post to keep it. It lands here.",
                       button: model.waiting.isEmpty ? "Open Magic" : "Start swiping") {
                model.screen = model.waiting.isEmpty ? .ask : .swipe
            }
        case .posted:
            EmptyState(title: "Nothing posted yet", text: "Mark a kept post as posted and it moves here.", button: "See ready posts") { model.libraryTab = .ready }
        case .skipped:
            EmptyState(title: "Nothing skipped", text: "Posts you skip show up here, in case you change your mind.", button: "Start swiping") { model.screen = .swipe }
        }
    }
}

struct PostGrid: View {
    let items: [Draft]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: Space.l, alignment: .top)], spacing: Space.l) {
            ForEach(items) { PostCard(draft: $0) }
        }
    }
}

struct PostCard: View {
    @Environment(AppModel.self) private var model
    let draft: Draft
    @State private var copied = false
    @State private var hovering = false
    @State private var planning = false
    @State private var confirmPosted = false
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                SlideFace(draft: draft, index: 0, radius: 0).frame(maxWidth: .infinity)
                // Side column only for slides that exist; a one-slide post gets the whole card.
                if draft.slides.count > 1 {
                    VStack(spacing: 3) {
                        ForEach(1..<min(3, draft.slides.count), id: \.self) { i in
                            SlideFace(draft: draft, index: i, radius: 0)
                        }
                    }
                    .frame(width: 72)
                }
            }
            .frame(maxWidth: .infinity)
            .background {
                if !draft.slides.isEmpty { SlideFace(draft: draft, index: 0, radius: 0).blur(radius: 24).opacity(0.5) }
            }
            .frame(height: 220)
            .clipped()
            VStack(alignment: .leading, spacing: Space.s) {
                Text(draft.title).font(.gmfBody.weight(.semibold)).lineLimit(2)
                HStack {
                    Pill(text: label, tone: draft.status == .approved ? .wait : draft.status == .posted ? .ok : .mute)
                    Text(dateText).font(.gmfCaption).foregroundStyle(Brand.muted)
                    if let line = ScheduleCopy.offResult(draft) { Text(line).font(.gmfCaption).foregroundStyle(Brand.green).lineLimit(1) }
                    else if draft.status == .approved, draft.scheduleOptions?.offMac == true { OffMacBadge(compact: true) }
                }
                HStack(spacing: Space.xs) {
                    IconButton(symbol: copied ? "checkmark" : "doc.on.doc", tip: copied ? "Copied" : "Copy caption", active: copied) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(draft.caption, forType: .string)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    }
                    DownloadMenu(draft: draft)
                    if draft.status == .approved || draft.status == .posted {
                        IconButton(symbol: "folder", tip: "Show in Finder") { model.showFolder(draft) }
                    }
                    switch draft.status {
                    case .approved:
                        IconButton(symbol: "calendar.badge.plus", tip: draft.scheduled == nil ? "Schedule…" : "Change the schedule…") { planning = true }
                            .sheet(isPresented: $planning) { ScheduleSheet(draft: draft) { planning = false } }
                        IconButton(symbol: "checkmark.circle", tip: "Mark as posted") { confirmPosted = true }
                        IconButton(symbol: "arrow.uturn.backward", tip: "Back to To swipe") { model.setDraftStatus(draft, .waiting) }
                    case .posted:
                        IconButton(symbol: "arrow.uturn.backward", tip: "Not posted yet: back to Ready") { model.setDraftStatus(draft, .approved) }
                    case .skipped:
                        Button("Keep") { model.approve(draft) }.buttonStyle(.gmf(.secondary))
                            .help("Keep this post: it moves to Ready")
                        IconButton(symbol: "trash", tip: "Delete (moves to the Trash)") { confirmDelete = true }
                    case .waiting:
                        EmptyView()
                    }
                    Spacer()
                }
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(hovering ? Brand.surface1 : Brand.paper)
        .clipShape(RoundedRectangle(cornerRadius: Metric.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(hovering ? Color.white.opacity(0.18) : Brand.line))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .confirmationDialog("Mark \"\(draft.title)\" as posted?", isPresented: $confirmPosted) {
            Button("Mark as posted") { model.markPosted(draft) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It moves to Posted and its reminder is removed. You can undo this from Posted with \"Not posted yet\".")
        }
        .confirmationDialog("Delete \"\(draft.title)\"?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { model.delete(draft) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The post moves to the Trash.")
        }
    }

    private var label: String {
        switch draft.status {
        case .approved: "Ready"
        case .posted: "Posted"
        case .skipped: "Skipped"
        case .waiting: "To swipe"
        }
    }

    private var dateText: String {
        let when: Date? = switch draft.status {
        case .approved: draft.approvedAt ?? draft.decided
        case .posted: draft.postedAt ?? draft.decided
        default: draft.decided
        }
        return (when ?? draft.created).formatted(.dateTime.day().month(.abbreviated))
    }
}
