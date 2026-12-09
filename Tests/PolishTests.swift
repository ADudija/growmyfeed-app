import XCTest

final class PolishTests: XCTestCase {
    func testParseCount() {
        XCTAssertEqual(Insights.parseCount("1200"), 1200)
        XCTAssertEqual(Insights.parseCount(" 1,200 "), 1200)
        XCTAssertEqual(Insights.parseCount("1.200"), 1200)
        XCTAssertEqual(Insights.parseCount("1 200 000"), 1_200_000)
        XCTAssertEqual(Insights.parseCount("12k"), 12_000)
        XCTAssertEqual(Insights.parseCount("1.2K"), 1_200)
        XCTAssertEqual(Insights.parseCount("1,5k"), 1_500)
        XCTAssertEqual(Insights.parseCount("2m"), 2_000_000)
        XCTAssertEqual(Insights.parseCount("0"), 0)
        for bad in ["", "abc", "1.5", "12,34", "k", "-3", "1e3", "0x10", "12 views"] {
            XCTAssertNil(Insights.parseCount(bad), bad)
        }
    }

    func testStatusDatesAndOldJSON() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-polish-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = DraftStore(root: tmp)
        let d = try store.create(title: "T", caption: "c", slides: [Slide(imagePath: "", text: "hi")])
        try store.setStatus(d.id, .approved)
        let approved = try store.get(d.id)
        let approvedAt = try XCTUnwrap(approved.approvedAt)
        XCTAssertNil(approved.postedAt)
        try store.setStatus(d.id, .posted)
        let posted = try store.get(d.id)
        XCTAssertEqual(posted.approvedAt, approvedAt)          // marking posted keeps when it was kept
        XCTAssertNotNil(posted.postedAt)
        try store.setStatus(d.id, .approved)                   // "Not posted yet"
        XCTAssertNil(try store.get(d.id).postedAt)
        try store.setStatus(d.id, .waiting)
        let waiting = try store.get(d.id)
        XCTAssertNil(waiting.approvedAt)
        XCTAssertNil(waiting.decided)

        // A draft.json from before these fields still decodes.
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: store.folder(for: d.id).appendingPathComponent("draft.json"))) as! [String: Any]
        for k in ["approvedAt", "postedAt", "approvedFolderPath"] { json.removeValue(forKey: k) }
        let old = try DraftStore.decoder.decode(Draft.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.approvedFolderPath)
        XCTAssertEqual(old.id, d.id)
    }

    func testInsightsUseWhenItWasPosted() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func at(_ day: Int, _ hour: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))! }
        var d = Draft(id: "a", title: "A", caption: "", slides: [])
        d.stats = PostStats(views: 100, likes: 0, saves: 0, shares: 0)
        d.decided = at(25, 22)      // overwritten by mark-posted late at night
        d.scheduled = at(23, 9)     // planned Monday morning
        XCTAssertEqual(Insights.compute([d], calendar: cal).byTime.first?.label, "Morning")
        XCTAssertEqual(Insights.compute([d], calendar: cal).byWeekday.first?.label, "Monday")
        d.postedAt = at(24, 19)     // actually marked posted Tuesday evening
        XCTAssertEqual(Insights.compute([d], calendar: cal).byTime.first?.label, "Evening")
        XCTAssertEqual(Insights.compute([d], calendar: cal).byWeekday.first?.label, "Tuesday")
        d.postedAt = nil
        d.scheduled = nil
        XCTAssertEqual(Insights.compute([d], calendar: cal).byTime.first?.label, "Evening")
    }

    func testMorningSchedule() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))! }
        XCTAssertFalse(MorningSchedule.isDue(now: at(26, 7, 0), lastRun: nil, calendar: cal))         // before 07:30
        XCTAssertTrue(MorningSchedule.isDue(now: at(26, 7, 30), lastRun: nil, calendar: cal))
        XCTAssertTrue(MorningSchedule.isDue(now: at(26, 9), lastRun: at(25, 7, 31), calendar: cal))   // yesterday's run
        XCTAssertFalse(MorningSchedule.isDue(now: at(26, 9), lastRun: at(26, 7, 31), calendar: cal))  // already ran today
        XCTAssertTrue(MorningSchedule.isDue(now: at(26, 9), lastRun: at(26, 6, 0), calendar: cal))    // ran before today's slot
    }
}
