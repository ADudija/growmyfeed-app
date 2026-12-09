import SwiftUI

/// One agent with its state in plain words. Used in onboarding and Settings.
struct AgentRow: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    /// Settings adds a Test button for agents that were not checked or are ready.
    var showsTest = false
    @State private var showHowTo = false

    var body: some View {
        let state = model.agentState(agent)
        HStack(spacing: Space.m) {
            Text(agent.initials).font(.gmfBody.weight(.bold)).foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10).fill(agent.color.opacity(state == .notInstalled ? 0.45 : 1)))
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(agent.name).font(.gmfBody.weight(.semibold))
                Text(sub(state)).font(.gmfCallout).foregroundStyle(Brand.muted).lineLimit(2).help(model.checkError(agent) ?? "")
                if agent.canRunHeadless && state != .notInstalled { capabilities }
                if let line = model.updateLine(agent), let cmd = AgentCompat.updateCommand(agent) { UpdateLine(text: line, command: cmd) }
            }
            Spacer(minLength: Space.s)
            action(state)
            stateLabel(state).frame(minWidth: 112, alignment: .trailing)
        }
        .card()
    }

    /// What this agent can do here, so nothing is a surprise later: writing and finding pictures always,
    /// remaking pictures only with Codex (it has an image tool) or when Codex/an OpenAI key is on this Mac.
    private var capabilities: some View {
        let remakes = agent == .codex || model.canRemakeImages
        return HStack(spacing: Space.s) {
            capability("Posts", on: true)
            capability("Pictures", on: true)
            capability("Remakes", on: remakes)
        }
        .fixedSize()
        .padding(.top, 2)
    }

    private func capability(_ text: String, on: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: on ? "checkmark" : "xmark").font(.system(size: 9, weight: .bold))
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(on ? Brand.green : Brand.muted)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(on ? Brand.green.opacity(0.12) : Color.white.opacity(0.05)))
        .help(on ? "" : "Remaking pictures needs the free ChatGPT app. Claude can't make images.")
    }

    private func sub(_ state: AgentState) -> String {
        switch state {
        case .ready: "Signed in · works with GrowMyFeed"
        case .checking, .unchecked: "Found on this Mac"
        case .needsSignIn: model.needsSignIn(agent) ? "Installed, but not signed in yet" : failureText
        case .ownApp: "Use it from its own app"
        case .notInstalled: " "
        }
    }

    /// The agent's own words about why the check failed, trimmed to one line.
    private var failureText: String {
        let e = (model.checkError(agent) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return e.isEmpty ? "The test did not work." : String(e.prefix(160))
    }

    @ViewBuilder private func stateLabel(_ state: AgentState) -> some View {
        HStack(spacing: Space.s - 2) {
            switch state {
            case .ready:
                Circle().fill(Brand.green).frame(width: 8, height: 8)
                Text("Ready").foregroundStyle(Brand.green)
            case .checking:
                ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 12, height: 12)
                Text("Checking…").foregroundStyle(Brand.muted)
            case .unchecked:
                Circle().fill(Brand.muted).frame(width: 8, height: 8)
                Text("Not checked yet").foregroundStyle(Brand.muted)
            case .needsSignIn:
                Circle().fill(Brand.amber).frame(width: 8, height: 8)
                Text(model.needsSignIn(agent) ? "Needs sign-in" : "Check failed").foregroundStyle(Brand.amber)
            case .notInstalled:
                Circle().fill(Brand.muted.opacity(0.5)).frame(width: 8, height: 8)
                Text("Not installed").foregroundStyle(Brand.muted)
            case .ownApp:
                Circle().fill(Brand.sky).frame(width: 8, height: 8)
                Text("Found").foregroundStyle(Brand.muted)
            }
        }
        .font(.gmfCallout)
    }

    @ViewBuilder private func action(_ state: AgentState) -> some View {
        switch state {
        case .needsSignIn:
            if model.needsSignIn(agent) {
                HStack(spacing: Space.s) {
                    if showsTest { Button("Test") { model.checkAgent(agent, force: true) }.buttonStyle(.gmf(.plain)) }
                    Button("Sign in") { model.signIn(agent) }.buttonStyle(.gmf(.primary))
                }
            } else {
                Button("Retry") { model.checkAgent(agent, force: true) }.buttonStyle(.gmf(.primary))
            }
        case .notInstalled:
            if let cmd = agent.installCommand {
                Button("How to get it") { showHowTo = true }
                    .buttonStyle(.gmf(.secondary))
                    .popover(isPresented: $showHowTo, arrowEdge: .bottom) { HowToGet(agent: agent, command: cmd) }
            }
        case .ready, .unchecked:
            if showsTest { Button("Test") { model.checkAgent(agent, force: true) }.buttonStyle(.gmf(.secondary)) }
        default:
            EmptyView()
        }
    }
}

