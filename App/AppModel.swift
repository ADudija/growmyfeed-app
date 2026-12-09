import AppKit
import Foundation
import Observation

enum Screen: String, CaseIterable, Identifiable {
    case today, ask, swipe, edit, library, calendar, learn, settings, menubar, notch, trends
    var id: String { rawValue }
}

/// What went wrong in a failed run, in a few plain classes.
enum RunProblem { case signIn, limit, missing, other }

enum AgentCheck: Equatable {
    case checking
    case ready
    case failed(String)
}

enum RunState: Equatable {
    case idle
    case running(since: Date)
    case finished(ok: Bool)
}

@MainActor
@Observable
final class AppModel {
    private(set) var drafts: [Draft] = []
    var errorMessage: String?
    /// An account that could not be disconnected because its scheduled posts could not be cancelled on the server.
    var disconnectBlocked: Account?

    let store: DraftStore
    let settings: AppSettings
    let licenseService: LicenseService
    /// Tokens and keys for posting (Keychain; memory only in scratch runs).
    let accountStore: AccountStore
    /// Bumped when accounts change so Settings re-reads them.
    var accountsTick = 0 { didSet { syncFeed() } }
    /// Where scheduled posts go so they post with the Mac off: GrowMyFeed's server; the secrets are in the Keychain.
    var scheduler: ServerScheduleService { ServerScheduleService(store: store, accounts: accountStore) }
    /// The platform the sidebar toggle shows when it has no account to follow ("Connect TikTok"); nil follows the active account.
    var switcherPlatform: PostPlatform?
    /// True once the server can connect Instagram or TikTok. Until then the account step and gate are skippable.
    var connectOpen = false
    /// Set when the research sign-in and the posting connection ended up on different accounts.
    var accountMismatch: AccountMismatch?
    /// The hidden signed-in browsers used for research (TikTok trends).
    let research: ResearchHub
    /// Drafts being posted right now.
    var postingIDs: Set<String> = []
    /// What the last post attempt said, shown until dismissed.
    var postNotice: String?

    // Navigation
    var screen: Screen = .today
    var editDraftID: String?
    var editSlide = 0
    /// The screen the editor was opened from; Save and Cancel go back there.
    var editReturn: Screen = .swipe
    var askPrompt = ""
    /// Library tab inside Posts (Ready, Posted, Skipped).
    var libraryTab = LibraryView.Tab.ready
    /// The Ideas (trending) panel beside the Magic chat.
    var showIdeas = false

    // Brief, license, images
    /// The brief of the active account's feed (the app-wide one before there is an account).
    var brief: FeedBrief
    /// The account `brief` was read from.
    @ObservationIgnored var briefAccountID: String?
    /// Set after a second or later account connects: the sheet that asks what it is about.
    var feedSetup: FeedSetup?
    private(set) var license: LicenseState = .none
    private(set) var licenseBusy = false
    private(set) var imageCount: Int?
    private(set) var agentStatus: [Agent: AgentFound] = [:]
    /// Result of the tiny test turn per agent, so onboarding can say "ready" or "sign in".
    private(set) var agentCheck: [Agent: AgentCheck] = [:]
    /// Installed versions, read once per agent in the background.
    private(set) var agentVersion: [Agent: [Int]] = [:]
    /// Agents too old for GrowMyFeed's options (a run was refused for an unknown option).
    private(set) var agentOld: Set<Agent> = []
    var askAgent: Agent = .claudeCode
    /// Which Settings pane is open; the sidebar agent chip jumps to .agent.
    var settingsPane: SettingsView.Pane = .agent
    let gmfPath = AgentDetector.bundledGmf()
    var connector: AgentConnector { AgentConnector(gmfPath: gmfPath) }
    /// Bumped after a connect or disconnect so views re-read the agent's config.
    private(set) var connectTick = 0

    // Agent run
    private(set) var runLog: [RunLine] = []
    private(set) var runState: RunState = .idle
    private(set) var runStarted: Date?
    /// What the user asked for in the current or last run (shown as their message in Magic).
    private(set) var runPrompt = ""
    /// True when the last run ended because the user pressed Stop.
    private(set) var runCancelled = false
    /// How many posts the next request asks for (1, 3, 5 or 10); the chips in Magic, Today and Blueprints set it.
    var askCount = 1
    /// How many posts the current or last run was asked for.
    private(set) var runCount = 1
    /// The end-of-run line for a batch ("9 made, 1 failed: ..."); nil for a single post.
    private(set) var batchSummary: String?
    /// Earlier runs in this Magic conversation, oldest first. A new message adds a turn; only New clears them.
    private(set) var pastTurns: [PastTurn] = []
    private var process: AgentRun?
    private(set) var chatID = ChatStore.newID()
    /// The name the user gave this chat; nil means the first message names it.
    private(set) var chatTitle: String?
    private var chatCreated = Date()
    private var chatUpdated = Date()
    /// Bumped whenever a chat file changes, so the Chats list refreshes.
    private(set) var chatsTick = 0
    @ObservationIgnored private var remindedAt: [String: Date] = [:]

    @ObservationIgnored private var eventStream: FSEventStreamRef?
    // Agent checks, morning drafts, notifications and the image folder's security scope.
    @ObservationIgnored private var checkTokens: [Agent: Int] = [:]
    @ObservationIgnored private var lastCheckStart: [Agent: Date] = [:]
    @ObservationIgnored private var morningTimer: Timer?
    @ObservationIgnored private var scheduleTimer: Timer?
    @ObservationIgnored private var scheduleBusy = false
    @ObservationIgnored private var scheduleTicks = 0
    /// Numbers are being read from TikTok and Instagram.
    var statsRefreshing = false
    @ObservationIgnored private var accessedImageFolder: URL?
    private(set) var notificationsDenied = false
    private var pending: Task<Void, Never>?

    /// Oldest first: the order the deck shows them.
    var queue: [Draft] { scopedDrafts.filter { $0.status == .waiting }.reversed() }
    var waiting: [Draft] { scopedDrafts.filter { $0.status == .waiting } }
    var approved: [Draft] { scopedDrafts.filter { $0.status == .approved } }
    var posted: [Draft] { scopedDrafts.filter { $0.status == .posted } }
    var skipped: [Draft] { scopedDrafts.filter { $0.status == .skipped } }

