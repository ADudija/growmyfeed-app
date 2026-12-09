import XCTest
import ImageIO

final class ApproverTests: XCTestCase {
    var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-appr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    private func make(_ store: DraftStore, caption: String = "cap") throws -> Draft {
        try store.create(title: "Tea", caption: caption, slides: [Slide(imagePath: "", text: "One")])
    }

    func testDoubleApproveMakesNoSecondFolder() throws {
        let store = DraftStore(root: tmp.appendingPathComponent("s"))
        let out = tmp.appendingPathComponent("out")
        let a = Approver(store: store, outputRoot: out)
        let d = try make(store)
        let first = try a.approve(d.id)
        let second = try a.approve(d.id)
        XCTAssertEqual(first, second)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path).count, 1)
        XCTAssertEqual(try store.get(d.id).approvedFolderPath, first.path)
    }

    func testReexportRefreshesInPlace() throws {
        let store = DraftStore(root: tmp.appendingPathComponent("s"))
        let out = tmp.appendingPathComponent("out")
        let a = Approver(store: store, outputRoot: out)
        let d = try make(store)
        let dest = try a.approve(d.id)
        var cur = try store.get(d.id)
        cur.caption = "new caption"
        try store.save(cur)
        try a.reexport(d.id)
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("caption.txt"), encoding: .utf8), "new caption")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path).count, 1)
    }

    func testUnapproveRemovesFolderAndRestoresWaiting() throws {
        let store = DraftStore(root: tmp.appendingPathComponent("s"))
        let out = tmp.appendingPathComponent("out")
        let a = Approver(store: store, outputRoot: out)
        let d = try make(store)
        let dest = try a.approve(d.id)
        try a.unapprove(d.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
        let back = try store.get(d.id)
        XCTAssertEqual(back.status, .waiting)
        XCTAssertNil(back.approvedFolderPath)
        // approving again reuses the plain folder name, not "-2"
        XCTAssertEqual(try a.approve(d.id).lastPathComponent, dest.lastPathComponent)
    }
}
