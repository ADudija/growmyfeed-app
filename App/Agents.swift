import SwiftUI

/// App-side look and command names for the shared `Agent` type.
extension Agent: Identifiable {
    public var id: String { rawValue }

    var name: String { label }

    var initials: String {
        switch self {
        case .claudeCode: "CC"
        case .codex: "CX"
        case .openclaw: "OC"
        case .hermes: "HE"
        }
    }

    var color: Color {
        switch self {
        case .claudeCode: Brand.hex(0xD97757)
        case .codex: Brand.hex(0x10A37F)
        case .openclaw: Brand.hex(0xE5484D)
        case .hermes: Brand.hex(0x6E56CF)
        }
    }

    var executable: String {
        switch self {
        case .claudeCode: "claude"
        case .codex: "codex"
        case .openclaw: "openclaw"
        case .hermes: "hermes"
        }
    }

    /// Config folder that proves the agent was used on this Mac.
    var configFolder: String? {
        switch self {
        case .claudeCode: ".claude"
        case .codex: ".codex"
        case .openclaw, .hermes: nil
        }
    }

    /// Only these two can be started from Ask, one run per message.
    var canRunHeadless: Bool { self == .claudeCode || self == .codex }

    var signInHint: String {
        switch self {
        case .claudeCode, .codex: "Sign in with your \(name) account, then come back here."
        case .openclaw, .hermes: ""
        }
    }

    /// Typed into Terminal by the "Sign in" button.
    var signInCommand: String? {
        switch self {
        case .claudeCode: "claude auth login"
        case .codex: "codex login"
        case .openclaw, .hermes: nil
        }
    }

    /// Typed into Terminal to get the agent, shown in the "How to get it" popover.
    var installCommand: String? {
        switch self {
        case .claudeCode: "brew install --cask claude-code"
        case .codex: "brew install --cask codex"
        case .openclaw, .hermes: nil
        }
    }
}

/// What one agent row says, in plain words.
enum AgentState: Equatable {
    case ready, checking, needsSignIn, notInstalled
    /// Found, but it can only be used from its own app.
    case ownApp
    /// Found, not tested yet.
    case unchecked

    var label: String {
        switch self {
        case .ready: "Ready"
        case .checking: "Checking…"
        case .needsSignIn: "Needs sign-in"
        case .notInstalled: "Not installed"
        case .ownApp: "Use it from its own app"
        case .unchecked: "Found"
        }
    }
}

/// What was found on this Mac for one agent.
struct AgentFound: Equatable {
    var executable: URL?
    var hasConfig: Bool

    var installed: Bool { executable != nil || hasConfig }
}

enum AgentDetector {
    /// PATH of the user's login shell, read once in the background. A GUI app starts with a short PATH,
    /// so Homebrew, nvm and volta installs would otherwise be missed.
    nonisolated(unsafe) private static var loginPATH: [String] = []
    private static let lock = NSLock()

    static func loadLoginPATH() {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-ilc", "echo $PATH"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        // Shell start-up files may print other lines; the PATH is the last one.
        let last = String(decoding: data, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
        let dirs = last.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        lock.lock(); loginPATH = dirs; lock.unlock()
    }

    static func searchPath() -> [String] {
        let home = NSHomeDirectory()
        lock.lock(); let login = loginPATH; lock.unlock()
        let env = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.claude/local",
                     "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.cargo/bin", "/usr/bin"]
        var seen = Set<String>()
        return (env + login + extra).filter { seen.insert($0).inserted }
    }

    static func find(_ executable: String) -> URL? {
        for dir in searchPath() {
            let path = "\(dir)/\(executable)"
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    static func status(_ agent: Agent) -> AgentFound {
        var hasConfig = false
        if let folder = agent.configFolder {
            var isDir: ObjCBool = false
            hasConfig = FileManager.default.fileExists(atPath: "\(NSHomeDirectory())/\(folder)", isDirectory: &isDir) && isDir.boolValue
        }
        return AgentFound(executable: find(agent.executable), hasConfig: hasConfig)
    }

    static func detail(_ agent: Agent, _ status: AgentFound) -> String {
        if status.executable != nil { return "Found on this Mac" }
        if status.hasConfig { return "Used before on this Mac, but it can't be started from here" }
        return "Not installed"
    }

    /// The gmf that ships inside the app, so the path never changes.
    static func bundledGmf() -> String {
        if let exe = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("gmf"),
           FileManager.default.isExecutableFile(atPath: exe.path) { return exe.path }
        return find("gmf")?.path ?? "gmf"
    }
}