    init(store: DraftStore = DraftStore(), settings: AppSettings = AppSettings(),
         licenseService: LicenseService = DodoLicenseService(macName: Host.current().localizedName ?? "This Mac")) {
        self.store = store
        self.settings = settings
        self.licenseService = licenseService
        let scratch = !(ProcessInfo.processInfo.environment["GMF_HOME"]?.isEmpty ?? true)
        self.accountStore = AccountStore(root: store.root, secrets: scratch ? MemorySecretStore() : KeychainStore())
        accountStore.migrate()
        store.assignAccounts(accountStore)
        self.research = ResearchHub(accounts: accountStore, storeRoot: store.root)
        accountStore.migrateFeeds(legacy: AccountFeed.legacy(root: store.root, imageFolderPath: settings.imageFolderPath, imageFolderBookmark: settings.imageFolderBookmark))
        let active = accountStore.activeAccount()
        self.briefAccountID = active?.id
        if let active {
            self.brief = accountStore.feed(active.id).brief(for: active)
        } else {
            self.brief = FeedBrief.load(from: store.root) ?? FeedBrief()
        }
        restoreLicense()
        // Scratch and test runs (GMF_HOME) must never touch the real agent configs.
        if ProcessInfo.processInfo.environment["GMF_HOME"]?.isEmpty ?? true, gmfPath.hasPrefix("/") { connector.refreshPaths() }
        refreshAgents()
        scanAgents()
        writeStoreSettings()
        refreshImageCount()
        reload()
        restoreConversation()
        watch()
        PostReminders.shared.start(model: self)
        moveMorningSwitch()
        research.onChange = { [weak self] in self?.accountsTick += 1 }
        research.onHandleRead = { [weak self] id in
            guard let self, let a = self.accountStore.account(id), self.accountStore.isConnected(a) else { return }
            self.accountMismatch = AccountMismatch.detect(a)
        }
        if settings.onboarded { research.startTrendRefresh { [weak self] in self?.trendTopic ?? "" } }
    }

    /// The niche in a few words: the first sentence of the brief.
    var trendTopic: String { String(brief.about.split(separator: ".").first ?? "").trimmingCharacters(in: .whitespaces) }

    // MARK: Drafts

    func reload() {
        do { drafts = try store.list() } catch { errorMessage = "\(error)" }
        syncReminders()
        enforceServerJobs()
    }

    /// Every change to a draft ends in reload, so this is where a job whose draft is no longer wanted (posted by hand, skipped,
    /// moved back, deleted, unscheduled) comes off the server. See ScheduledJobGuard.
    private func enforceServerJobs() {
        let service = scheduler
        guard !service.vault.jobs().isEmpty else { return }
        Task { await ScheduledJobGuard.enforce(service) }
    }

    /// Plans made by the agent (schedule_post) live in the draft; the reminder is set here, once the draft is approved.
    private func syncReminders() {
        for d in drafts where d.status == .approved {
            guard let when = d.scheduled, when > Date(), remindedAt[d.id] != when else { continue }
            remindedAt[d.id] = when
            PostReminders.shared.add(d, at: when)
        }
    }

    func draft(_ id: String?) -> Draft? { id.flatMap { id in drafts.first { $0.id == id } } }

    /// One thing the user can undo for a few seconds: an approve or a skip.
    struct UndoAction: Identifiable, Equatable {
        let id = UUID()
        let draftID: String
        let title: String
        let approved: Bool
        let previous: DraftStatus
        var message: String { approved ? "Kept “\(title)”" : "Skipped “\(title)”" }
    }

    private(set) var undo: UndoAction?
    /// Bumped on every undo so Swipe can fix its counter.
    private(set) var undoTick = 0
    private var undoTask: Task<Void, Never>?

