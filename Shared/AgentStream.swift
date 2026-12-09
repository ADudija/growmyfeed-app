import Foundation

/// Turns one line of an agent's streamed output (Claude Code stream-json, Codex --json, or plain text)
/// into short lines for the run log.
public enum AgentStream {
    public struct Parsed: Equatable, Sendable {
        public var lines: [String]
        /// Set on a final result event that reports a failure.
        public var error: String?
        public init(lines: [String] = [], error: String? = nil) {
            self.lines = lines
            self.error = error
        }
    }

    static let toolPrefix = "mcp__growmyfeed__"

    public static func parse(_ raw: String) -> Parsed {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return Parsed() }
        guard line.hasPrefix("{"), let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return Parsed(lines: [line])
        }
        switch obj["type"] as? String {
        case "assistant":
            let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return Parsed(lines: content.compactMap(block))
        case "result":
            if obj["is_error"] as? Bool == true {
                return Parsed(error: (obj["result"] as? String) ?? "The agent reported an error.")
            }
            return Parsed()
        case "item.completed", "item.started":
            return Parsed(lines: codexItem(obj["item"] as? [String: Any] ?? [:], started: obj["type"] as? String == "item.started"))
        case "error":
            return Parsed(error: (obj["message"] as? String) ?? "The agent reported an error.")
        default:
            return Parsed()
        }
    }

    static func block(_ b: [String: Any]) -> String? {
        switch b["type"] as? String {
        case "text":
            guard let t = (b["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return String(t.split(separator: "\n").first ?? "")
        case "tool_use":
            return tool(name: b["name"] as? String ?? "tool", input: b["input"] as? [String: Any] ?? [:])
        default:
            return nil
        }
    }

    static func codexItem(_ item: [String: Any], started: Bool) -> [String] {
        switch item["type"] as? String {
        case "agent_message":
            guard !started, let t = item["text"] as? String, !t.isEmpty else { return [] }
            return [String(t.split(separator: "\n").first ?? "")]
        case "mcp_tool_call":
            guard started else { return [] }
            return [tool(name: item["tool"] as? String ?? "tool", input: item["arguments"] as? [String: Any] ?? [:])].compactMap { $0 }
        default:
            return []
        }
    }

    /// Our own tools by name; any other tool the agent uses (ToolSearch and the like) is hidden from the log.
    public static func tool(name: String, input: [String: Any]) -> String? {
        let short = name.hasPrefix(toolPrefix) ? String(name.dropFirst(toolPrefix.count)) : name
        switch short {
        case "get_brief": return "Read your feed brief"
        case "find_images": return "find_images \"\((input["topic"] as? String) ?? "")\""
        case "make_slideshow": return "make_slideshow \"\((input["title"] as? String) ?? "")\""
        case "what_works", "list_drafts", "get_draft": return short
        default: return nil
        }
    }
}
