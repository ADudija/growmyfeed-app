import XCTest

final class AgentCompatTests: XCTestCase {
    func testVersionParsing() {
        XCTAssertEqual(AgentCompat.parseVersion("1.0.88 (Claude Code)"), [1, 0, 88])
        XCTAssertEqual(AgentCompat.parseVersion("codex-cli 0.46.0\n"), [0, 46, 0])
        XCTAssertEqual(AgentCompat.parseVersion("v2.1"), [2, 1])
        XCTAssertNil(AgentCompat.parseVersion("no version here"))
        XCTAssertEqual(AgentCompat.updateLine(.claudeCode, version: [1, 0, 3]), "Claude Code 1.x is old. Update it for the best results.")
        XCTAssertEqual(AgentCompat.updateLine(.codex, version: nil), "Your Codex is old. Update it for the best results.")
    }

    func testErrorRecognition() {
        XCTAssertTrue(AgentCompat.isUnknownOption("error: unknown option '--strict-mcp-config'"))
        XCTAssertTrue(AgentCompat.isUnknownOption("error: unrecognized argument: --json"))
        XCTAssertFalse(AgentCompat.isUnknownOption("Please run /login"))
        XCTAssertTrue(AgentCompat.isModelRefused("The 'o3' model is not supported when using Codex"))
        XCTAssertFalse(AgentCompat.isModelRefused("Please run /login"))
    }

    func testClaudeFlagFallback() {
        let help = "--output-format --verbose --mcp-config --strict-mcp-config --allowedTools --append-system-prompt"
        let full = AgentCompat.claudeArgs(help: help, config: "/c.json", system: "RULES", mode: .full)
        XCTAssertTrue(full.args.contains("--strict-mcp-config"))
        XCTAssertTrue(full.args.contains("--append-system-prompt"))
        XCTAssertFalse(full.rulesInPrompt)
        let basic = AgentCompat.claudeArgs(help: help, config: "/c.json", system: "RULES", mode: .basic)
        XCTAssertEqual(basic.args, ["-p", "--mcp-config", "/c.json"])
        XCTAssertTrue(basic.rulesInPrompt)
        // An old build that lacks a flag never gets it.
        let old = AgentCompat.claudeArgs(help: "--mcp-config", config: "/c.json", system: "R", mode: .full)
        XCTAssertEqual(old.args, ["-p", "--mcp-config", "/c.json"])
        XCTAssertTrue(old.rulesInPrompt)
    }

    func testCodexArgs() {
        let help = "--json --sandbox --skip-git-repo-check"
        let full = AgentCompat.codexArgs(help: help, gmf: "/g", storeRoot: "/s", prompt: "hi", mode: .full, fallbackModel: false)
        XCTAssertTrue(full.contains("model_reasoning_effort=\"medium\""))
        XCTAssertTrue(full.contains("--json"))
        XCTAssertFalse(full.contains { $0.hasPrefix("model=") })
        XCTAssertEqual(full.last, "hi")
        let basic = AgentCompat.codexArgs(help: help, gmf: "/g", storeRoot: "/s", prompt: "hi", mode: .basic, fallbackModel: true)
        XCTAssertFalse(basic.contains("--json"))
        XCTAssertFalse(basic.contains { $0.hasPrefix("model") })
        let retry = AgentCompat.codexArgs(help: help, gmf: "/g", storeRoot: "/s", prompt: "hi", mode: .full, fallbackModel: true)
        XCTAssertFalse(retry.contains { $0.hasPrefix("model") })
    }

    func testRetryDecision() {
        XCTAssertEqual(AgentCompat.nextStep(agent: .claudeCode, output: "unknown option '--x'", mode: .full, usedFallbackModel: false), .basicFlags)
        XCTAssertEqual(AgentCompat.nextStep(agent: .claudeCode, output: "unknown option '--x'", mode: .basic, usedFallbackModel: false), .none)
        XCTAssertEqual(AgentCompat.nextStep(agent: .codex, output: "model is not supported", mode: .full, usedFallbackModel: false), .fallbackModel)
        XCTAssertEqual(AgentCompat.nextStep(agent: .codex, output: "model is not supported", mode: .full, usedFallbackModel: true), .none)
        XCTAssertEqual(AgentCompat.nextStep(agent: .claudeCode, output: "model is not supported", mode: .full, usedFallbackModel: false), .none)
    }
}
