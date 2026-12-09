import Foundation

/// One tap in an empty Magic chat: what it says, what it makes, and the message it sends.
public struct Starter: Identifiable, Equatable {
    public let id: String
    public let icon: String
    public let title: String
    public let line: String
    public let prompt: String

    public init(id: String, icon: String, title: String, line: String, prompt: String) {
        self.id = id; self.icon = icon; self.title = title; self.line = line; self.prompt = prompt
    }
}

/// Picks the starter cards from what the app already knows. Pure, so it is easy to test.
public enum MagicStarters {
    public static let maxCards = 6

    /// A blueprint niche named in the brief ("skincare" in "I sell skincare for dry skin").
    public static func niche(in about: String, from niches: [String]) -> String? {
        let text = about.lowercased()
        return niches.first { text.contains($0.lowercased()) }
    }

    public static func make(bestTitle: String?, trendTopic: String, canSeeTrends: Bool, blueprints: [Blueprint]) -> [Starter] {
        var out: [Starter] = []
        if let bestTitle, !bestTitle.isEmpty {
            out.append(Starter(id: "best", icon: "trophy", title: "More like my best post",
                               line: "New posts built on what \"\(bestTitle)\" did right.",
                               prompt: "Look at what worked for me and make new posts in the style of my best one, \"\(bestTitle)\". Keep what made it work, with a fresh topic."))
        }
        if canSeeTrends {
            let about = trendTopic.isEmpty ? "my niche" : trendTopic
            out.append(Starter(id: "trending", icon: "flame",
                               title: trendTopic.isEmpty ? "What's trending this week" : "What's trending in \(trendTopic) this week",
                               line: "Posts that ride what people are watching now.",
                               prompt: "Check what's trending this week for \(about) and make posts that use it, in my own voice."))
        }
        for b in blueprints.filter({ !$0.title.contains("[") && !$0.why.contains("[") }).prefix(2) {
            out.append(Starter(id: "bp-" + b.id, icon: "wand.and.stars", title: "Remake: \(b.title)", line: b.why, prompt: b.prompt))
        }
        let generic = [
            Starter(id: "bts", icon: "camera", title: "Behind the scenes", line: "A real look at how you work.",
                    prompt: "Make a behind the scenes post about how I work, honest and a little personal."),
            Starter(id: "tip", icon: "lightbulb", title: "A quick tip", line: "One useful thing, saved in seconds.",
                    prompt: "Make a post with one quick tip people can use today."),
            Starter(id: "week", icon: "calendar", title: "My week", line: "What happened, in a few slides.",
                    prompt: "Make a post about my week."),
        ]
        for g in generic where out.count < maxCards { out.append(g) }
        return Array(out.prefix(maxCards))
    }

    public static let followUps: [(title: String, prompt: String)] = [
        ("Make them shorter", "Make the posts I just got shorter, with fewer words on each slide. Make new versions and leave the originals."),
        ("Different hook", "Give the posts I just got a different first slide, a new hook each. Make new versions and leave the originals."),
        ("3 more", "Make 3 more posts like the ones you just made, each with a new angle."),
        ("Schedule all for this week", "Plan the posts I just got across this week, one a day at the best time you know of."),
    ]
}
