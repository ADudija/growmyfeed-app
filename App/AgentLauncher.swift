import Foundation

enum LaunchError: Error, LocalizedError {
    case unsupported(String)

    var errorDescription: String? {
        switch self { case .unsupported(let m): m }
    }
}

/// Collects the error a run reports, from any thread.
final class RunCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _error: String?
    private var _tail: [String] = []
    private var _raw = ""

    var error: String? { lock.lock(); defer { lock.unlock() }; return _error }
    var tail: String { lock.lock(); defer { lock.unlock() }; return _tail.suffix(3).joined(separator: " ") }

    /// Everything the run printed (capped), to recognise a refused flag or model.
    var raw: String { lock.lock(); defer { lock.unlock() }; return _raw }

    func record(_ p: AgentStream.Parsed, raw line: String = "") {
        lock.lock(); defer { lock.unlock() }
        if _raw.count < 8000 { _raw += line + "\n" }
        if let e = p.error { _error = e }
        _tail.append(contentsOf: p.lines)
    }
}

/// One run as the app sees it: it may start a second process when the first is refused, and Stop ends either.
final class AgentRun: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stopped = false

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return process?.isRunning ?? false }
    var wasStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func set(_ p: Process) { lock.lock(); process = p; lock.unlock() }

    func terminate() {
        lock.lock(); stopped = true; let p = process; lock.unlock()
        if p?.isRunning == true { p?.terminate() }
    }
}

/// Starts one agent run per message: the agent gets GrowMyFeed's tools just for this run,
/// and nothing is written to the agent's own settings.
enum AgentLauncher {
    nonisolated(unsafe) private static var helpCache: [String: String] = [:]
    private static let lock = NSLock()