    private func offerUndo(_ action: UndoAction) {
        undo = action
        undoTask?.cancel()
        undoTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled, self?.undo?.id == action.id { self?.undo = nil }
        }
    }

    func dismissUndo() {
        undoTask?.cancel()
        undo = nil
    }

    /// Approves a draft that is still waiting (or was skipped). A second call does nothing.
    /// Returns the reason when it failed.
    @discardableResult
    func approve(_ draft: Draft, offerUndo track: Bool = true) -> String? {
        guard let cur = try? store.get(draft.id), cur.status == .waiting || cur.status == .skipped else { return nil }
        var failure: String?
        do {
            try Approver(store: store).approve(draft.id)
            if track { offerUndo(UndoAction(draftID: cur.id, title: cur.title, approved: true, previous: cur.status)) }
        } catch {
            failure = Self.describe(error)
            if track { errorMessage = "Couldn't keep “\(cur.title)”: \(failure ?? "")" }
        }
        reload()
        return failure
    }

    func skip(_ draft: Draft) {
        guard let cur = try? store.get(draft.id), cur.status == .waiting else { return }
        do {
            try store.setStatus(draft.id, .skipped)
            offerUndo(UndoAction(draftID: cur.id, title: cur.title, approved: false, previous: .waiting))
        } catch { errorMessage = "\(error)" }
        reload()
    }

    /// Approves several drafts; one failure does not stop the rest. Says which ones failed.
    func approveAll(_ list: [Draft]) {
        dismissUndo()
        var failed: [String] = []
        for d in list where approve(d, offerUndo: false) != nil { failed.append("“\(d.title)”") }
        if !failed.isEmpty {
            errorMessage = "Kept \(list.count - failed.count) of \(list.count). Couldn't keep \(failed.joined(separator: ", ")). Try those one by one."
        }
    }

    /// Takes back the last approve or skip: the draft waits again, and an approved folder goes to the Trash.
    func undoLast() {
        guard let u = undo else { return }
        dismissUndo()
        do {
            if u.approved {
                try Approver(store: store).unapprove(u.draftID, to: u.previous)
            } else {
                try store.setStatus(u.draftID, .waiting)
            }
        } catch { errorMessage = "Couldn't undo: \(Self.describe(error))" }
        undoTick += 1
        reload()
    }

    static func describe(_ error: Error) -> String {
        if error is StoreError { return "\(error)" }
        return error.localizedDescription
    }

    func delete(_ draft: Draft) {
        PostReminders.shared.remove(draft)
        do { try store.delete(draft.id) } catch { errorMessage = "\(error)" }
        reload()
    }

    func markPosted(_ draft: Draft) {
        do { try store.setStatus(draft.id, .posted) } catch { errorMessage = "\(error)" }
        // Marked posted by hand = posted everywhere: the scheduled job must not run (the guard keeps jobs for partly posted drafts).
        cancelServerJob(draft.id)
        PostReminders.shared.remove(draft)
        reload()
    }

    /// Moves a draft to another list (Library: back to waiting, not posted yet). Going back to waiting also drops the plan.
    func setDraftStatus(_ draft: Draft, _ status: DraftStatus) {
        PostReminders.shared.remove(draft)
        do {
            if status == .waiting || status == .skipped, var d = try? store.get(draft.id), d.scheduled != nil {
                d.scheduled = nil
                try store.save(d)
                cancelServerJob(draft.id)
            }
            try store.setStatus(draft.id, status)
            if status == .approved, let when = try? store.get(draft.id).scheduled, when > Date() { PostReminders.shared.add(draft, at: when) }
        } catch { errorMessage = "\(error)" }
        reload()
    }

    /// Plans a post (or clears the plan with nil) and sets or removes its reminder.
    func schedule(_ draft: Draft, at date: Date?) {
        guard var d = try? store.get(draft.id) else { return }
        d.scheduled = date
        if date == nil { d.scheduleOptions = nil }
        do { try store.save(d) } catch { errorMessage = "\(error)" }
        if let date { PostReminders.shared.add(d, at: date) } else { PostReminders.shared.remove(d) }
        if date == nil { cancelServerJob(draft.id) }
        reload()
    }

    /// Takes the draft's job off the server. If the server cannot be reached the cancel is kept and repeated at every sync.
    func cancelServerJob(_ draftID: String) {
        let service = scheduler
        guard service.vault.job(draftID) != nil else { return }
        Task {
            do { try await service.cancel(draftID: draftID) } catch { errorMessage = "The server could not cancel it yet: \(Redact.error(error)) It will try again." }
            reload()
        }
    }

    /// Looks at the server's jobs and posts the due ones from this Mac. `full` also reads back every open job.
    func scheduleTick(full: Bool) {
        guard !scheduleBusy else { return }
        let service = scheduler
        let autoPost = settings.autoPost
        scheduleBusy = true
        Task {
            defer { scheduleBusy = false }
            // An agent's plan the user has approved since becomes a server job (only with 'Let my agent post' on).
            await service.createAgentJobs(autoPost: autoPost)
            let posted = await service.runDue()
            if full { await service.sync() }
            reload()
            if !posted.isEmpty { postNotice = posted.joined(separator: "\n") }
        }
    }

    /// On launch, on wake and every half minute while open (every tenth tick also reads back the server).
    func startScheduleSync() {
        guard scheduleTimer == nil else { return }
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduleTicks += 1
                self.scheduleTick(full: self.scheduleTicks % 10 == 0)
                if self.scheduleTicks % 20 == 0 { self.refreshStats(onOpen: false) }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleTick(full: true) }
        }
        scheduleTick(full: true)
        refreshStats(onOpen: false)
    }

    /// Plans a post from the Schedule sheet: time plus account, mode and visibility. Hands it to the server when it can.
    func schedule(_ draft: Draft, at date: Date, options: ScheduleOptions) {
        // Picking a time in the Schedule sheet is the user's decision to post it: the draft is kept (approved) first.
        approve(draft, offerUndo: false)
        // If approving failed, don't create a job the guard would cancel straight away.
        guard var d = try? store.get(draft.id), d.status == .approved else { return }
        var o = options
        let platform = accountStore.account(o.accountID)?.platform
        let service = scheduler
        o.offMac = platform.map { service.supports($0) } ?? false
        d.scheduled = date
        d.scheduleOptions = o
        d.serverNote = nil
        if let platform { d.platforms = [platform.label] }
        do { try store.save(d) } catch { errorMessage = "\(error)" }
        if d.status == .approved { PostReminders.shared.add(d, at: date) }
        let id = d.id
        // Editing is cancel + a new job. Where the server cannot take it the reminder on this Mac stays, with no badge.
        Task {
            if o.offMac {
                do { try await service.submit(draftID: id, at: date, options: o) } catch { await serverRefused(id, error) }
            } else {
                try? await service.cancel(draftID: id)
            }
            reload()
        }
        reload()
    }

    private func serverRefused(_ id: String, _ error: Error) async {
        let line = Redact.error(error)
        if var d = try? store.get(id) {
            d.scheduleOptions?.offMac = false
            d.serverNote = line
            try? store.save(d)
        }
        if case ScheduleError.unreachable = error { return }
        errorMessage = line
    }

    func setStats(_ draft: Draft, _ stats: PostStats?) {
        guard var d = try? store.get(draft.id) else { return }
        d.stats = stats
        do { try store.save(d) } catch { errorMessage = "\(error)" }
        reload()
    }

    func copyCaption(_ draft: Draft) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(draft.caption, forType: .string)
    }

    /// A reminder was clicked: caption on the clipboard, folder in Finder, Calendar on screen.
    /// Settings › Feedback (menus and the menu bar come here).
    func openFeedback() {
        guard canEnter else { return }
        settingsPane = .feedback
        screen = .settings
    }

    func openReminder(_ id: String?) {
        if let d = draft(id) {
            copyCaption(d)
            showFolder(d)
        }
        screen = .calendar
        NSApp.activate()
    }

    func setCaption(_ draft: Draft, _ caption: String) {
        guard let current = try? store.get(draft.id), current.caption != caption else { return }
        var d = current
        d.caption = caption
        do {
            try store.save(d)
            // An approved draft's folder keeps its caption.txt in step.
            if d.status == .approved { try Approver(store: store).reexport(d.id) }
        } catch { errorMessage = "\(error)" }
        reload()
    }

    func setPlatforms(_ draft: Draft, _ platforms: [String]) {
        guard var d = try? store.get(draft.id) else { return }
        d.platforms = platforms
        do { try store.save(d) } catch { errorMessage = "\(error)" }
        reload()
    }

    /// Applies one style to every slide of the draft.
    func setStyle(_ draft: Draft, _ style: SlideStyle) {
        guard var d = try? store.get(draft.id) else { return }
        for i in d.slides.indices { d.slides[i].style = style }
        save(d)
    }

    func save(_ draft: Draft) {
        do { try store.update(draft) } catch { errorMessage = "\(error)" }
        reload()
    }

    /// Saves the editor's changes on top of the draft as it is now (newer caption, remix and
    /// images are kept): only slides that differ from `original` are applied. An approved
    /// draft's folder is refreshed in place. Returns false when it could not save.
    @discardableResult
    func saveEdits(_ id: String, original: [Slide], edited: [Slide]) -> Bool {
        guard var fresh = try? store.get(id) else { errorMessage = "This post is gone."; return false }
        var changed = false
        if edited.count != original.count || fresh.slides.count != original.count {
            // Slides were added, removed or reordered: the editor's list is the new truth.
            fresh.slides = edited
            fresh.remix = nil
            changed = true
        } else {
            for i in edited.indices where edited[i] != original[i] {
                fresh.slides[i] = edited[i]
                changed = true
            }
        }
        guard changed else { return true }
        do {
            try store.update(fresh)
            if fresh.status == .approved { try Approver(store: store).reexport(id) }
        } catch {
            errorMessage = "Couldn't save: \(Self.describe(error))"
            reload()
            return false
        }
        reload()
        return true
    }

    func slideURL(_ draft: Draft, _ index: Int) -> URL { store.slidePNG(draftID: draft.id, index: index) }
    /// Where the approved slides were exported: the stored path, else the name worked out from the title.
    func approvedFolder(_ draft: Draft) -> URL {
        let approver = Approver(store: store)
        if let url = approver.exportedFolder(for: draft) { return url }
        if let path = draft.approvedFolderPath, !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        return approver.folderURL(for: draft)
    }

    /// Shows the approved folder in Finder, or says it is gone.
    func showFolder(_ draft: Draft) {
        let url = approvedFolder(draft)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            errorMessage = "The folder for \"\(draft.title)\" is not at \((url.path as NSString).abbreviatingWithTildeInPath) any more. Moved or deleted? Move the post back to To swipe and keep it again to save its pictures again."
        }
    }

    func sourcePath(_ draft: Draft, _ slide: Slide) -> String {
        slide.imagePath.hasPrefix("/") ? slide.imagePath : store.folder(for: draft.id).appendingPathComponent(slide.imagePath).path
    }

    func openEditor(_ draft: Draft, slide: Int = 0) {
        if screen != .edit { editReturn = screen }
        editDraftID = draft.id
        editSlide = slide
        screen = .edit
    }

    /// Reloads when the cli adds or changes a draft folder.
    /// Watches the whole drafts tree (FSEvents, recursive), so an agent editing a slide or caption
    /// inside a draft's folder shows up on screen right away, not only new or deleted drafts.
    private func watch() {
        try? FileManager.default.createDirectory(at: store.draftsFolder, withIntermediateDirectories: true)
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let me = Unmanaged<AppModel>.fromOpaque(info).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { me.scheduleReload() } }
        }
        guard let stream = FSEventStreamCreate(nil, cb, &ctx, [store.draftsFolder.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        eventStream = stream
    }

    private func scheduleReload() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { self?.reload() }
        }
    }

    // MARK: Brief

    /// Saves the brief to the active account's feed (to brief.json before there is an account).
    func saveBrief() {
        do {
            guard let a = accountStore.activeAccount(), a.id == briefAccountID else { try brief.save(to: store.root); return }
            var feed = accountStore.feed(a.id)
            var changed = feed
            changed.apply(brief)
            if changed != feed { feed = changed; try accountStore.setFeed(feed, for: a.id) }
        } catch { errorMessage = "\(error)" }
    }

    /// The first account gets the app-wide words; when the active account changes, the brief and the pictures follow it.
    private func syncFeed() {
        accountStore.migrateFeeds(legacy: AccountFeed.legacy(root: store.root, imageFolderPath: settings.imageFolderPath, imageFolderBookmark: settings.imageFolderBookmark))
        moveMorningSwitch()
        guard accountStore.activeAccount()?.id != briefAccountID else { return }
        loadBrief()
        writeStoreSettings()
        refreshImageCount()
    }

    /// Saves one account's whole feed (the new-account sheet) and shows it if that is the active account.
    func saveFeed(_ feed: AccountFeed, for id: String) {
        do { try accountStore.setFeed(feed, for: id) } catch { errorMessage = "\(error)"; return }
        if accountStore.activeAccount()?.id == id { loadBrief() }
        accountsTick += 1
        writeStoreSettings()
        refreshImageCount()
    }

    /// Reads the active account's feed into `brief`.
    func loadBrief() {
        let active = accountStore.activeAccount()
        briefAccountID = active?.id
        brief = active.map { accountStore.feed($0.id).brief(for: $0) } ?? FeedBrief.load(from: store.root) ?? FeedBrief()
    }

    /// The app-wide "Make posts every morning" switch becomes the active account's switch, once.
    private func moveMorningSwitch() {
        guard settings.morningDrafts, let a = accountStore.activeAccount(), accountStore.config().feeds[a.id] != nil else { return }
        var feed = accountStore.feed(a.id)
        feed.morningPosts = true
        feed.lastMorningRun = feed.lastMorningRun ?? settings.lastMorningRun
        try? accountStore.setFeed(feed, for: a.id)
        settings.morningDrafts = false
    }

    // MARK: Agents

    func refreshAgents() {
        for a in Agent.allCases { agentStatus[a] = AgentDetector.status(a) }
    }

    /// Reads each runnable agent's version once (`--version`), off the main thread.
    func loadVersions() {
        for a in runnableAgents where agentVersion[a] == nil {
            guard let exe = status(a).executable else { continue }
            Task {
                let v = await Task.detached { AgentLauncher.version(exe) }.value
                guard let v else { return }
                agentVersion[a] = v
            }
        }
    }

    /// The one plain line for an agent that is too old; nil when it is fine.
    func updateLine(_ agent: Agent) -> String? {
        agentOld.contains(agent) ? AgentCompat.updateLine(agent, version: agentVersion[agent]) : nil
    }

    private func noteExit(_ agent: Agent, error: String?) {
        guard let error, error.hasSuffix("is old. Update it for the best results.") else { return }
        agentOld.insert(agent)
    }

    func status(_ agent: Agent) -> AgentFound { agentStatus[agent] ?? AgentFound(executable: nil, hasConfig: false) }

    /// Agents GrowMyFeed can start itself.
    var runnableAgents: [Agent] { Agent.allCases.filter { $0.canRunHeadless && status($0).executable != nil } }

    /// Claude's desktop app is installed but no claude or codex command was found.
    var onlyClaudeApp: Bool {
        FileManager.default.fileExists(atPath: "/Applications/Claude.app") && !Agent.allCases.contains { $0.canRunHeadless && status($0).executable != nil }
    }

    /// What one agent row says in plain words.
    func agentState(_ agent: Agent) -> AgentState {
        let found = status(agent)
        guard found.installed else { return .notInstalled }
        if !agent.canRunHeadless { return .ownApp }
        guard found.executable != nil else { return .notInstalled }
        switch agentCheck[agent] {
        case .ready: return .ready
        case .checking: return .checking
        case .failed: return .needsSignIn
        case nil: return .unchecked
        }
    }

    var readyAgents: [Agent] { Agent.allCases.filter { agentState($0) == .ready } }

    /// The agent shown in the sidebar chip: one that works, else the first one found.
    var activeAgent: Agent? {
        readyAgents.first ?? Agent.allCases.first { agentState($0) == .needsSignIn }
            ?? Agent.allCases.first { status($0).installed }
    }

    /// Second half of the sidebar chip, e.g. "ready".
    var chipDetail: String {
        if case .running = runState { return "working…" }
        guard let a = activeAgent else { return "not set up" }
        switch agentState(a) {
        case .needsSignIn: return needsSignIn(a) ? "needs sign-in" : "check failed"
        case .checking: return "checking…"
        case .unchecked: return "not checked yet"
        default: return "ready"
        }
    }

    /// The real error of the last failed check, nil when the check did not fail.
    func checkError(_ agent: Agent) -> String? {
        if case .failed(let e) = agentCheck[agent] { return e }
        return nil
    }

    /// Whether an error message is about being signed out.
    static func looksLikeAuth(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["sign in", "sign-in", "signin", "log in", "login", "logged in", "not logged", "unauthorized", "401",
                "authenticat", "api key", "credential", "oauth", "token", "expired", "/login"].contains { t.contains($0) }
    }

    /// True only when the last check failed with something that looks like a missing sign-in.
    func needsSignIn(_ agent: Agent) -> Bool {
        guard let e = checkError(agent) else { return false }
        return Self.looksLikeAuth(e)
    }

    /// Opens Terminal with the agent's own sign-in command.
    func signIn(_ agent: Agent) {
        guard let cmd = agent.signInCommand, let exe = status(agent).executable else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("GrowMyFeed-sign-in-\(agent.rawValue).command")
        let script = "#!/bin/zsh\n\"\(exe.path)\" \(cmd.split(separator: " ").dropFirst().joined(separator: " "))\necho\necho \"All set. You can close this window and go back to GrowMyFeed.\"\n"
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                    configuration: NSWorkspace.OpenConfiguration())
        } catch { errorMessage = "\(error.localizedDescription)" }
    }

    /// Tests again the agents that failed or were never tested, e.g. when the app comes back to the front.
    /// An agent is not retested within a minute of its last test.
    func recheckSignedOut() {
        for a in runnableAgents {
            if let last = lastCheckStart[a], Date().timeIntervalSince(last) < 60 { continue }
            switch agentCheck[a] {
            case nil, .failed: checkAgent(a)
            default: break
            }
        }
    }

    /// Finds the agents again, using the login shell's PATH, then checks the runnable ones.
    func scanAgents(check: Bool = false) {
        Task {
            await Task.detached { AgentDetector.loadLoginPATH() }.value
            refreshAgents()
            loadVersions()
            if !runnableAgents.contains(askAgent), let first = runnableAgents.first { askAgent = first }
            if check { for a in runnableAgents where agentCheck[a] == nil { checkAgent(a) } }
        }
    }

    /// A tiny test turn: the agent calls get_brief, which proves it starts and is signed in.
    /// Gives up after 30 seconds, so the check can never stay on "Checking…".
    func checkAgent(_ agent: Agent, force: Bool = false) {
        guard let exe = status(agent).executable else { return }
        // A check is a real agent turn (it uses the user's plan): trust a pass from the last 24 hours.
        let key = "agentReadyAt.\(agent.rawValue)"
        if !force, let at = UserDefaults.standard.object(forKey: key) as? Date, Date().timeIntervalSince(at) < 86_400 {
            agentCheck[agent] = .ready
            return
        }
        let token = (checkTokens[agent] ?? 0) + 1
        checkTokens[agent] = token
        lastCheckStart[agent] = Date()
        agentCheck[agent] = .checking
        do {
            let proc = try AgentLauncher.launch(agent: agent, exe: exe, gmf: gmfPath, storeRoot: store.root,
                                     prompt: "Call get_brief, then reply with the single word ready.",
                                     system: AgentLauncher.systemPrompt(brief: brief),
                                     onLine: { _ in },
                                     onExit: { code, error in
                Task { @MainActor [weak self] in
                    guard let self, self.checkTokens[agent] == token, self.agentCheck[agent] == .checking else { return }
                    self.noteExit(agent, error: error)
                    let ok = code == 0 && error == nil
                    self.agentCheck[agent] = ok ? .ready : .failed(error ?? "The check ended with an error (code \(code)).")
                    UserDefaults.standard.set(ok ? Date() : nil, forKey: key)
                }
            })
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard let self, self.checkTokens[agent] == token, self.agentCheck[agent] == .checking else { return }
                if proc.isRunning { proc.terminate() }
                self.agentCheck[agent] = .failed("\(agent.name) did not answer within 30 seconds.")
            }
        } catch {
            agentCheck[agent] = .failed(error.localizedDescription)
        }
    }

    // MARK: Morning drafts

    /// Starts the once-a-minute look at the clock for "Make drafts every morning". Safe to call again.
    func startMorningDrafts() {
        guard morningTimer == nil else { return }
        morningTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.morningTick() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.morningTick() }
        }
        morningTick()
    }

    /// Runs the morning request once per day and account, from 07:30, without changing screens. One account per tick.
    func morningTick(now: Date = Date()) {
        guard canEnter, canRunAgent else { return }
        if case .running = runState { return }
        for a in connectedAccounts {
            var feed = accountStore.feed(a.id)
            guard feed.morningPosts, MorningSchedule.isDue(now: now, lastRun: feed.lastMorningRun) else { continue }
            feed.lastMorningRun = now
            try? accountStore.setFeed(feed, for: a.id)
            runAgent("Make 3 posts for my feed.", account: a)
            return
        }
    }

    /// The toggle in Settings, per account. Turning it on after 07:30 starts tomorrow, not right away.
    func setMorningPosts(_ a: Account, _ on: Bool) {
        var feed = accountStore.feed(a.id)
        feed.morningPosts = on
        if on, MorningSchedule.isDue(now: Date(), lastRun: feed.lastMorningRun) { feed.lastMorningRun = Date() }
        do { try accountStore.setFeed(feed, for: a.id) } catch { errorMessage = "\(error)" }
        accountsTick += 1
    }

    func morningPosts(_ a: Account) -> Bool { _ = accountsTick; return accountStore.feed(a.id).morningPosts }

    // MARK: Notifications

    /// Reads whether macOS lets GrowMyFeed show reminders.
    func refreshNotificationStatus() {
        Task { notificationsDenied = await PostReminders.isDenied() }
    }

    func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    // MARK: Also use in my own agent (writes the agent's config, with a backup)

    func isConnectedToOwn(_ agent: Agent) -> Bool { connector.status(agent).connected }

    func setConnectedToOwn(_ agent: Agent, _ on: Bool) {
        do {
            if on { try connector.connect(agent) } else { try connector.disconnect(agent) }
        } catch { errorMessage = "\(error)" }
        connectTick += 1
    }

    // MARK: Images

    /// The account whose feed and pictures the app shows: the active one. nil before the first account.
    var feedAccount: Account? { _ = accountsTick; return accountStore.activeAccount() }

    /// The photo folder of the active account's feed (the app-wide one before there is an account).
    var imageFolderPath: String? {
        feedAccount.map { accountStore.feed($0.id).imageFolderPath } ?? settings.imageFolderPath
    }

    private var imageFolderBookmark: Data? {
        feedAccount.map { accountStore.feed($0.id).imageFolderBookmark } ?? settings.imageFolderBookmark
    }

    var imageFolderURL: URL? {
        if let data = imageFolderBookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) {
                // One open access at a time: reuse it for the same folder, release the old one for a new folder.
                if accessedImageFolder?.path != url.path {
                    accessedImageFolder?.stopAccessingSecurityScopedResource()
                    accessedImageFolder = url.startAccessingSecurityScopedResource() ? url : nil
                }
                return url
            }
        }
        return imageFolderPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Last path component, e.g. "Tea photos".
    var imageFolderName: String { imageFolderPath.map { ($0 as NSString).lastPathComponent } ?? "" }

    var imageFolderLabel: String {
        guard let p = imageFolderPath else { return "No folder chosen" }
        return (p as NSString).abbreviatingWithTildeInPath
    }

    func pickImageFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Pick the folder your slides should take pictures from."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setImageFolder(url)
    }

    func setImageFolder(_ url: URL) {
        let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        if let a = accountStore.activeAccount() {
            var feed = accountStore.feed(a.id)
            feed.imageFolderPath = url.path
            feed.imageFolderBookmark = bookmark
            do { try accountStore.setFeed(feed, for: a.id) } catch { errorMessage = "\(error)" }
            accountsTick += 1
        } else {
            settings.imageFolderPath = url.path
            settings.imageFolderBookmark = bookmark
        }
        writeStoreSettings()
        refreshImageCount()
    }

    /// settings.json in the store root: the folder the agent's find_images tool reads from.
    func writeStoreSettings() {
        var json: [String: Any] = ["imageFolder": imageFolderPath ?? "", "pinterest": settings.pinterest, "redraw": settings.redraw, "autoApprove": settings.autoApprove, "autoPost": settings.autoPost, "licensed": license.isActivated || !settings.onboarded]
        if let server = storeSettingsServer() { json["server"] = server }
        if let key = settings.licenseKey, license.isActivated {
            json["licenseKey"] = key
            if let instance = settings.licenseInstanceID { json["licenseInstance"] = instance }
        }
        try? FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted])
            .write(to: store.root.appendingPathComponent("settings.json"), options: .atomic)
    }

    /// The test override for the server address in settings.json, kept when the file is rewritten.
    private func storeSettingsServer() -> String? {
        (try? Data(contentsOf: store.root.appendingPathComponent("settings.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["server"] as? String
    }

    func setAutoApprove(_ on: Bool) {
        settings.autoApprove = on
        writeStoreSettings()
    }

    func setRedraw(_ on: Bool) {
        settings.redraw = on
        writeStoreSettings()
    }

    /// Bumped when the OpenAI key changes so Settings re-reads it.
    private(set) var keyTick = 0
    var hasOpenAIKey: Bool { _ = keyTick; return ImageRedraw.apiKey(storeRoot: store.root) != nil }

    func setOpenAIKey(_ key: String?) {
        do { try ImageRedraw.saveKey(key?.trimmingCharacters(in: .whitespacesAndNewlines), storeRoot: store.root) }
        catch { errorMessage = "Couldn't save the key: \(error.localizedDescription)" }
        keyTick += 1
    }

    func setPinterest(_ on: Bool) {
        settings.pinterest = on
        writeStoreSettings()
    }

    func refreshImageCount() {
        guard let url = imageFolderURL else { imageCount = nil; return }
        Task {
            let n = await Task.detached { Thumbs.files(in: url, limit: 5000).count }.value
            imageCount = n
        }
    }

    // MARK: License

    /// Trusts what is stored (so the app opens offline), then asks the server at most once a day.
    private func restoreLicense() {
        if !settings.pendingReleases.isEmpty { Task { await flushPendingReleases() } }
        guard let key = settings.licenseKey, let id = settings.licenseInstanceID else { return }
        license = .activated(key: key, macs: [LicensedMac(id: id, name: Host.current().localizedName ?? "This Mac", isThisMac: true)])
        guard LicenseRecheck.isDue(lastValid: settings.licenseCheckedAt, now: Date()) else { return }
        Task { await licenseHousekeeping() }
    }

    /// Hourly and on wake from the app: retries stuck seat releases and the daily check.
    func licenseHousekeeping(now: Date = Date()) async {
        await flushPendingReleases()
        if LicenseRecheck.isDue(lastValid: settings.licenseCheckedAt, now: now) { await recheckLicense(now: now) }
    }

    func recheckLicense(now: Date = Date()) async {
        guard let key = settings.licenseKey, let id = settings.licenseInstanceID else { return }
        let expired: Bool
        switch license {
        case .activated: expired = false
        case .offline: expired = true
        default: return
        }
        let check = await licenseService.validate(key: key, instanceID: id)
        switch LicenseRecheck.outcome(check, lastValid: settings.licenseCheckedAt, now: now) {
        case .confirmed:
            settings.licenseCheckedAt = now
            if expired {
                license = .activated(key: key, macs: [LicensedMac(id: id, name: Host.current().localizedName ?? "This Mac", isThisMac: true)])
                writeStoreSettings()
            }
        case .offlineKeep: break
        // The instance id stays, so a later check or a fresh activation can still free this seat.
        case .revoked: setLicenseState(.wrongKey(key: key))
        case .offlineExpired: setLicenseState(.offline(key: key))
        }
    }

    private func setLicenseState(_ state: LicenseState) {
        license = state
        writeStoreSettings()
    }

    private func release(key: String, id: String) async {
        if await licenseService.release(key: key, instanceID: id) { return }
        let entry = key + "\t" + id
        if !settings.pendingReleases.contains(entry) { settings.pendingReleases.append(entry) }
    }

    func flushPendingReleases() async {
        for entry in settings.pendingReleases {
            let parts = entry.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { settings.pendingReleases.removeAll { $0 == entry }; continue }
            if await licenseService.release(key: parts[0], instanceID: parts[1]) { settings.pendingReleases.removeAll { $0 == entry } }
        }
    }

    private func adopt(_ state: LicenseState) {
        license = state
        if case .activated(let k, let macs) = state, let me = macs.first(where: \.isThisMac) {
            settings.licenseKey = k
            settings.licenseInstanceID = me.id
            settings.licenseCheckedAt = Date()
        }
        writeStoreSettings()
    }

    func activate(key: String) {
        guard !licenseBusy else { return }
        licenseBusy = true
        Task {
            // A seat this Mac still holds under an earlier activation is freed first, so it is never stranded.
            if let oldKey = settings.licenseKey, let oldID = settings.licenseInstanceID {
                await release(key: oldKey, id: oldID)
                settings.licenseInstanceID = nil
                settings.licenseCheckedAt = nil
            }
            adopt(await licenseService.activate(key: key))
            licenseBusy = false
        }
    }

    func deactivateOther(_ mac: LicensedMac) {
        guard case .tooManyMacs(let key, _) = license, !licenseBusy else { return }
        licenseBusy = true
        Task {
            adopt(await licenseService.deactivate(macID: mac.id, forKey: key))
            licenseBusy = false
        }
    }

    /// During onboarding, after the brief: the agent makes 2 real drafts in the background,
    /// so "First swipe" shows the user's own posts instead of samples.
    func startFirstDrafts() {
        guard canRunAgent, !isRunning, waiting.isEmpty else { return }
        runAgent("Make 2 posts for my feed. They are my first drafts in GrowMyFeed, so make them strong and clearly on-brand.")
    }

    /// Remaking Pinterest pictures needs Codex (from the ChatGPT app) or the user's OpenAI key. Claude can't make images.
    var canRemakeImages: Bool { _ = keyTick; return CodexRedraw.find() != nil || hasOpenAIKey }

    /// The app opens only after onboarding and with an active license.
    var canEnter: Bool { settings.onboarded && license.isActivated }

    func clearLicense() {
        if case .activated(let key, _) = license, let id = settings.licenseInstanceID {
            Task { await release(key: key, id: id) }
        }
        license = .none
        settings.licenseKey = nil
        settings.licenseInstanceID = nil
        settings.licenseCheckedAt = nil
        writeStoreSettings()
    }

    // MARK: Run the agent

    func buildPrompt(_ ask: String) -> String {
        "\(ask)\n\n\(AgentLauncher.systemPrompt(brief: brief))"
    }

    var canRunAgent: Bool { status(askAgent).executable != nil && askAgent.canRunHeadless }

    var isRunning: Bool { if case .running = runState { true } else { false } }

    /// After a run, a new message is a follow-up: tell the agent what came before.
    func withContext(_ text: String) -> String {
        let made = runDrafts
        guard !runPrompt.isEmpty, !made.isEmpty else { return text }
        let list = made.map { "\($0.id) (\"\($0.title)\")" }.joined(separator: ", ")
        return "\(text)\n\n(Follow-up. Earlier I asked: \"\(runPrompt)\". You made: \(list). If I'm asking for changes, read those with get_draft and make new versions.)"
    }

    /// A new message from the user (Magic or the notch): sent with context, shown as typed.
    /// A message typed while the agent works: sent as soon as the run ends (Stop drops it).
    private(set) var queued: String?

    func queue(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        queued = t.isEmpty ? nil : t
    }

    func cancelQueued() { queued = nil }

    private func sendQueued() {
        guard let q = queued else { return }
        queued = nil
        if runCancelled { return }
        send(q)
    }

    func send(_ text: String, count: Int = 1) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        runAgent(withContext(t), shown: t, count: count)
    }

    /// True while a request for several posts is running.
    var batchRunning: Bool { isRunning && runCount > 1 }

    /// Posts made so far in the running batch.
    var batchMade: Int { min(runDrafts.count, runCount) }

    /// "Making 7 of 10" while a batch runs.
    var batchProgress: String? { batchRunning ? BatchRun.progress(made: batchMade, of: runCount) : nil }

    /// Runs the last message again. A run that made nothing is replaced instead of piling up as a past turn.
    func retryRun() {
        let t = runPrompt
        guard !t.isEmpty else { return }
        runAgent(withContext(t), shown: t, retry: true, count: runCount)
    }

    var runProblem: RunProblem {
        let text = runLog.suffix(6).map { $0.text.lowercased() }.joined(separator: " ")
        if text.contains("could not be found") || text.contains("no such file") { return .missing }
        if text.contains("login") || text.contains("log in") || text.contains("sign in") || text.contains("unauthorized") || text.contains("401") || text.contains("api key") { return .signIn }
        if text.contains("rate limit") || text.contains("usage limit") || text.contains("429") || text.contains("overloaded") { return .limit }
        return .other
    }

    /// One plain sentence for why the last run failed.
    var runProblemText: String {
        switch runProblem {
        case .signIn: "\(askAgent.name) needs you to sign in again."
        case .limit: "\(askAgent.name) hit its usage limit. Try again in a little while."
        case .missing: "\(askAgent.name) is not installed on this Mac any more."
        case .other: runLog.last.map { String($0.text.prefix(120)) } ?? "Something went wrong."
        }
    }

    /// Runs the chosen agent once for this message, in the background. Drafts arrive through the folder watch.
    /// `shown` is what the transcript shows as the user's message when the agent got extra context.
    func runAgent(_ ask: String, shown: String? = nil, retry: Bool = false, count: Int = 1, account: Account? = nil) {
        if case .running = runState { return }
        let ask = ask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ask.isEmpty else { return }
        // A run for a named account reads that account's feed; the others read the active account's.
        let runBrief = account.map { accountStore.feed($0.id).brief(for: $0) } ?? brief
        let count = BatchRun.clamp(count)
        runCount = count
        batchSummary = nil
        if !(retry && runDrafts.isEmpty) { archiveTurn() }
        runPrompt = shown ?? ask
        runCancelled = false
        runTimeout?.cancel()
        guard canRunAgent, let exe = status(askAgent).executable else {
            runLog = []
            runStarted = Date()
            runState = .finished(ok: false)
            append("\(askAgent.name) could not be found on this Mac.")
            saveConversation()
            return
        }
        runLog = []
        runStarted = Date()
        runState = .running(since: Date())
        let agent = askAgent
        append("Started \(agent.label)")
        saveConversation()
        runTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(BatchRun.timeout(count: count)))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.append("Stopped: the run took too long.")
            self.process?.terminate()
        }
        runSlowHint?.cancel()
        runSlowHint = Task { [weak self] in
            try? await Task.sleep(for: .seconds(AgentCompat.slowAfter))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.append(AgentCompat.slowLine)
        }
        do {
            process = try AgentLauncher.launch(
                agent: agent, exe: exe, gmf: gmfPath, storeRoot: store.root,
                prompt: BatchRun.prompt(ask, count: count), system: AgentLauncher.systemPrompt(brief: runBrief, account: account),
                onLine: { [weak self] line in Task { @MainActor in self?.append(line) } },
                onExit: { [weak self] code, error in
                    Task { @MainActor in
                        if let error, !error.isEmpty { self?.append(error) }
                        self?.runTimeout?.cancel()
                        self?.runSlowHint?.cancel()
                        self?.noteExit(agent, error: error)
                        self?.finishBatch(error: error)
                        self?.runState = .finished(ok: code == 0 && error == nil)
                        self?.process = nil
                        self?.saveConversation()
                        self?.reload()
                        self?.sendQueued()
                    }
                })
        } catch {
            runTimeout?.cancel()
            runSlowHint?.cancel()
            runState = .finished(ok: false)
            append(error.localizedDescription)
            saveConversation()
        }
    }

    /// After a batch: one summary line in the transcript and a notification, so leaving the screen is fine.
    private func finishBatch(error: String?) {
        reload()
        let made = runDrafts.count
        guard let line = BatchRun.summary(made: made, of: runCount, cancelled: runCancelled, reason: error ?? runLog.last?.text) else { return }
        batchSummary = line
        append(line)
        PostReminders.shared.notify(title: "Your posts are ready", body: line)
    }

    private var runTimeout: Task<Void, Never>?
    private var runSlowHint: Task<Void, Never>?
    private var lastConversationSave = Date.distantPast

    /// Moves the finished run into pastTurns before a new one starts.
    private func archiveTurn() {
        guard !runPrompt.isEmpty, let started = runStarted else { return }
        var ok = false
        if case .finished(let o) = runState { ok = o }
        let reason = !ok && !runCancelled ? runLog.last.map { String($0.text.prefix(200)) } : nil
        pastTurns.append(PastTurn(prompt: runPrompt, log: runLog, started: started, ended: Date(), ok: ok, cancelled: runCancelled, error: reason))
        if pastTurns.count > 20 { pastTurns.removeFirst(pastTurns.count - 20) }
    }

    /// Drafts a past turn made.
    func drafts(of turn: PastTurn) -> [Draft] {
        drafts.filter { $0.created >= turn.started.addingTimeInterval(-1) && $0.created < turn.ended }
    }

    func cancelRun() {
        guard process != nil else { return }
        runCancelled = true
        process?.terminate()
    }

    // MARK: Magic chats
    // Every chat is a file under magic/<uuid>.json. One run at a time: while the agent works the chat stays put,
    // and the Chats list shows which chat is live.

    private var chats: ChatStore { ChatStore(root: store.root) }

    /// The chat that has a run going, if any.
    var liveChatID: String? { isRunning ? chatID : nil }

    func chatSummaries() -> [ChatSummary] {
        chats.summaries(draftDates: drafts.map(\.created))
    }

    /// Starts a fresh chat and keeps the old one. Does nothing while a run is going.
    func newConversation() {
        if case .running = runState { return }
        resetChat(to: ChatStore.newID())
    }

    func openChat(_ id: String) {
        if case .running = runState { return }
        guard id != chatID, let saved = chats.load(id) else { return }
        apply(saved, id: id)
        queued = nil
    }

    func renameChat(_ id: String, to title: String) {
        chats.rename(id, to: title)
        if id == chatID { chatTitle = chats.load(id)?.title }
        chatsTick += 1
    }

    /// Deletes a chat (its drafts stay). The chat with a run going can't be deleted.
    func deleteChat(_ id: String) {
        if id == liveChatID { return }
        chats.delete(id)
        if id == chatID { resetChat(to: ChatStore.newID()) }
        chatsTick += 1
    }

    private func resetChat(to id: String) {
        chatID = id
        chatTitle = nil
        chatCreated = Date()
        chatUpdated = Date()
        runLog = []
        runStarted = nil
        runPrompt = ""
        runCancelled = false
        runState = .idle
        pastTurns = []
        queued = nil
        chatsTick += 1
    }

    private func apply(_ saved: SavedChat, id: String) {
        chatID = id
        chatTitle = saved.title
        chatCreated = saved.created ?? saved.started ?? Date()
        chatUpdated = saved.updated ?? Date()
        runPrompt = saved.prompt
        runLog = saved.log
        runStarted = saved.started
        runCancelled = saved.cancelled
        pastTurns = saved.past ?? []
        if let ok = saved.ok {
            runState = .finished(ok: ok)
        } else {
            // The app quit mid-run; the agent process is gone.
            runCancelled = true
            runState = .finished(ok: false)
            append("Stopped when GrowMyFeed quit.")
            saveConversation()
        }
    }

    private func saveConversation() {
        if runPrompt.isEmpty && runLog.isEmpty && pastTurns.isEmpty {
            chats.delete(chatID)
            return
        }
        var ok: Bool?
        if case .finished(let o) = runState { ok = o }
        chatUpdated = Date()
        let saved = SavedChat(id: chatID, title: chatTitle, created: chatCreated, updated: chatUpdated, prompt: runPrompt, log: runLog,
                              started: runStarted, ok: ok, cancelled: runCancelled, past: pastTurns)
        chats.save(saved, id: chatID)
        chatsTick += 1
    }

    /// On launch: move the old magic.json into the chats, then open the chat used last.
    private func restoreConversation() {
        if chats.ids().isEmpty { chats.migrateLegacy() }
        guard let id = chats.ids().first, let saved = chats.load(id) else { return }
        apply(saved, id: id)
    }

    func makeDraftsNow() {
        runAgent("Make 3 posts for my feed.", count: 1)
        screen = .ask
        NSApp.activate()
    }

    /// Drafts made since the current run started.
    var runDrafts: [Draft] {
        guard let start = runStarted else { return [] }
        // A chat that is not running stops at its last save, so older chats don't claim newer drafts.
        let end = isRunning ? Date.distantFuture : chatUpdated.addingTimeInterval(5)
        return drafts.filter { $0.created >= start.addingTimeInterval(-1) && $0.created < end }
    }

    private func append(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        runLog.append(RunLine(id: (runLog.last?.id ?? 0) + 1, text: String(t.prefix(300))))
        if runLog.count > 200 { runLog.removeFirst(runLog.count - 200) }
        // Save while a run goes on (at most every 3 s), so a crash keeps most of the transcript.
        if isRunning, Date().timeIntervalSince(lastConversationSave) > 3 {
            lastConversationSave = Date()
            saveConversation()
        }
    }
}

/// Splits streamed bytes into lines. Fed from a background queue, so it carries its own lock.
final class LineBuffer: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()
    private let onLine: @Sendable (String) -> Void

    init(onLine: @escaping @Sendable (String) -> Void) { self.onLine = onLine }

    func feed(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [String] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            lines.append(String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self))
            buffer = Data(buffer[buffer.index(after: nl)...])
        }
        lock.unlock()
        lines.forEach(onLine)
    }

    func flush() {
        lock.lock()
        let rest = buffer
        buffer = Data()
        lock.unlock()
        if !rest.isEmpty { onLine(String(decoding: rest, as: UTF8.self)) }
    }
}
