import XCTest

final class BlueprintTests: XCTestCase {
    func testStartersLoad() {
        let all = BlueprintLibrary.starters()
        XCTAssertGreaterThanOrEqual(all.count, 40)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "ids must be unique")
        XCTAssertGreaterThanOrEqual(Set(all.map(\.niche)).count, 10)
        for b in all {
            XCTAssertEqual(b.slides.first?.role, .hook, b.id)
            XCTAssertTrue((3...8).contains(b.slideCount), b.id)
            XCTAssertTrue(["outline", "shadow", "box"].contains(b.style), b.id)
            XCTAssertFalse(b.why.isEmpty, b.id)
        }
    }

    func testListByNicheAndGet() {
        let lib = BlueprintLibrary()
        XCTAssertEqual(lib.list(niche: "FITNESS").count, 4)
        XCTAssertEqual(lib.list(niche: nil).count, lib.list(niche: "").count)
        XCTAssertNotNil(lib.get("skin-order"))
        XCTAssertNil(lib.get("missing"))
        XCTAssertTrue(lib.get("skin-order")!.prompt.contains("1. hook:"))
    }

    func testSavedImportsComeFirstAndSurviveReload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-bp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = BlueprintLibrary(storeRoot: dir)
        let b = Blueprint(id: "imp-1", niche: "Imported", title: "T", hook: "H", why: "W", slides: [BlueprintSlide(role: .hook, pattern: "x")])
        try lib.save(b)
        try lib.save(b)
        XCTAssertEqual(BlueprintLibrary(storeRoot: dir).saved(), [b])
        XCTAssertEqual(BlueprintLibrary(storeRoot: dir).all().first, b)
        XCTAssertTrue(BlueprintLibrary(storeRoot: dir).niches.contains("Imported"))
    }

    func testTikTokPhotoPostParsing() throws {
        XCTAssertNotNil(TikTokPostParser.postURL("https://www.tiktok.com/@a/photo/123"))
        XCTAssertNotNil(TikTokPostParser.postURL("https://vm.tiktok.com/abc/"))
        XCTAssertNil(TikTokPostParser.postURL("https://evil.com/tiktok.com/x"))
        XCTAssertNil(TikTokPostParser.postURL("https://nottiktok.com/a"))
        XCTAssertNil(TikTokPostParser.postURL("hello"))
        let page = #"{"x":{"itemStruct":{"desc":"3 tea tips","imagePost":{"images":[{"imageURL":{"urlList":["https://a/1.jpg"]}},{"imageURL":{"urlList":["https://a/2.jpg"]}},{"imageURL":{"urlList":["https://a/3.jpg"]}}]}}}}"#
        let post = try XCTUnwrap(TikTokPostParser.photoPost(fromJSON: ["not json", page]))
        XCTAssertEqual(post.caption, "3 tea tips")
        XCTAssertEqual(post.imageURLs.count, 3)
        XCTAssertNil(TikTokPostParser.photoPost(fromJSON: [#"{"desc":"a video","video":{}}"#]))
        let url = "https://www.tiktok.com/@a/photo/123"
        let b = TikTokPostParser.blueprint(from: post, slideTexts: ["Tea tips", "Use less", ""], url: url)
        XCTAssertEqual(b.slides.map(\.role), [.hook, .point, .cta])
        XCTAssertEqual(b.slideCount, 3)
        XCTAssertEqual(b.title, "Tea tips")
        XCTAssertTrue(b.slides[2].pattern.contains("no readable text"))
        XCTAssertEqual(b.id, TikTokPostParser.blueprint(from: post, slideTexts: [], url: url).id)
    }
}
