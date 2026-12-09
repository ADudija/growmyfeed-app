import Foundation

/// Turns errors into text that is safe to show, log or hand to an agent: no query strings, no tokens, no secrets.
public enum Redact {
    static let secretNames = "access_token|refresh_token|client_secret|client_key|code_verifier|code|token|secret|api_key|signature"

    static func replace(_ s: String, _ pattern: String, _ template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    public static func text(_ input: String) -> String {
        var s = input
        // Query strings of any address: https://host/path?x=1 -> https://host/path
        s = replace(s, #"(https?://[^\s?#"'<>)\]]+)\?[^\s"'<>)\]]*"#, "$1")
        // key=value pairs left over (form bodies, "code=..." in messages, callback addresses).
        s = replace(s, "\\b(\(secretNames))=[^&\\s\"'<>]+", "$1=[hidden]")
        // JSON: "access_token":"..." and key: "value" forms.
        s = replace(s, "(\"?\\b(?:\(secretNames))\"?\\s*:\\s*)\"[^\"]*\"", "$1\"[hidden]\"")
        // Bearer headers.
        s = replace(s, #"(Bearer\s+)[A-Za-z0-9._~+/=-]+"#, "$1[hidden]")
        return s
    }

    /// Plain words for any error. A URLError never carries its address along.
    public static func error(_ error: Error) -> String {
        if let e = error as? PostingError { return text(e.description) }
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return "No internet connection."
            case .timedOut: return "The server took too long to answer."
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return "Could not reach the server."
            default: return "The network request failed (\(e.code.rawValue))."
            }
        }
        return text("\(error)")
    }
}
