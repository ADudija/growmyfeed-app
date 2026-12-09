import SwiftUI

@main
struct GrowMyFeedApp: App {
    @State private var model = AppModel()

    init() {
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .frame(minWidth: Metric.windowMin.width, minHeight: Metric.windowMin.height)
        }
        .defaultSize(width: Metric.windowDefault.width, height: Metric.windowDefault.height)
        .commands { AppCommands(model: model) }
        // Hidden until onboarding is done, so the menu is never a way around the setup.
        MenuBarExtra(isInserted: Binding(get: { model.settings.showMenuBar && model.canEnter },
                                         set: { if model.canEnter { model.settings.showMenuBar = $0 } })) {
            MenuBarView().environment(model).preferredColorScheme(.dark)
        } label: {
            MenuBarLabel(count: model.waiting.count, progress: model.batchRunning ? "\(model.batchMade)/\(model.runCount)" : nil)
        }
        .menuBarExtraStyle(.window)
    }
}

struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Updater.shared.checkFromMenu() }
        }
        CommandGroup(after: .help) {
            Button("Send Feedback…") {
                model.openFeedback()
                openWindow(id: "main")
                NSApp.activate()
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.canEnter {
                if model.needsAccount { ConnectGateView() } else { MainView() }
            } else {
                OnboardingView()
            }
        }
        .foregroundStyle(Brand.text)
        .background(Brand.win)
        .feedSetupSheet()
        // Undo for approve/skip shows on every screen (Library, Calendar, Today too), above Magic's composer.
        .overlay(alignment: .bottom) {
            if model.canEnter {
                UndoToast().padding(.bottom, model.screen == .ask ? 130 : Space.xl)
                    .animation(.spring(duration: 0.3), value: model.undo?.id)
            }
        }
        .task {
            Updater.shared.postsBeingMade = { [weak model] in model?.isRunning ?? false }
            Updater.shared.start()
            NotchController.shared.update(model: model)
            model.startMorningDrafts()
            model.startScheduleSync()
            model.refreshNotificationStatus()
            await model.refreshConnectOpen()
            if model.settings.onboarded { model.scanAgents(check: true) }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                await model.licenseHousekeeping()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard model.settings.onboarded else { return }
            model.refreshAgents()
            model.recheckSignedOut()
            model.refreshNotificationStatus()
        }
        .onChange(of: model.settings.showNotch) { NotchController.shared.update(model: model) }
        .onChange(of: model.settings.onboarded) { NotchController.shared.update(model: model) }
        .onChange(of: model.license.isActivated) { NotchController.shared.update(model: model) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in NotchController.shared.update(model: model) }
        #if DEBUG
        .task { DebugLaunch.apply(model) }
        #endif
        .alert("Can't reach GrowMyFeed to cancel your scheduled posts", isPresented: Binding(get: { model.disconnectBlocked != nil }, set: { if !$0 { model.disconnectBlocked = nil } })) {
            Button("Disconnect anyway — scheduled posts may still go out", role: .destructive) {
                if let a = model.disconnectBlocked { Task { await model.disconnectNow(a, force: true) } }
            }
            Button("Cancel", role: .cancel) { model.disconnectBlocked = nil }
        } message: {
            Text("Try again when you're online.")
        }
        .alert(model.errorMessage?.hasPrefix("Coming soon") == true ? "Coming soon" : "Something went wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    private var theme: PlatformTheme { PlatformTheme(model.shownPlatform) }

    var body: some View {
        HStack(spacing: 0) {
            Sidebar().frame(width: 230)
            Group {
                if model.platformEmpty && [.today, .swipe, .library, .calendar, .learn].contains(model.screen) {
                    PlatformConnectPanel(platform: model.shownPlatform)
                } else { switch model.screen {
                case .today: TodayView()
                case .ask, .trends: AskView()
                case .swipe, .library: GroupTabs(group: .posts) { if model.screen == .swipe { SwipeView() } else { LibraryView() } }
                case .edit: EditView()
                case .calendar, .learn: GroupTabs(group: .plan) { if model.screen == .learn { LearnView() } else { CalendarView() } }
                case .settings, .menubar, .notch: SettingsView()
                } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ZStack { Brand.win; theme.glow })
        }
        .environment(\.platformTheme, theme)
        .themeAnimation(model.shownPlatform)
        // Old places now live inside the five: send them where they moved.
        .onChange(of: model.screen, initial: true) { _, s in
            switch s {
            case .trends: model.showIdeas = true; model.screen = .ask
            case .menubar, .notch: model.settingsPane = .shortcuts; model.screen = .settings
            default: break
            }
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.platformTheme) private var theme

    private struct Item { let screen: Screen; let title: String; let icon: String }
    /// Five places: everything else lives inside them (tabs, panels, Settings panes).
    private let items: [Item] = [
        .init(screen: .today, title: "Today", icon: "house"),
        .init(screen: .ask, title: "Magic", icon: "wand.and.stars"),
        .init(screen: .swipe, title: "Posts", icon: "rectangle.portrait.on.rectangle.portrait"),
        .init(screen: .calendar, title: "Calendar", icon: "calendar"),
    ]

    @Namespace private var slide
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.gmfStaticMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            SidebarLogo().padding(.top, Space.xs)
            AccountSwitcher()
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(items, id: \.screen) { row($0) }
            }
            .animation(reduce || still ? nil : .spring(response: 0.38, dampingFraction: 0.82), value: model.screen)
            BatchPill()
            Spacer()
            SidebarUpdateLine()
            SidebarTodayCard()
            VStack(spacing: Space.xs) {
                row(.init(screen: .settings, title: "Settings", icon: "gearshape"))
                SidebarAgentChip()
            }
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.l)
        .background(sidebarBackground)
        .overlay(alignment: .trailing) {
            LinearGradient(colors: [.clear, Brand.line, Brand.line, .clear], startPoint: .top, endPoint: .bottom).frame(width: 1)
        }
    }

    private var sidebarBackground: some View {
        ZStack {
            LinearGradient(colors: [Brand.hex(0x0D0D0D), Brand.surface0], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [theme.accent.opacity(0.12), .clear], center: .top, startRadius: 0, endRadius: 200)
        }
    }

    private func selected(_ s: Screen) -> Bool {
        switch s {
        case .ask: [.ask, .trends].contains(model.screen)
        case .swipe: [.swipe, .library, .edit].contains(model.screen)
        case .calendar: [.calendar, .learn].contains(model.screen)
        case .settings: [.settings, .menubar, .notch].contains(model.screen)
        default: model.screen == s
        }
    }

    private func row(_ item: Item) -> some View {
        SidebarRow(title: item.title, icon: item.icon, selected: selected(item.screen),
                   badge: item.screen == .swipe ? model.waiting.count : 0,
                   dot: item.screen == .settings && model.needsAttention, slide: slide) {
            if item.screen == .swipe && [.library, .swipe, .edit].contains(model.screen) { return }
            model.screen = item.screen
        }
    }
}

