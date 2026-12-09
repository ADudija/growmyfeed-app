import XCTest

final class MagicStartersTests: XCTestCase {
    private let bps = Array(BlueprintLibrary.starters().prefix(2))

    func testAtMostSixAndNoBestWithoutNumbers() {
        let s = MagicStarters.make(bestTitle: nil, trendTopic: "", canSeeTrends: false, blueprints: bps)
        XCTAssertLessThanOrEqual(s.count, 6)
        XCTAssertFalse(s.contains { $0.id == "best" })
        XCTAssertFalse(s.contains { $0.id == "trending" })
        XCTAssertEqual(Set(s.map(\.id)).count, s.count)
    }

    func testFullSetIsCapped() {
        let s = MagicStarters.make(bestTitle: "3 mistakes", trendTopic: "skincare", canSeeTrends: true, blueprints: bps)
        XCTAssertEqual(s.count, 6)
        XCTAssertEqual(s.first?.id, "best")
        XCTAssertEqual(s[1].title, "What's trending in skincare this week")
    }

    func testNicheFromBrief() {
        XCTAssertEqual(MagicStarters.niche(in: "I sell Skincare for dry skin.", from: ["Fitness", "Skincare"]), "Skincare")
        XCTAssertNil(MagicStarters.niche(in: "Plants", from: ["Fitness"]))
    }

    func testNoTemplatePlaceholders() {
        let s = MagicStarters.make(bestTitle: "x", trendTopic: "t", canSeeTrends: true, blueprints: BlueprintLibrary.starters())
        XCTAssertTrue(s.contains { $0.id.hasPrefix("bp-") })
        for c in s { for text in [c.title, c.line] { XCTAssertFalse(text.contains("[") || text.contains("]"), text) } }
    }

    func testPlainWords() {
        let words = MagicStarters.make(bestTitle: "x", trendTopic: "t", canSeeTrends: true, blueprints: bps).flatMap { [$0.title, $0.line] }
            + MagicStarters.followUps.map(\.title)
        for w in ["MCP", "prompt", "agent run"] { XCTAssertFalse(words.contains { $0.contains(w) }, w) }
    }
}
