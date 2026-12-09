import Foundation

/// "Make N posts at once": one agent run that makes N drafts, with progress and an end summary.
public enum BatchRun {
    public static let counts = [1, 3, 5, 10]
    public static let maxCount = 10

    public static func clamp(_ n: Int) -> Int { min(max(n, 1), maxCount) }

    /// The request with the count and the keep-going rule added. One post is sent as typed.
    public static func prompt(_ ask: String, count: Int) -> String {
        let n = clamp(count)
        guard n > 1 else { return ask }
        return "\(ask)\n\nMake \(n) separate posts in this one run, each with its own hook and a different angle (not the same post reworded). "
            + "If one post fails, carry on with the rest. At the end, tell me in one line how many you made and why any failed."
    }

    /// How long a run may take before it is stopped: more posts need more time.
    public static func timeout(count: Int) -> TimeInterval {
        TimeInterval(20 + max(0, clamp(count) - 3) * 4) * 60
    }

    /// "Making 7 of 10", shown while the run goes on.
    public static func progress(made: Int, of total: Int) -> String {
        "Making \(min(made + 1, total)) of \(total)"
    }

    /// "9 made, 1 failed: <reason>" at the end; nil for a single post.
    public static func summary(made: Int, of total: Int, cancelled: Bool, reason: String?) -> String? {
        guard total > 1 else { return nil }
        let made = min(made, total)
        if cancelled { return "Stopped: \(made) of \(total) made" }
        let failed = total - made
        if failed == 0 { return "\(made) made" }
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "\(made) made, \(failed) failed" + (trimmed.isEmpty ? "" : ": \(trimmed)")
    }
}
