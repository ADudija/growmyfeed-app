import AppKit
import SwiftUI

/// A small Ask that lives around the MacBook notch. Collapsed it is black like the
/// notch itself (with a pulse and a count while the agent works); hovering opens a
/// mini Ask with a prompt box, the live step and the newest draft. Screens without
/// a notch get nothing here; the menu bar item covers them.
@MainActor
final class NotchController {
    static let shared = NotchController()

    private var panel: NotchPanel?
    private var monitors: [Any] = []
    private weak var model: AppModel?
    private let state = NotchState()

    static let expandedSize = CGSize(width: 520, height: 300)

    func update(model: AppModel) {
        self.model = model
        if model.settings.showNotch && model.canEnter, let screen = Self.notchScreen() { show(on: screen, model: model) }
        else { hide() }
    }

    static func notchScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 && $0.auxiliaryTopLeftArea != nil }
    }

    private func show(on screen: NSScreen, model: AppModel) {
        let notch = Self.notchRect(screen)
        state.notch = notch.size
        let size = Self.expandedSize
        let frame = NSRect(x: notch.midX - size.width / 2, y: screen.frame.maxY - size.height, width: size.width, height: size.height)
        if panel == nil {
            let p = NotchPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .statusBar + 1
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            p.isMovable = false
            p.ignoresMouseEvents = true
            let host = NSHostingView(rootView: NotchView(state: state).environment(model).preferredColorScheme(.dark))
            host.sizingOptions = []
            p.contentView = host
            panel = p
            startMonitoring()
        }
        panel?.setFrame(frame, display: true)
        panel?.orderFrontRegardless()
    }

    private func hide() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        panel?.orderOut(nil)
        panel = nil
        state.open = false
    }

    /// The notch in screen coordinates, widened a bit so it is easy to hit.
    private static func notchRect(_ screen: NSScreen) -> NSRect {
        let f = screen.frame
        let left = screen.auxiliaryTopLeftArea?.width ?? 0
        let right = screen.auxiliaryTopRightArea?.width ?? 0
        let width = max(160, f.width - left - right)
        let height = max(24, screen.safeAreaInsets.top)
        return NSRect(x: f.minX + left, y: f.maxY - height, width: width, height: height)
    }

    private func startMonitoring() {
        let handler: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: handler) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { handler($0); return $0 }) { monitors.append(l) }
    }

    private func mouseMoved() {
        guard let panel, let screen = Self.notchScreen() else { return }
        let p = NSEvent.mouseLocation
        let notch = Self.notchRect(screen).insetBy(dx: -state.earWidth, dy: 0)
        if !state.open, notch.contains(p) { setOpen(true) }
        else if state.open, !panel.frame.insetBy(dx: -12, dy: -12).contains(p), !state.typing { setOpen(false) }
    }

    /// True while the notch panel is on screen.
    var isShowing: Bool { panel != nil }

    func setOpen(_ open: Bool) {
        guard state.open != open else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { state.open = open }
        panel?.ignoresMouseEvents = !open
        if open { panel?.makeKey() }
    }

    /// Opens for a moment to say a draft is ready.
    func announce(_ title: String) {
        guard panel != nil, !state.open else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { state.announcement = title }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            withAnimation(.easeOut(duration: 0.25)) { self.state.announcement = nil }
        }
    }
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
@Observable
final class NotchState {
    var open = false
    var typing = false
    var announcement: String?
    var notch = CGSize(width: 200, height: 32)
    let earWidth: CGFloat = 70
}

