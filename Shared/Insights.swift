import Foundation

/// What the user's recorded post numbers say. Pure, so the app and `what_works` share it.
public struct Insights: Sendable {
    public enum TimeBucket: String, CaseIterable, Sendable {
        case morning, afternoon, evening

        static func of(_ date: Date, calendar: Calendar = .current) -> TimeBucket {
            let h = calendar.component(.hour, from: date)
            return h < 12 ? .morning : h < 17 ? .afternoon : .evening
        }
    }

    public struct Group: Equatable, Sendable {
        public var label: String
        public var posts: Int
        public var averageViews: Int
    }

    static let weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    /// Posts that have numbers.
    public var count: Int
    public var top: [Draft]
    public var averageViews: Int
    /// saves / views over all posts, 0 when there are no views.
    public var saveRate: Double
    public var byWeekday: [Group]
    public var byTime: [Group]
    public var bySlides: [Group]
    public var byHook: [Group] = []
    public var byHour: [Group] = []
    public var totalViews = 0, totalLikes = 0, totalSaves = 0
    /// Views of the latest posts, oldest first: the sparkline.
    public var trend: [Int] = []

    /// Below this many posts the patterns are only a hint.
    public static let minPosts = 3
    public static let confidentPosts = 10

    /// The hour (0...23) whose posts got the most views on average; nil until there are enough posts.
    public var bestHour: Int? {
        guard hasPatterns, let g = Self.best(byHour) else { return nil }
        return Int(g.label.prefix(2))
    }