struct SoonView: View {
    @Environment(AppModel.self) private var model
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 0) {
            PageHead(title: title) { Pill(text: "soon") }
            EmptyState(title: "\(title) comes next", text: text, button: "Back to Today", tint: Brand.violet) { model.screen = .today }
        }
    }
}

#if DEBUG
/// Debug-only launch arguments for screenshots: `-gmfScreen swipe`, `-gmfOnboardingStep 2`, `-gmfSettingsPane license`.
enum DebugLaunch {
    private static func value(_ flag: String) -> String? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: flag), a.indices.contains(i + 1) else { return nil }
        return a[i + 1]
    }

    static var onboardingStep: Int? { value("-gmfOnboardingStep").flatMap(Int.init) }

    @MainActor static func apply(_ model: AppModel) {
        guard ProcessInfo.processInfo.environment["GMF_HOME"]?.isEmpty == false else { return }
        if onboardingStep != nil { model.settings.onboarded = false }
        if let name = value("-gmfScreen"), let screen = Screen(rawValue: name) {
            model.settings.onboarded = true
            if let pane = value("-gmfSettingsPane").flatMap(SettingsView.Pane.init(rawValue:)) { model.settingsPane = pane }
            model.screen = screen
            if screen == .edit, let d = model.queue.first { model.openEditor(d) }
        }
    }
}
#endif
