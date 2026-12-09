import SwiftUI

/// Sidebar page for the menu bar item: a live copy of it, the switch, and where to find it.
struct MenuBarPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        VStack(spacing: 0) {
            PageHead(title: "Menu bar", subtitle: "GrowMyFeed one click away, from any app.") {
                GMFToggle(on: $settings.showMenuBar, label: "Show in menu bar")
            }
            ScrollView {
                HStack(alignment: .top, spacing: Space.xxl) {
                    VStack(spacing: Space.m) {
                        Eyebrow("This is what opens")
                        MenuBarView()
                            .frame(width: 320)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Brand.paper))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.line))
                            .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
                    }
                    VStack(alignment: .leading, spacing: Space.l) {
                        tip("menubar.arrow.up.rectangle", "Where it is",
                            "Top right of your screen, next to the clock: our mark \(settings.showMenuBar ? "is there now" : "shows once you switch it on").")
                        tip("eye.slash", "Can't see it?",
                            "On MacBooks with a notch, macOS hides menu bar icons that don't fit. Hold ⌘ and drag other icons off the bar, or quit apps you don't need there. On an external screen it always has room.")
                        tip("bolt", "What you can do there",
                            "See what's waiting, make 3 posts right away, undo your last swipe, and open GrowMyFeed.")
                    }
                    .frame(maxWidth: 380)
                }
                .padding(Space.xxl)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func tip(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: Space.m) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Brand.green)
                .frame(width: 36, height: 36).background(RoundedRectangle(cornerRadius: 10).fill(Brand.green.opacity(0.14)))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.gmfBody.weight(.semibold))
                Text(text).font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Sidebar page for the notch: a live preview, the switch, and whether this Mac has a notch.
struct NotchPage: View {
    @Environment(AppModel.self) private var model
    @State private var preview = NotchState()
    @State private var open = true

    private var hasNotch: Bool { NotchController.notchScreen() != nil }

    var body: some View {
        @Bindable var settings = model.settings
        VStack(spacing: 0) {
            PageHead(title: "Notch", subtitle: "Ask Magic and swipe from the top of your MacBook screen, without opening the app.") {
                GMFToggle(on: Binding(get: { settings.showNotch }, set: { settings.showNotch = $0; NotchController.shared.update(model: model) }),
                          label: "Magic from the notch")
            }
            ScrollView {
                VStack(spacing: Space.xl) {
                    status
                    VStack(spacing: Space.m) {
                        Seg(options: [false, true], selection: $open) { $0 ? "Open (hover)" : "Resting" }.frame(width: 240)
                        ZStack(alignment: .top) {
                            LinearGradient(colors: [Brand.hex(0x1F3A2B), Brand.hex(0x111A15)], startPoint: .top, endPoint: .bottom)
                            NotchView(state: preview)
                                .frame(width: NotchController.expandedSize.width, height: NotchController.expandedSize.height)
                                .allowsHitTesting(open)
                        }
                        .frame(width: 640, height: 320)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.line))
                        Text(open ? "Hover the notch: the newest post to keep or skip, and a box to ask for more."
                                  : "Resting: our mark on the left; on the right, how many posts wait or what your agent is doing.")
                            .font(.gmfCallout).foregroundStyle(Brand.muted)
                    }
                }
                .padding(Space.xxl)
                .frame(maxWidth: .infinity)
            }
        }
        .onAppear { preview.open = open }
        .onChange(of: open) { _, v in withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { preview.open = v } }
    }

    @ViewBuilder private var status: some View {
        let on = model.settings.showNotch
        HStack(spacing: Space.m) {
            Image(systemName: hasNotch ? (on ? "checkmark.circle.fill" : "pause.circle.fill") : "info.circle.fill")
                .font(.system(size: 18)).foregroundStyle(hasNotch && on ? Brand.green : Brand.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text(!hasNotch ? "No notch screen right now"
                     : on ? "It's on: look at the top middle of your MacBook screen" : "It's off")
                    .font(.gmfBody.weight(.semibold))
                Text(!hasNotch ? "It shows on the built-in screen of MacBooks with a notch. On other screens, use the menu bar."
                     : on ? "Move the pointer onto the notch to open it." : "Switch it on above.")
                    .font(.gmfCallout).foregroundStyle(Brand.muted)
            }
            Spacer()
            if hasNotch && on {
                Button("Open it now") { NotchController.shared.update(model: model); NotchController.shared.setOpen(true) }
                    .buttonStyle(.gmf(.secondary))
            }
        }
        .card()
        .frame(maxWidth: 640)
    }
}
