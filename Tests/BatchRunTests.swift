import XCTest

final class BatchRunTests: XCTestCase {
    func testPromptAddsCountOnlyForMany() {
        XCTAssertEqual(BatchRun.prompt("Make posts", count: 1), "Make posts")
        let p = BatchRun.prompt("Make posts", count: 5)
        XCTAssertTrue(p.contains("Make 5 separate posts"))
        XCTAssertTrue(p.contains("carry on with the rest"))
        XCTAssertTrue(BatchRun.prompt("x", count: 99).contains("Make 10 separate"))
    }

    func testProgressAndSummary() {
        XCTAssertEqual(BatchRun.progress(made: 6, of: 10), "Making 7 of 10")
        XCTAssertEqual(BatchRun.progress(made: 10, of: 10), "Making 10 of 10")
        XCTAssertEqual(BatchRun.summary(made: 9, of: 10, cancelled: false, reason: "rate limit"), "9 made, 1 failed: rate limit")
        XCTAssertEqual(BatchRun.summary(made: 10, of: 10, cancelled: false, reason: nil), "10 made")
        XCTAssertEqual(BatchRun.summary(made: 4, of: 10, cancelled: true, reason: nil), "Stopped: 4 of 10 made")
        XCTAssertEqual(BatchRun.summary(made: 2, of: 3, cancelled: false, reason: " "), "2 made, 1 failed")
        XCTAssertNil(BatchRun.summary(made: 0, of: 1, cancelled: false, reason: nil))
    }

    func testTimeoutGrows() {
        XCTAssertEqual(BatchRun.timeout(count: 3), 20 * 60)
        XCTAssertEqual(BatchRun.timeout(count: 10), 48 * 60)
    }
}
