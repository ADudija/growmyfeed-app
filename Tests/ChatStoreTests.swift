import XCTest

final class ChatStoreTests: XCTestCase {
    var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-chats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    func chat(_ prompt: String, started: Date, updated: Date, past: [PastTurn] = []) -> SavedChat {
        SavedChat(id: nil, title: nil, created: started, updated: updated, prompt: prompt, log: [RunLine(id: 1, text: "hi")],
                  started: started, ok: true, cancelled: false, past: past)
    }

    func testSaveLoadListRenameDelete() {
        let store = ChatStore(root: tmp)
        let now = Date()
        let a = ChatStore.newID(), b = ChatStore.newID()
        store.save(chat("Make 3 posts about tea", started: now.addingTimeInterval(-500), updated: now.addingTimeInterval(-400)), id: a)
        store.save(chat("Posts about coffee", started: now.addingTimeInterval(-100), updated: now.addingTimeInterval(-50)), id: b)
        XCTAssertEqual(store.ids(), [b, a], "newest activity first")
        XCTAssertEqual(store.load(a)?.prompt, "Make 3 posts about tea")
        store.rename(a, to: "  Tea week ")
        XCTAssertEqual(store.load(a)?.displayTitle, "Tea week")
        store.rename(a, to: " ")
        XCTAssertEqual(store.load(a)?.displayTitle, "Make 3 posts about tea")
        store.delete(a)
        XCTAssertEqual(store.ids(), [b])
        XCTAssertNil(store.load("../etc/passwd"))
        store.delete("../x")
    }

    func testTitleUsesFirstMessageAndDraftCountUsesTurnWindows() {
        let now = Date()
        let t1 = PastTurn(prompt: "First ask", log: [], started: now.addingTimeInterval(-1000), ended: now.addingTimeInterval(-900), ok: true, cancelled: false)
        let c = chat("Second ask", started: now.addingTimeInterval(-300), updated: now.addingTimeInterval(-200), past: [t1])
        XCTAssertEqual(c.displayTitle, "First ask")
        let dates = [now.addingTimeInterval(-950), now.addingTimeInterval(-920), now.addingTimeInterval(-250), now.addingTimeInterval(-10), now.addingTimeInterval(-2000)]
        XCTAssertEqual(c.draftCount(created: dates), 3)
        let long = chat(String(repeating: "word ", count: 40), started: now, updated: now)
        XCTAssertLessThanOrEqual(long.displayTitle.count, 60)
    }

    func testSummaries() {
        let store = ChatStore(root: tmp)
        let now = Date()
        let id = ChatStore.newID()
        store.save(chat("Hello", started: now.addingTimeInterval(-60), updated: now.addingTimeInterval(-30)), id: id)
        let s = store.summaries(draftDates: [now.addingTimeInterval(-45), now.addingTimeInterval(-5000)])
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].title, "Hello")
        XCTAssertEqual(s[0].draftCount, 1)
    }

    func testMigratesOldMagicJSON() throws {
        let store = ChatStore(root: tmp)
        let old = chat("Old chat", started: Date().addingTimeInterval(-3600), updated: Date())
        // The old file had no id/title/dates beyond started, and used the default date format.
        try JSONEncoder().encode(old).write(to: tmp.appendingPathComponent("magic.json"))
        let id = try XCTUnwrap(store.migrateLegacy())
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("magic.json").path))
        XCTAssertEqual(store.ids(), [id])
        XCTAssertEqual(store.load(id)?.prompt, "Old chat")
        XCTAssertEqual(store.load(id)?.id, id)
        XCTAssertNil(store.migrateLegacy(), "nothing left to move")
    }
}