    /// How a title opens: a number ("3 mistakes"), a question, a how/why, or a plain statement.
    public static func hookStyle(_ title: String) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasSuffix("?") { return "Question" }
        if t.first?.isNumber == true { return "Number list" }
        if ["how ", "why ", "what "].contains(where: t.hasPrefix) { return "How or why" }
        return "Statement"
    }

    public var hasPatterns: Bool { count >= Self.minPosts }
    public var isEarly: Bool { count < Self.confidentPosts }

    public static func compute(_ drafts: [Draft], calendar: Calendar = .current) -> Insights {
        let posts = drafts.filter { $0.stats != nil }
        func views(_ d: Draft) -> Int { d.stats?.views ?? 0 }
        let totalViews = posts.reduce(0) { $0 + views($1) }
        let totalSaves = posts.reduce(0) { $0 + ($1.stats?.saves ?? 0) }

        func groups(_ key: (Draft) -> (order: Int, label: String)?) -> [Group] {
            var buckets: [Int: (label: String, views: [Int])] = [:]
            for d in posts {
                guard let k = key(d) else { continue }
                buckets[k.order, default: (k.label, [])].views.append(views(d))
            }
            return buckets.keys.sorted().map { k in
                let b = buckets[k]!
                return Group(label: b.label, posts: b.views.count, averageViews: b.views.reduce(0, +) / b.views.count)
            }
        }

        let byWeekday = groups { d in
            guard let when = d.postTime else { return nil }
            let i = (calendar.component(.weekday, from: when) + 5) % 7
            return (i, Self.weekdays[i])
        }
        let byTime = groups { d in
            guard let when = d.postTime else { return nil }
            let b = TimeBucket.of(when, calendar: calendar)
            return (TimeBucket.allCases.firstIndex(of: b) ?? 0, b.rawValue.capitalized)
        }
        let bySlides = groups { d in
            let n = d.slides.count
            let order = min(max(n, 3), 6)
            return (order, order == 6 ? "6+ slides" : order == 3 ? "3 or fewer slides" : "\(order) slides")
        }

        let byHour = groups { d in
            guard let when = d.postTime else { return nil }
            let h = calendar.component(.hour, from: when)
            return (h, String(format: "%02d:00", h))
        }
        let hookNames = ["Number list", "Question", "How or why", "Statement"]
        let byHook = groups { d in
            let h = Self.hookStyle(d.title)
            return (hookNames.firstIndex(of: h) ?? 0, h)
        }
        let sums = (views: totalViews, likes: posts.reduce(0) { $0 + ($1.stats?.likes ?? 0) }, saves: totalSaves)
        let trend = posts.sorted { ($0.postTime ?? $0.created) < ($1.postTime ?? $1.created) }.suffix(12).map(views)

        return Insights(
            count: posts.count,
            top: Array(posts.sorted { views($0) > views($1) }.prefix(3)),
            averageViews: posts.isEmpty ? 0 : totalViews / posts.count,
            saveRate: totalViews > 0 ? Double(totalSaves) / Double(totalViews) : 0,
            byWeekday: byWeekday, byTime: byTime, bySlides: bySlides, byHook: byHook, byHour: byHour,
            totalViews: sums.views, totalLikes: sums.likes, totalSaves: sums.saves, trend: trend)
    }

    /// Reads a number the way people type it: "1200", "1,200", "1 200", "1.200", "12k", "1.2k", "3m".
    /// Nil when it is not a whole number.
    public static func parseCount(_ text: String) -> Int? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for sep in [" ", "_", "\u{a0}", "\u{202f}", "'", "\u{2019}"] { s = s.replacingOccurrences(of: sep, with: "") }
        var multiplier = 1.0
        if s.hasSuffix("k") { multiplier = 1_000; s.removeLast() }
        else if s.hasSuffix("m") { multiplier = 1_000_000; s.removeLast() }
        guard !s.isEmpty else { return nil }
        if multiplier > 1 {
            s = s.replacingOccurrences(of: ",", with: ".")
            guard s.allSatisfy({ "0123456789.".contains($0) }), let v = Double(s), v.isFinite, v >= 0, v * multiplier < 1e12 else { return nil }
            return Int((v * multiplier).rounded())
        }
        if s.contains(",") || s.contains(".") {
            // Only as thousands separators: 1,200 or 1.200.000.
            let sep: Character = s.contains(",") ? "," : "."
            let groups = s.split(separator: sep, omittingEmptySubsequences: false)
            guard groups.count > 1, (1...3).contains(groups[0].count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
            s = groups.joined()
        }
        guard s.count <= 12, s.allSatisfy({ "0123456789".contains($0) }) else { return nil }
        return Int(s)
    }

    public static func best(_ groups: [Group]) -> Group? { groups.max { $0.averageViews < $1.averageViews } }

    /// Text for the agent. Empty when nothing is recorded.
    public var summary: String {
        guard count > 0 else { return "" }
        var lines = ["Post stats (\(count) post\(count == 1 ? "" : "s") with numbers):"]
        lines.append("Average views \(averageViews), save rate \(Int((saveRate * 100).rounded()))%.")
        lines.append("Top posts:")
        for d in top { lines.append("  - \(d.title): \(d.stats?.views ?? 0) views, \(d.stats?.saves ?? 0) saves") }
        if let g = Self.best(byWeekday) { lines.append("Best weekday: \(g.label), \(g.averageViews) views on average (\(g.posts) posts).") }
        if let g = Self.best(byTime) { lines.append("Best time of day: \(g.label), \(g.averageViews) views on average (\(g.posts) posts).") }
        if let g = Self.best(bySlides) { lines.append("Best slide count: \(g.label), \(g.averageViews) views on average (\(g.posts) posts).") }
        if hasPatterns, let g = Self.best(byHook) { lines.append("Best hook style: \(g.label), \(g.averageViews) views on average (\(g.posts) posts).") }
        if let h = bestHour { lines.append(String(format: "Best hour: %02d:00.", h)) }
        if isEarly { lines.append("Early signal, based on \(count) posts.") }
        return lines.joined(separator: "\n")
    }
}


/// When "Make drafts every morning" should run.
public enum MorningSchedule {
    public static let hour = 7
    public static let minute = 30

    /// Due when it is past 07:30 and no run happened since today's 07:30.
    public static func isDue(now: Date, lastRun: Date?, calendar: Calendar = .current) -> Bool {
        guard let slot = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now), now >= slot else { return false }
        guard let lastRun else { return true }
        return lastRun < slot
    }
}