/// Black shape with square top corners that grows out of the notch.
private struct NotchShape: Shape {
    var radius: CGFloat
    var animatableData: CGFloat { get { radius } set { radius = newValue } }
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radius))
        p.addQuadCurve(to: CGPoint(x: r.maxX - radius, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + radius, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - radius), control: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

struct NotchView: View {
    @Environment(AppModel.self) private var model
    let state: NotchState
    @State private var prompt = ""
    @FocusState private var focused: Bool

    private var running: Bool { if case .running = model.runState { true } else { false } }
    private var agent: Agent { model.askAgent }
    /// Ears show beside the notch only when there is something to say.
    /// Ears always show our mark, so the notch is easy to find; the right ear says what's going on.
    private var showEars: Bool { true }
    private var newest: Draft? { model.runDrafts.last(where: { $0.status == .waiting }) ?? model.waiting.first }

    var body: some View {
        let size = currentSize
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                NotchShape(radius: state.open ? 22 : 10).fill(Color.black)
                if state.open { expanded.transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top))) }
                else { collapsed }
            }
            .frame(width: size.width, height: size.height)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: model.runDrafts.count) { old, new in
            if new > old, running, let d = model.runDrafts.last { NotchController.shared.announce(d.title) }
        }
        .onChange(of: focused) { state.typing = focused }
    }

    private var currentSize: CGSize {
        if state.open { return NotchController.expandedSize }
        let n = state.notch
        if state.announcement != nil { return CGSize(width: n.width + 2 * 130, height: n.height + 30) }
        return showEars ? CGSize(width: n.width + 2 * state.earWidth, height: n.height) : n
    }

    // MARK: Collapsed

    private var collapsed: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack { NotchBadge(color: agent.color, pulsing: running, size: 18) }
                    .frame(width: state.earWidth)
                Spacer()
                Group {
                    if running { Text(progressText).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(agent.color) }
                    else if !model.waiting.isEmpty { Text("\(model.waiting.count)").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(Brand.green) }
                    else { Image(systemName: "wand.and.stars").font(.system(size: 11, weight: .semibold)).foregroundStyle(Brand.muted) }
                }
                .frame(width: state.earWidth)
            }
            .frame(height: state.notch.height)
            .opacity(showEars ? 1 : 0)
            if let a = state.announcement {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").foregroundStyle(Brand.green)
                    Text(a).lineLimit(1)
                    Text("is ready").foregroundStyle(Brand.muted)
                }
                .font(.system(size: 12, weight: .semibold))
                .frame(height: 30)
            }
        }
    }

    private var progressText: String {
        let made = model.runDrafts.count
        return made == 0 ? "…" : "\(made) made"
    }

    // MARK: Expanded

    private var expanded: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                NotchBadge(color: agent.color, pulsing: running, size: 22)
                Text(agent.name).font(.system(size: 13, weight: .semibold))
                Text(statusLine).font(.gmfCaption).foregroundStyle(Brand.muted).lineLimit(1)
                Spacer()
                Button { open(.ask) } label: {
                    Label("Open in Magic", systemImage: "arrow.up.left.and.arrow.down.right").font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(Brand.muted).help("See the whole conversation in GrowMyFeed")
            }
            .padding(.top, state.notch.height - 6)

            if failed { failureRow }
            else if !model.runPrompt.isEmpty { miniChat }
            else if let d = newest { draftRow(d) }
            else {
                Text("Ask \(agent.label) for posts. New posts show up here and in Posts.")
                    .font(.gmfCallout).foregroundStyle(Brand.muted).frame(maxWidth: .infinity, minHeight: 60)
            }
            Spacer(minLength: 0)
            promptBar
        }
        .padding(.horizontal, Space.l).padding(.bottom, Space.l)
        .foregroundStyle(Brand.text)
    }

    /// The conversation in small: your message, the agent's latest lines, then the newest draft.
    private var miniChat: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Spacer(minLength: 60)
                        Text(model.runPrompt).font(.system(size: 12)).lineLimit(3)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Brand.surface2))
                    }
                    ForEach(model.runLog.filter { !$0.text.hasPrefix("Started ") }.suffix(5)) { line in
                        let tool = line.text.range(of: #"^[a-z_]+( |$)"#, options: .regularExpression) != nil
                        Text(tool ? AttributedString(line.text) : Markdown.inline(line.text)).font(tool ? .system(size: 11, design: .monospaced) : .system(size: 12))
                            .foregroundStyle(tool ? Brand.muted : Brand.text).lineLimit(tool ? 1 : 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let d = model.runDrafts.last { draftRow(d) }
                    if let q = model.queued {
                        Text("Next: “\(q)” · sends when this run finishes").font(.system(size: 11)).foregroundStyle(Brand.green).lineLimit(1)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
            }
            .scrollIndicators(.never)
            .onChange(of: model.runLog.count) { proxy.scrollTo("end") }
            .onAppear { proxy.scrollTo("end") }
        }
    }

    private var statusLine: String {
        switch model.runState {
        case .idle: return model.waiting.isEmpty ? "ready" : "\(model.waiting.count) to swipe"
        case .running: return model.runLog.last.map { String($0.text.prefix(48)) } ?? "working"
        case .finished(let ok): return model.runCancelled ? "stopped" : ok ? "finished" : "ran into a problem"
        }
    }

    /// The last run failed (not stopped by the user): say why, and offer Magic.
    private var failed: Bool {
        if case .finished(let ok) = model.runState { return !ok && !model.runCancelled }
        return false
    }

    private var failureRow: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.coral)
            Text(model.runProblemText).font(.gmfCallout).lineLimit(3)
            Spacer(minLength: Space.s)
            Button("Open Magic") { open(.ask) }.buttonStyle(.gmf(.secondary))
        }
        .padding(Space.m).frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9).fill(Brand.coral.opacity(0.12)))
    }

    private func draftRow(_ d: Draft) -> some View {
        HStack(alignment: .top, spacing: Space.m) {
            Button { model.openEditor(d); open(nil) } label: {
                SlideGrid(draft: d, columns: min(4, max(1, d.slides.count)), spacing: 4).frame(width: 190)
            }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: Space.s) {
                Text(d.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                if !d.caption.isEmpty { Text(d.caption).font(.system(size: 11)).foregroundStyle(Brand.muted).lineLimit(2) }
                Spacer(minLength: 0)
                HStack(spacing: Space.s) {
                    Button("Skip") { withAnimation { model.skip(d) } }.buttonStyle(.gmf(.secondary))
                    Button("Keep") { withAnimation { model.approve(d) } }.buttonStyle(.gmf(.primary))
                }
            }
        }
        .frame(height: 110)
    }

    private var promptBar: some View {
        HStack(spacing: Space.s) {
            TextField(running ? "Add a message for when it finishes…" : "Ask \(agent.label) to make posts…", text: $prompt)
                .textFieldStyle(.plain).font(.system(size: 13)).focused($focused)
                .onSubmit(send)
                .disabled(!model.canRunAgent)
            let stops = running && prompt.trimmingCharacters(in: .whitespaces).isEmpty
            Button { stops ? model.cancelRun() : send() } label: {
                Image(systemName: stops ? "stop.fill" : running ? "text.badge.plus" : "arrow.up").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(stops ? Brand.text : Brand.onGreen)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(stops ? Brand.surface2 : Brand.green.opacity(prompt.isEmpty ? 0.35 : 1)))
            }
            .buttonStyle(.plain).disabled(!running && (prompt.isEmpty || !model.canRunAgent))
            .help(stops ? "Stop" : running ? "Sends when this run finishes" : "Send")
        }
        .padding(.leading, Space.m).padding(.trailing, 5).frame(height: 36)
        .background(Capsule().fill(Brand.surface2))
        .overlay(Capsule().stroke(running ? agent.color.opacity(0.45) : Brand.line))
    }

    private func send() {
        let p = prompt.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty, model.canRunAgent else { return }
        model.askPrompt = ""
        if running { model.queue(p) } else { model.send(p) }
        prompt = ""
        focused = false
    }

    private func open(_ screen: Screen?) {
        if let screen { model.screen = screen }
        NotchController.shared.setOpen(false)
        NSApp.activate()
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true || $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }
}

private struct NotchBadge: View {
    let color: Color
    let pulsing: Bool
    let size: CGFloat
    var body: some View { AnimatedMark(size: size, working: pulsing) }
}