/// "Claude Code 1.x is old. Update it for the best results." with the command to copy.
private struct UpdateLine: View {
    let text: String
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: Space.s) {
            Text(text).font(.gmfCallout).foregroundStyle(Brand.amber).fixedSize(horizontal: false, vertical: true)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            }
            .buttonStyle(.gmf(.plain))
            .help(command)
        }
    }
}

/// The popover behind "How to get it": one command to copy.
private struct HowToGet: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let command: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Get \(agent.name)").font(.gmfHeadline)
            Text("Open Terminal, paste this line and press Return.").font(.gmfCallout).foregroundStyle(Brand.muted)
            HStack {
                Text(command).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                Spacer(minLength: Space.m)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copied = true
                }.buttonStyle(.gmf(.secondary))
            }
            .padding(Space.m)
            .background(RoundedRectangle(cornerRadius: 10).fill(Brand.surface1))
            HStack {
                Text("Then come back. We'll look again.").font(.gmfCallout).foregroundStyle(Brand.muted)
                Spacer()
                Button("Check again") { model.scanAgents(check: true) }.buttonStyle(.gmf(.primary))
            }
        }
        .padding(Space.l)
        .frame(width: 380)
    }
}

/// For people who have the Claude desktop app but not Claude Code. Becomes the main content when nothing else is ready.
struct ClaudeAppCard: View {
    @Environment(AppModel.self) private var model
    @State private var copied = false
    @State private var connected = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("You have the Claude app").font(.gmfHeadline)
            Text("The Claude app keeps its sign-in to itself, so GrowMyFeed can't start it. Pick one.")
                .font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
            option("1", "Install Claude Code (recommended)", "GrowMyFeed can then make posts on its own, even every morning.") {
                HStack {
                    Text("brew install --cask claude-code").font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                    Spacer()
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("brew install --cask claude-code", forType: .string)
                        copied = true
                    }.buttonStyle(.gmf(.secondary))
                }
                .padding(Space.m).background(RoundedRectangle(cornerRadius: 10).fill(Brand.surface1))
                HStack(spacing: Space.s) {
                    Button("Sign in") { model.signIn(.claudeCode) }.buttonStyle(.gmf(.secondary))
                        .disabled(model.status(.claudeCode).executable == nil)
                    Button("Check again") { model.scanAgents(check: true) }.buttonStyle(.gmf(.secondary))
                }
            }
            option("2", "Use it from the Claude app", "You ask for posts in Claude. They show up here to swipe.") {
                if connected {
                    Text("Done. Restart the Claude app if it was open, then ask for posts.").font(.gmfCallout).foregroundStyle(Brand.green)
                } else {
                    Button("Turn on") {
                        model.setConnectedToOwn(.claudeCode, true)
                        connected = model.isConnectedToOwn(.claudeCode)
                    }.buttonStyle(.gmf(.primary))
                }
            }
        }
        .card(padding: Space.l + Space.xs)
        .overlay(RoundedRectangle(cornerRadius: Metric.cardRadius).stroke(Brand.green.opacity(0.4)))
        .onAppear { connected = model.isConnectedToOwn(.claudeCode) }
    }

    private func option<C: View>(_ n: String, _ title: String, _ text: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: Space.m) {
            Text(n).font(.gmfCaption).foregroundStyle(Brand.green)
                .frame(width: 24, height: 24).background(Circle().fill(Brand.green.opacity(0.14)))
            VStack(alignment: .leading, spacing: Space.s) {
                Text(title).font(.gmfBody.weight(.semibold))
                Text(text).font(.gmfCallout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                content()
            }
        }
    }
}
