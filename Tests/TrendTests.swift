import XCTest

final class TrendTests: XCTestCase {
    var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-trend-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    let body = Data("""
    {"client_context":{"country":"AL","country_from_ip":"US"},
     "resource_response":{"data":{"results":[
      {"type":"pin","id":"1","grid_title":"Small hook","reaction_counts":{"1":95},"images":{"474x":{"url":"https://i/a.jpg"}}},
      {"type":"pin","id":"2","grid_title":"","title":"","description":"  desc line ","reaction_counts":{"1":2001,"7":1},"images":{"236x":{"url":"https://i/b.jpg"}}},
      {"type":"pin","id":"3","is_promoted":true,"grid_title":"Ad","images":{"474x":{"url":"https://i/c.jpg"}}},
      {"type":"story","id":"4","images":{}}
    ]}}}
    """.utf8)

    func testParsePinterest() throws {
        let r = try TrendSource.parsePinterest(body)
        XCTAssertEqual(r.country, "US")
        XCTAssertEqual(r.items.map(\.url), ["https://www.pinterest.com/pin/1/", "https://www.pinterest.com/pin/2/"])
        XCTAssertEqual(r.items[1].likes, 2002)
        XCTAssertEqual(r.items[1].hook, "desc line")
        XCTAssertEqual(r.items[0].thumbnail, "https://i/a.jpg")
        XCTAssertThrowsError(try TrendSource.parsePinterest(Data("{}".utf8)))
    }

    func testRegion() {
        XCTAssertTrue(RegionCheck(country: "us").isUS)
        XCTAssertFalse(RegionCheck(country: "AL").isUS)
        XCTAssertFalse(RegionCheck(country: nil).isUS)
        XCTAssertTrue(RegionCheck(country: "AL").note.contains("VPN"))
    }

    func testCacheRankingAndExpiry() throws {
        let src = TrendSource(storeRoot: tmp)
        let items = [TrendItem(platform: "pinterest", url: "u1", hook: "a", slides: nil, views: nil, likes: 5, thumbnail: nil),
                     TrendItem(platform: "pinterest", url: "u2", hook: "b", slides: 4, views: nil, likes: 50, thumbnail: nil)]
        let now = Date()
        src.store(TrendResult(items: items, region: RegionCheck(country: "US"), notes: [], fetchedAt: now), "Tea", "pinterest")
        let r = try src.find("tea", platform: "pinterest", limit: 5, now: now.addingTimeInterval(3600))
        XCTAssertEqual(r.items.map(\.url), ["u2", "u1"])
        XCTAssertTrue(r.region.isUS)
        XCTAssertNotNil(src.cached("tea", "pinterest", now: now.addingTimeInterval(5 * 3600)))
        XCTAssertNil(src.cached("tea", "pinterest", now: now.addingTimeInterval(7 * 3600)))
        XCTAssertTrue(r.agentText.contains("made_like"))
        XCTAssertTrue(r.agentText.contains("50 likes, 4 slides"))
    }

    func testTikTokFailsSoft() throws {
        let r = try TrendSource(storeRoot: tmp).find("tea", platform: "tiktok")
        XCTAssertTrue(r.items.isEmpty)
        XCTAssertTrue(r.notes.joined().contains("TikTok"))
        XCTAssertThrowsError(try TrendSource(storeRoot: tmp).find("tea", platform: "x"))
        XCTAssertThrowsError(try TrendSource(storeRoot: tmp).find("  "))
    }
}
