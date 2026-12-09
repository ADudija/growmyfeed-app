import Foundation

/// A small MCP server (JSON-RPC 2.0 over stdio, newline-delimited). Foundation only.
public struct MCPServer: Sendable {
    public static let protocolVersion = "2025-06-18"
    public let tools: MCPTools

    public init(store: DraftStore = DraftStore(), approvedRoot: URL? = nil, accounts: AccountStore? = nil, transport: HTTPTransport = URLSessionTransport()) {
        self.tools = MCPTools(store: store, approvedRoot: approvedRoot, accounts: accounts, transport: transport)
    }

    /// Reads one JSON-RPC message per line from stdin until EOF.
    public func run() {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if let reply = handle(line: trimmed) {
                FileHandle.standardOutput.write(Data((reply + "\n").utf8))
            }
        }
    }

    /// Handles one message; returns the reply line, or nil for notifications.
    public func handle(line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]])
        }
        let id = obj["id"]
        guard let method = obj["method"] as? String else {
            if id == nil { return nil }
            return error(id, -32600, "invalid request")
        }
        if id == nil { return nil } // notification (notifications/initialized etc.)
        let params = obj["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            return result(id, [
                "protocolVersion": Self.protocolVersion,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "growmyfeed", "version": "0.1.0"],
                "instructions": "GrowMyFeed makes slideshow drafts. Nothing is posted unless the user turns on 'Let my agent post'; then only approved drafts. Otherwise drafts wait for the user to swipe approve or skip in the GrowMyFeed app.",
            ])
        case "ping":
            return result(id, [:])
        case "tools/list":
            return result(id, ["tools": MCPTools.definitions])
        case "tools/call":
            guard let name = params["name"] as? String else { return error(id, -32602, "missing tool name") }
            let args = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try tools.call(name, args)
                return result(id, ["content": [["type": "text", "text": text]], "isError": false])
            } catch MCPToolError.unknownTool {
                return error(id, -32602, "unknown tool: \(name)")
            } catch let failure {
                return result(id, ["content": [["type": "text", "text": "\(failure)"]], "isError": true])
            }
        default:
            return error(id, -32601, "method not found: \(method)")
        }
    }

    func result(_ id: Any?, _ value: [String: Any]) -> String {
        encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": value])
    }

    func error(_ id: Any?, _ code: Int, _ message: String) -> String {
        encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]])
    }

    func encode(_ obj: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