    /// Text of `<exe> <args> --help`, so only flags that version knows are sent.
    static func help(_ exe: URL, _ args: [String]) -> String {
        let key = ([exe.path] + args).joined(separator: " ")
        lock.lock()
        if let hit = helpCache[key] { lock.unlock(); return hit }
        lock.unlock()
        let p = Process()
        p.executableURL = exe
        p.arguments = args + ["--help"]
        p.environment = env()
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        var text = ""
        if (try? p.run()) != nil {
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: killer)
            text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            killer.cancel()
        }
        lock.lock(); helpCache[key] = text; lock.unlock()
        return text
    }

    nonisolated(unsafe) private static var versionCache: [String: [Int]] = [:]

    /// Version of the installed agent from `<exe> --version`, asked once and kept.
    static func version(_ exe: URL) -> [Int]? {
        lock.lock()
        if let hit = versionCache[exe.path] { lock.unlock(); return hit }
        lock.unlock()
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--version"]
        p.environment = env()
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: killer)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        killer.cancel()
        guard let v = AgentCompat.parseVersion(text) else { return nil }
        lock.lock(); versionCache[exe.path] = v; lock.unlock()
        return v
    }

    static func env() -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["PATH"] = AgentDetector.searchPath().joined(separator: ":")
        return e
    }

    /// Rules the agent follows, with the user's brief.
    static func systemPrompt(brief: FeedBrief, account: Account? = nil) -> String {
        let target = account.map { "\nThese posts are for \(MCPTools.label($0)) (account \($0.id)): pass \"account\": \"\($0.id)\" to get_brief, what_works, find_images, make_slideshow and schedule_post.\n" } ?? ""
        return """
        You make slideshow drafts for the user's feed with the GrowMyFeed tools.
        Start with get_brief, then call what_works before making posts: steer away from what the user skipped and toward what they approved and what performed.
        Then call find_trends for the user's niche to see what is performing now. Model each post on one trend: keep what makes it work (hook shape, slide count, tone), write new words, and put the trend's url in the "why".
        If find_trends says the results are not from the US, tell the user once that a US VPN gives US trends. If it finds nothing, go on without it.
        Pick pictures with find_images, then create each post with make_slideshow:
        4 slides, short slide text, a style (outline, shadow or box), a position (top, middle or bottom) and a one-sentence "why".
        find_images takes source auto (the user's photo folder first, then Pinterest), folder or pinterest. If it returns an error or nothing, make text-only slides (empty image).
        Pinterest pictures are other people's: they are remade into original images in the background, so the slide PNGs change later. Do not wait for that or re-check the draft.
        Slide text is at most 220 characters and the title at most 100 (up to 10 slides): keep it short.
        Use the platforms named in the brief, not a fixed list.
        After you make drafts, ask the user where to post them (TikTok, Instagram or both) and when (now or at the best time). Once they answer, plan it with schedule_post.
        When the user asks for a change, do it with edit_slide, set_caption or remix_draft instead of telling them to open the editor.
        approve_draft and skip_draft work only if the user allowed it in Settings; if they say to ask the user to swipe, tell the user to swipe.
        Never post anything: the user swipes drafts approve or skip in GrowMyFeed. Do not use any other tools.

        Every account has its own feed. Without an `account` argument the tools work on the account the user is in.
        \(target)
        The user's brief:
        \(brief.promptText)
        """
    }

    /// Starts the run. If the agent refuses a flag, it starts again once with basic flags; if Codex refuses
    /// the model, once with the default model. `onLine` also gets a plain note about each retry.
    /// A flag still refused at the end is reported as the "update it" line instead of a raw error.
    static func launch(agent: Agent, exe: URL, gmf: String, storeRoot: URL, prompt: String, system: String,
                       onLine: @escaping @Sendable (String) -> Void,
                       onExit: @escaping @Sendable (Int32, String?) -> Void) throws -> AgentRun {
        guard agent == .claudeCode || agent == .codex else {
            throw LaunchError.unsupported("\(agent.label) cannot be started from GrowMyFeed yet.")
        }
        let run = AgentRun()
        try start(run, agent: agent, exe: exe, gmf: gmf, storeRoot: storeRoot, prompt: prompt, system: system,
                  mode: .full, fallbackModel: false, onLine: onLine, onExit: onExit)
        return run
    }

    private static func start(_ run: AgentRun, agent: Agent, exe: URL, gmf: String, storeRoot: URL, prompt: String, system: String,
                              mode: AgentCompat.Mode, fallbackModel: Bool,
                              onLine: @escaping @Sendable (String) -> Void,
                              onExit: @escaping @Sendable (Int32, String?) -> Void) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("gmf-run-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = exe
        p.environment = env()
        p.currentDirectoryURL = dir
        var stdin: Data?

        switch agent {
        case .claudeCode:
            let h = help(exe, [])
            guard h.contains("--mcp-config") else {
                throw LaunchError.unsupported(AgentCompat.updateLine(agent, version: version(exe)))
            }
            let config: [String: Any] = ["mcpServers": ["growmyfeed": ["command": gmf, "args": ["mcp"], "env": ["GMF_HOME": storeRoot.path]]]]
            let configURL = dir.appendingPathComponent("mcp.json")
            try JSONSerialization.data(withJSONObject: config).write(to: configURL)
            let built = AgentCompat.claudeArgs(help: h, config: configURL.path, system: system, mode: mode)
            p.arguments = built.args
            stdin = Data((built.rulesInPrompt ? system + "\n\n" + prompt : prompt).utf8)
        case .codex:
            let h = help(exe, ["exec"])
            try system.write(to: dir.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
            p.arguments = AgentCompat.codexArgs(help: h, gmf: gmf, storeRoot: storeRoot.path, prompt: prompt,
                                                mode: mode, fallbackModel: fallbackModel)
        case .openclaw, .hermes:
            throw LaunchError.unsupported("\(agent.label) cannot be started from GrowMyFeed yet.")
        }

        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let inPipe = Pipe()
        p.standardInput = stdin == nil ? FileHandle.nullDevice : inPipe

        let collector = RunCollector()
        let lines = LineBuffer { raw in
            let parsed = AgentStream.parse(raw)
            collector.record(parsed, raw: raw)
            parsed.lines.forEach(onLine)
        }
        out.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil } else { lines.feed(data) }
        }
        p.terminationHandler = { proc in
            lines.flush()
            try? FileManager.default.removeItem(at: dir)
            let status = proc.terminationStatus
            let error = collector.error ?? (status == 0 ? nil : collector.tail)
            if status != 0, !run.wasStopped {
                let step = AgentCompat.nextStep(agent: agent, output: collector.raw + " " + (error ?? ""), mode: mode, usedFallbackModel: fallbackModel)
                switch step {
                case .basicFlags:
                    onLine("\(agent.label) did not accept every option. Trying again with basic ones.")
                    if (try? start(run, agent: agent, exe: exe, gmf: gmf, storeRoot: storeRoot, prompt: prompt, system: system,
                                   mode: .basic, fallbackModel: fallbackModel, onLine: onLine, onExit: onExit)) != nil { return }
                case .fallbackModel:
                    onLine("\(agent.label) refused the model. Trying again with the default model.")
                    if (try? start(run, agent: agent, exe: exe, gmf: gmf, storeRoot: storeRoot, prompt: prompt, system: system,
                                   mode: mode, fallbackModel: true, onLine: onLine, onExit: onExit)) != nil { return }
                case .none:
                    if AgentCompat.isUnknownOption(collector.raw + " " + (error ?? "")) {
                        onExit(status, AgentCompat.updateLine(agent, version: version(exe)))
                        return
                    }
                }
            }
            onExit(status, error)
        }
        run.set(p)
        try p.run()
        if let stdin {
            inPipe.fileHandleForWriting.write(stdin)
            try? inPipe.fileHandleForWriting.close()
        }
    }
}
