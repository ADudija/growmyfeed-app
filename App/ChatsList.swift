import SwiftUI

/// The popover behind "Chats" in the Magic header: every conversation, newest first.
struct ChatsList: View {
    @Environment(AppModel.self) private var model
    var onClose: () -> Void
    @State private var renaming: String?
    @State private var draftName = ""
    @State private var confirmDelete: ChatSummary?

    var body: some View {
        let _ = model.chatsTick
        let chats = model.chatSummaries()
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Chats").font(.gmfHeadline)
                Spacer()
                Button { model.newConversation(); onClose() } label: { Label("New", systemImage: "square.and.pencil") }
                    .buttonStyle(.gmf(.secondary)).disabled(model.isRunning)
            }
            .padding(Space.m)
            Divider().overlay(Brand.line)
            if chats.isEmpty {
                Text("No chats yet. Ask for a post to start one.")
                    .font(.gmfCallout).foregroundStyle(Brand.muted).padding(Space.l)
            } else {
                ScrollView {
                    VStack(spacing: 2) { ForEach(chats) { row($0) } }.padding(Space.s)
                }
                .frame(maxHeight: 360)
            }
            if model.isRunning {
                Text("Stop what's running to open another chat.").font(.gmfCaption).foregroundStyle(Brand.muted).padding(Space.m)
            }
        }
        .frame(width: 340)
        .confirmationDialog("Delete “\(confirmDelete?.title ?? "")”?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete chat", role: .destructive) { if let c = confirmDelete { model.deleteChat(c.id) }; confirmDelete = nil }
        } message: { Text("The chat is removed. Its posts stay in GrowMyFeed.") }
    }

    private func row(_ c: ChatSummary) -> some View {
        let current = c.id == model.chatID
        let live = c.id == model.liveChatID
        return HStack(spacing: Space.s) {
            Circle().fill(live ? Brand.green : Color.clear).frame(width: 7, height: 7)
            if renaming == c.id {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.plain).font(.gmfCallout)
                    .onSubmit { model.renameChat(c.id, to: draftName); renaming = nil }
                    .onExitCommand { renaming = nil }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(.gmfCallout).lineLimit(1)
                    Text("\(c.updated.formatted(date: .abbreviated, time: .shortened)) · \(c.draftCount) post\(c.draftCount == 1 ? "" : "s")")
                        .font(.gmfCaption).foregroundStyle(Brand.muted)
                }
            }
            Spacer(minLength: 0)
            if renaming != c.id {
                Button { draftName = c.title; renaming = c.id } label: { Image(systemName: "pencil") }
                    .buttonStyle(.plain).foregroundStyle(Brand.muted).help("Rename")
                Button { confirmDelete = c } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).foregroundStyle(Brand.muted).disabled(live).help("Delete")
            }
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.s)
        .background(RoundedRectangle(cornerRadius: 8).fill(current ? Brand.hover : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture {
            guard renaming == nil, !current, !model.isRunning else { return }
            model.openChat(c.id)
            onClose()
        }
        .opacity(model.isRunning && !current ? 0.5 : 1)
    }
}
