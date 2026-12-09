import Foundation

public enum Agent: String, CaseIterable, Sendable {
    case claudeCode = "claude-code"
    case codex
    case openclaw
    case hermes

    public var label: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .openclaw: "OpenClaw"
        case .hermes: "Hermes"
        }
    }
}

public struct AgentStatus: Sendable {
    public var agent: Agent
    public var installed: Bool
    public var connected: Bool
    /// True when GrowMyFeed can't edit this agent's config itself; the user copies the text instead.
    public var manual: Bool
}

/// Detects agents, and adds or removes the growmyfeed MCP entry in their config.
/// `home` and `gmfPath` are parameters so tests can use a temp HOME.
public struct AgentConnector: Sendable {
    public static let serverName = "growmyfeed"
    public let home: URL
    public let gmfPath: String
    /// Use the `claude` command when present (otherwise edit ~/.claude.json directly).
    public var useClaudeCLI: Bool

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, gmfPath: String, useClaudeCLI: Bool = true) {
        self.home = home
        self.gmfPath = gmfPath
        self.useClaudeCLI = useClaudeCLI
    }

    var claudeJSON: URL { home.appendingPathComponent(".claude.json") }
    var codexTOML: URL { home.appendingPathComponent(".codex/config.toml") }

    // MARK: Status

    public func status(_ agent: Agent) -> AgentStatus {
        let fm = FileManager.default
        switch agent {
        case .claudeCode:
            let installed = claudeBinary() != nil || fm.fileExists(atPath: claudeJSON.path) || fm.fileExists(atPath: home.appendingPathComponent(".claude").path)
            return AgentStatus(agent: agent, installed: installed, connected: claudeEntryExists(), manual: false)
        case .codex:
            let text = (try? String(contentsOf: codexTOML, encoding: .utf8)) ?? ""
            let installed = fm.fileExists(atPath: home.appendingPathComponent(".codex").path)
            return AgentStatus(agent: agent, installed: installed, connected: CodexConfig.hasSection(text), manual: false)
        case .openclaw:
            return AgentStatus(agent: agent, installed: fm.fileExists(atPath: home.appendingPathComponent(".openclaw").path), connected: false, manual: true)
        case .hermes:
            return AgentStatus(agent: agent, installed: fm.fileExists(atPath: home.appendingPathComponent(".hermes").path), connected: false, manual: true)
        }
    }

    public func statuses() -> [AgentStatus] { Agent.allCases.map(status) }

    // MARK: Connect / disconnect

    /// Returns a short human message. Idempotent: connecting twice changes nothing the second time.
    @discardableResult
    public func connect(_ agent: Agent) throws -> String {
        switch agent {
        case .claudeCode:
            if claudeEntryMatches() { return "Claude Code is already connected." }
            if useClaudeCLI, let claude = claudeBinary() {
                _ = runClaude(claude, ["mcp", "remove", "--scope", "user", Self.serverName])
                if runClaude(claude, ["mcp", "add", "--scope", "user", Self.serverName, "--", gmfPath, "mcp"]) == 0, claudeEntryMatches() {
                    return "Connected Claude Code."
                }
            }
            try editClaudeJSON(add: true)
            return "Connected Claude Code (edited ~/.claude.json)."
        case .codex:
            let old = (try? String(contentsOf: codexTOML, encoding: .utf8)) ?? ""
            let new = CodexConfig.setting(in: old, gmfPath: gmfPath)
            if new == old, CodexConfig.hasSection(old) { return "Codex is already connected." }
            try write(new, to: codexTOML)
            return "Connected Codex."
        case .openclaw, .hermes:
            return manualText(agent)
        }
    }

    /// Points an existing growmyfeed entry at this gmf when it names another path. Never adds an entry.
    /// Returns the agents that were updated. Config files are backed up before they change.
    @discardableResult
    public func refreshPaths() -> [Agent] {
        var updated: [Agent] = []
        if claudeEntryExists(), !claudeEntryMatches(), (try? editClaudeJSON(add: true)) != nil { updated.append(.claudeCode) }
        let text = (try? String(contentsOf: codexTOML, encoding: .utf8)) ?? ""
        if CodexConfig.hasSection(text), CodexConfig.setting(in: text, gmfPath: gmfPath) != text,
           (try? write(CodexConfig.setting(in: text, gmfPath: gmfPath), to: codexTOML)) != nil { updated.append(.codex) }
        return updated
    }

    @discardableResult
    public func disconnect(_ agent: Agent) throws -> String {
        switch agent {
        case .claudeCode:
            guard claudeEntryExists() else { return "Claude Code was not connected." }
            if useClaudeCLI, let claude = claudeBinary(),
               runClaude(claude, ["mcp", "remove", "--scope", "user", Self.serverName]) == 0, !claudeEntryExists() {
                return "Disconnected Claude Code."
            }
            try editClaudeJSON(add: false)
            return "Disconnected Claude Code."
        case .codex:
            let old = (try? String(contentsOf: codexTOML, encoding: .utf8)) ?? ""
            guard CodexConfig.hasSection(old) else { return "Codex was not connected." }
            try write(CodexConfig.removing(from: old), to: codexTOML)
            return "Disconnected Codex."
        case .openclaw, .hermes:
            return "GrowMyFeed can't edit \(agent.label)'s config. Remove the \"growmyfeed\" MCP server there yourself."
        }
    }

    /// Text the user can copy for agents we do not edit.
    public func manualText(_ agent: Agent) -> String {
        let json = "{\"command\":\"\(gmfPath)\",\"args\":[\"mcp\"]}"
        switch agent {
        case .openclaw:
            return "GrowMyFeed can't edit OpenClaw's config yet. Add this MCP server there (stdio):\n  openclaw mcp set growmyfeed '\(json)'"
        case .hermes:
            return "GrowMyFeed can't edit Hermes's config yet. Add this to ~/.hermes/config.yaml:\n  mcp_servers:\n    growmyfeed:\n      command: \"\(gmfPath)\"\n      args: [\"mcp\"]"
        default:
            return ""
        }
    }

    // MARK: Claude Code

    func claudeBinary() -> String? {
        let fm = FileManager.default
        var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += [home.appendingPathComponent(".local/bin").path, home.appendingPathComponent(".claude/local").path, "/opt/homebrew/bin", "/usr/local/bin"]
        return dirs.map { "\($0)/claude" }.first { fm.isExecutableFile(atPath: $0) }
    }

    /// Runs the claude CLI with HOME pointed at `home`, so a temp home never touches the real config.
    func runClaude(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    func claudeServers() -> [String: Any]? {
        guard let data = try? Data(contentsOf: claudeJSON),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["mcpServers"] as? [String: Any]
    }

    func claudeEntryExists() -> Bool { claudeServers()?[Self.serverName] != nil }

    func claudeEntryMatches() -> Bool {
        guard let e = claudeServers()?[Self.serverName] as? [String: Any] else { return false }
        return e["command"] as? String == gmfPath && (e["args"] as? [String]) == ["mcp"]
    }

    func editClaudeJSON(add: Bool) throws {
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: claudeJSON), !data.isEmpty {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw StoreError.badInput("~/.claude.json is not a JSON object; not touching it")
            }
            root = obj
        }
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        if add {
            servers[Self.serverName] = ["type": "stdio", "command": gmfPath, "args": ["mcp"], "env": [String: String]()] as [String: Any]
        } else {
            servers.removeValue(forKey: Self.serverName)
        }
        root["mcpServers"] = servers
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try write(String(decoding: out, as: UTF8.self), to: claudeJSON)
    }

    // MARK: Files

    /// Backs the file up once per change (`.bak-growmyfeed`), then writes atomically.
    func write(_ text: String, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) {
            let bak = URL(fileURLWithPath: url.path + ".bak-growmyfeed")
            try? fm.removeItem(at: bak)
            try fm.copyItem(at: url, to: bak)
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// Edits only the [mcp_servers.growmyfeed] section of a Codex config.toml; every other byte stays.
public enum CodexConfig {
    static let header = "[mcp_servers.growmyfeed]"

    static func isOurHeader(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t == header || t.hasPrefix("[mcp_servers.growmyfeed.")
    }

    static func isHeader(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("[")
    }

    public static func hasSection(_ text: String) -> Bool {
        text.components(separatedBy: "\n").contains(where: isOurHeader)
    }

    static func section(gmfPath: String) -> String {
        let escaped = gmfPath.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\(header)\ncommand = \"\(escaped)\"\nargs = [\"mcp\"]\n"
    }

    /// Text without our section (and its sub-tables).
    public static func removing(from text: String) -> String {
        var out: [String] = []
        var skipping = false
        for line in text.components(separatedBy: "\n") {
            if isHeader(line) { skipping = isOurHeader(line) }
            if !skipping { out.append(line) }
        }
        var result = out.joined(separator: "\n")
        // Drop the blank line that separated the removed section from the previous one.
        while result.hasSuffix("\n\n") { result.removeLast() }
        return result
    }

    /// Text with our section set to the given gmf path: replaced in place, or appended.
    public static func setting(in text: String, gmfPath: String) -> String {
        let new = section(gmfPath: gmfPath)
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == header }) else {
            if text.isEmpty { return new }
            let sep = text.hasSuffix("\n\n") ? "" : (text.hasSuffix("\n") ? "\n" : "\n\n")
            return text + sep + new
        }
        var end = start + 1
        while end < lines.count, !isHeader(lines[end]) { end += 1 }
        let body = lines[start..<end].joined(separator: "\n")
        // Keep trailing blank lines that belong to the gap before the next section.
        var trailing = 0
        for l in lines[start..<end].reversed() { if l.isEmpty { trailing += 1 } else { break } }
        let current = body.trimmingCharacters(in: .newlines)
        if current == new.trimmingCharacters(in: .newlines) { return text }
        var replaced = Array(lines[..<start])
        replaced += new.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
        replaced += Array(repeating: "", count: end < lines.count || trailing > 0 ? max(trailing, end < lines.count ? 1 : 0) : 0)
        replaced += Array(lines[end...])
        return replaced.joined(separator: "\n")
    }
}
