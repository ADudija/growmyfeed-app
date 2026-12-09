import SwiftUI

/// The quiet update line: text, an optional progress bar and one button. Used in the sidebar and in About.
struct UpdateNoteView: View {
    let line: UpdateNote
    var compact = false
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                if line.busy { ProgressView().controlSize(.small) }
                Text(line.text).font(compact ? .gmfCallout.weight(.medium) : .gmfBody.weight(.medium))
                    .foregroundStyle(line.isError ? Brand.amber : Brand.text).fixedSize(horizontal: false, vertical: true)
            }
            if let sub = line.sub { Text(sub).font(.gmfCaption).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true) }
            if let progress = line.progress, !line.busy { ProgressView(value: progress).tint(Brand.green) }
            if let button = line.button, let action = line.action {
                Button(button) { updater.perform(action) }.buttonStyle(.gmf(action == .install ? .primary : .secondary))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Sidebar: only while an update is on its way.
struct SidebarUpdateLine: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        if let line = updater.sidebarLine {
            UpdateNoteView(line: line, compact: true).card(padding: Space.m)
        }
    }
}

/// Settings › About: version, the update line, "Check now" and the automatic toggle.
struct AboutPane: View {
    @Environment(AppModel.self) private var model
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            aboutSection
            updatesSection
        }
    }

    private var aboutSection: some View {
        SettingsSection("About", nil) {
            VStack(alignment: .leading, spacing: Space.m) {
                Wordmark(size: 22)
                Text(UpdateCopy.version(updater.installedVersion.isEmpty ? "0.1.0" : updater.installedVersion))
                    .font(.gmfCallout).foregroundStyle(Brand.muted)
                Text("Your agent writes. You swipe. Your feed grows.").font(.gmfBody)
                Text("Your posts live in \((model.store.root.path as NSString).abbreviatingWithTildeInPath)")
                    .font(.gmfCaption).foregroundStyle(Brand.muted)
            }
            .padding(Space.l).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var updatesSection: some View {
        SettingsSection("Updates", UpdateCopy.aboutDetail) {
            VStack(spacing: 0) {
                SettingRow("Check for updates", detail: updater.status == .upToDate ? UpdateCopy.upToDateTitle : nil) {
                    Button(UpdateCopy.check) { updater.checkFromMenu() }.buttonStyle(.gmf(.secondary))
                        .disabled(updater.status == .checking)
                }
                if let line = updater.line {
                    UpdateNoteView(line: line).padding(.horizontal, Space.l).padding(.vertical, Space.m)
                }
                SettingRow(UpdateCopy.automatic, detail: UpdateCopy.automaticDetail) {
                    GMFToggle(on: Binding(get: { updater.automatic }, set: { updater.setAutomatic($0) }), label: UpdateCopy.automatic)
                        .disabled(!updater.canSetAutomatic)
                }
            }
        }
    }
}
