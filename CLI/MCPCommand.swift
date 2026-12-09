import Foundation

/// `gmf mcp`, `gmf connect <agent>`, `gmf disconnect <agent>`, `gmf agents`.
enum MCPCommand {
    static let usage = """
      gmf mcp                    run the MCP server over stdio (for AI agents)
      gmf connect <agent>        connect an agent: claude-code, codex, openclaw, hermes
      gmf disconnect <agent>     remove the connection
      gmf agents                 show which agents are installed and connected
    """

    static func gmfPath() -> String {
        let raw = Bundle.main.executablePath ?? CommandLine.arguments[0]
        return URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
    }

    static func connector() -> AgentConnector {
        let env = ProcessInfo.processInfo.environment["GMF_AGENT_HOME"]
        let home = env.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.homeDirectoryForCurrentUser
        return AgentConnector(home: home, gmfPath: gmfPath())
    }

    static func agent(_ name: String?) -> Agent? {
        name.flatMap { Agent(rawValue: $0) }
    }

    static func run(_ args: [String]) throws {
        switch args.first {
        case "mcp":
            MCPServer().run()
        case "connect", "disconnect":
            guard args.count == 2, let a = agent(args[1]) else { fail("usage: gmf \(args[0]) <claude-code|codex|openclaw|hermes>") }
            let c = connector()
            print(args[0] == "connect" ? try c.connect(a) : try c.disconnect(a))
        case "agents":
            for s in connector().statuses() {
                let state = s.manual ? "copy the command (gmf connect \(s.agent.rawValue))" : (s.connected ? "connected" : "not connected")
                print("\(s.agent.rawValue)\t\(s.installed ? "installed" : "not found")\t\(state)")
            }
        default:
            break
        }
    }
}
