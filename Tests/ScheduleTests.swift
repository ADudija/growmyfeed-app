import XCTest

final class ScheduleTests: XCTestCase {
    func testOptionsRoundTripInDraft() throws {
        var d = Draft(id: "a", title: "T", caption: "c", slides: [])
        d.scheduleOptions = ScheduleOptions(accountID: "x", mode: .drafts, visibility: .onlyMe, offMac: true)
        let back = try JSONDecoder().decode(Draft.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back.scheduleOptions, d.scheduleOptions)
    }

    func testOldDraftHasNoOptions() throws {
        let json = #"{"id":"a","title":"T","caption":"c","created":0,"status":"waiting","slides":[]}"#
        let d = try JSONDecoder().decode(Draft.self, from: Data(json.utf8))
        XCTAssertNil(d.scheduleOptions)
        XCTAssertNil(d.serverPostedAt)
    }

    func testTikTokFirst() {
        let s = LocalScheduleService()
        XCTAssertTrue(s.supports(.tiktok))
        XCTAssertFalse(s.supports(.instagram))
    }

    func testStubKeepsAndCancelsJobs() async throws {
        let s = LocalScheduleService()
        try await s.submit(draftID: "a", at: Date(), options: ScheduleOptions())
        let n1 = await s.jobs.count
        XCTAssertEqual(n1, 1)
        try await s.cancel(draftID: "a")
        let n2 = await s.jobs.count
        XCTAssertEqual(n2, 0)
    }

    func testOffResultLine() {
        var d = Draft(id: "a", title: "T", caption: "c", slides: [])
        XCTAssertNil(ScheduleCopy.offResult(d))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        d.serverPostedAt = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 9, minute: 0))
        XCTAssertEqual(ScheduleCopy.offResult(d, calendar: cal), "Posted 09:00 while your Mac was off")
    }
}
