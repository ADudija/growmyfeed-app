import Foundation

/// What this app needs to know to start an installed Claude Code or Codex safely: its version,
/// which flags to pass, and what to do when a run is refused.
public enum AgentCompat {
    /// Parses "1.0.88 (Claude Code)" or "codex-cli 0.46.0" into [1, 0, 88]. Nil when there is no version in the text.
    public static func parseVersion(_ text: String) -> [Int]? {
        for word in text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "(" || $0 == ")" }) {
            var w = Substring(word)
            if w.hasPrefix("v") { w = w.dropFirst() }
            let parts = w.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 2, parts.count <= 4, let first = parts.first, first.allSatisfy(\.isNumber) else { continue }
            let nums = parts.compactMap { part in Int(part.prefix(while: \.isNumber)) }
            if nums.count == parts.count { return nums }
        }
        return nil
    }

    /// "Claude Code 1.x is old. Update it for the best results."
    public static func updateLine(_ agent: Agent, version: [Int]?) -> String {
        let name = version.flatMap(\.first).map { "\(agent.label) \($0).x" } ?? "Your \(agent.label)"
        return "\(name) is old. Update it for the best results."
    }

    /// Typed into Terminal to update the agent.
    public static func updateCommand(_ agent: Agent) -> String? {
        switch agent {
        case .claudeCode: "brew upgrade --cask claude-code"
        case .codex: "brew upgrade --cask codex"
        case .openclaw, .hermes: nil
        }
    }

    /// The agent's own words for a flag it does not know.
    public static func isUnknownOption(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["unknown option", "unrecognized argument", "unrecognized option", "unexpected argument", "unknown argument"].contains { t.contains($0) }
    }

    /// The agent's own words for a model it will not use.
    public static func isModelRefused(_ text: String) -> Bool {
        let t = text.lowercased()
        guard t.contains("model") else { return false }
        return ["not supported", "does not exist", "not available", "unsupported model", "invalid model", "unknown model", "model_not_found", "do not have access"]
            .contains { t.contains($0) }
    }

    /// Codex thinks at medium by default: higher levels time out.
    public static let codexEffort = "medium"

    /// Which optional flags a run uses.
    public enum Mode: Sendable { case full, basic }

    /// Arguments for Claude Code. `help` is the text of `claude --help`. `basic` sends only what a run needs
    /// (the tool config); the rules then go in front of the prompt instead of a flag.
    public static func claudeArgs(help h: String, config: String, system: String, mode: Mode) -> (args: [String], rulesInPrompt: Bool) {
        var args = ["-p"]
        if mode == .full {
            if h.contains("--output-format") { args += ["--output-format", "stream-json"] }
            if h.contains("--verbose") { args.append("--verbose") }
        }
        args += ["--mcp-config", config]
        var rulesInPrompt = true
        if mode == .full {
            if h.contains("--strict-mcp-config") { args.append("--strict-mcp-config") }
            if h.contains("--allowedTools") { args += ["--allowedTools", "mcp__growmyfeed"] }
            if h.contains("--append-system-prompt") { args += ["--append-system-prompt", system]; rulesInPrompt = false }
        }
        return (args, rulesInPrompt)
    }

    /// Arguments for Codex. `help` is the text of `codex exec --help`. `fallbackModel` is set on the retry
    /// after a refused model: no model or effort is passed, so the CLI uses its own default; `basic` leaves out every optional flag.
    public static func codexArgs(help h: String, gmf: String, storeRoot: String, prompt: String,
                                 mode: Mode, fallbackModel: Bool) -> [String] {
        var args = ["exec"]
        if mode == .full {
            if h.contains("--json") { args.append("--json") }
            if h.contains("--sandbox") || h.contains("-s,") { args += ["-s", "read-only"] }
            if h.contains("--skip-git-repo-check") { args.append("--skip-git-repo-check") }
            if !fallbackModel { args += ["-c", "model_reasoning_effort=\"\(codexEffort)\""] }
        }
        args += ["-c", "mcp_servers.growmyfeed.command=\"\(gmf)\"",
                 "-c", "mcp_servers.growmyfeed.args=[\"mcp\"]",
                 "-c", "mcp_servers.growmyfeed.env={GMF_HOME=\"\(storeRoot)\"}",
                 prompt]
        return args
    }

    /// What to do after a run that ended badly: try again once in a simpler way, or give up.
    public enum Retry: Equatable, Sendable { case basicFlags, fallbackModel, none }

    public static func nextStep(agent: Agent, output: String, mode: Mode, usedFallbackModel: Bool) -> Retry {
        if isUnknownOption(output) { return mode == .full ? .basicFlags : .none }
        if agent == .codex, isModelRefused(output), !usedFallbackModel { return .fallbackModel }
        return .none
    }

    /// Shown in the run's start when the agent has been running a while.
    public static let slowLine = "Your agent is taking long. Still working…"
    public static let slowAfter: TimeInterval = 120
}
