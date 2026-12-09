import XCTest
import ImageIO

final class CoreTests: XCTestCase {
    var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    func makeImage() throws -> String {
        let ctx = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.9, green: 0.6, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let url = tmp.appendingPathComponent("in-\(UUID().uuidString.prefix(4)).png")
        try SlideRenderer.pngData(ctx.makeImage()!)!.write(to: url)
        return url.path
    }

    func testRendererSizes() throws {
        let path = try makeImage()
        for style in SlideStyle.allCases {
            let img = try XCTUnwrap(SlideRenderer.render(imagePath: path, text: "Five tea tricks you never knew", style: style))
            XCTAssertEqual(img.width, 1080)
            XCTAssertEqual(img.height, 1920)
            let crop = try XCTUnwrap(SlideRenderer.feedCrop(img))
            XCTAssertEqual(crop.width, 1080)
            XCTAssertEqual(crop.height, 1350)
        }
    }

    func testStoreRoundTrip() throws {
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let path = try makeImage()
        let d = try store.create(title: "Tea", caption: "cap", slides: [Slide(imagePath: path, text: "Hi", style: .box)])
        let got = try store.get(d.id)
        XCTAssertEqual(got.title, "Tea")
        XCTAssertEqual(got.slides.first?.style, .box)
        XCTAssertEqual(try store.list().map(\.id), [d.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.slidePNG(draftID: d.id, index: 0).path))
        try store.setStatus(d.id, .skipped)
        XCTAssertEqual(try store.list(status: .waiting).count, 0)
        XCTAssertEqual(try store.list(status: .skipped).count, 1)
    }

    func testApproveWritesFolder() throws {
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let out = tmp.appendingPathComponent("Approved")
        let path = try makeImage()
        let d = try store.create(title: "Tea Shop: Café!", caption: "my caption", slides: [
            Slide(imagePath: path, text: "One"), Slide(imagePath: path, text: "Two")])
        let dest = try Approver(store: store, outputRoot: out).approve(d.id)
        XCTAssertTrue(dest.lastPathComponent.hasSuffix("-tea-shop-cafe"))
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("caption.txt"), encoding: .utf8), "my caption")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("slide-2.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("feed-4x5/slide-1.png").path))
        XCTAssertEqual(try store.get(d.id).status, .approved)
    }

    func testBriefRoundTrip() throws {
        let brief = FeedBrief(about: "Kettle, tea shop", voice: ["Calm", "Friendly"], platforms: ["Instagram"], language: "English")
        try brief.save(to: tmp)
        XCTAssertEqual(FeedBrief.load(from: tmp), brief)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("brief.json").path))
        XCTAssertNil(FeedBrief.load(from: tmp.appendingPathComponent("nowhere")))
    }

    func testFakeLicenseStates() async {
        let svc = FakeLicenseService(thisMacName: "Test Mac")
        let ok = await svc.activate(key: " gmf-test-test-test ").isActivated
        XCTAssertTrue(ok)
        let bad = await svc.activate(key: "nope")
        XCTAssertEqual(bad, .wrongKey(key: "NOPE"))
        guard case .tooManyMacs(let key, let macs) = await svc.activate(key: FakeLicenseService.fullKey) else { return XCTFail("expected tooManyMacs") }
        XCTAssertEqual(macs.count, 2)
        let freed = await svc.deactivate(macID: "imac", forKey: key).isActivated
        XCTAssertTrue(freed)
    }

    func testPositionRendersAndRoundTrips() throws {
        let path = try makeImage()
        // First and last row (from the top) that contain white box pixels.
        func textRows(_ p: SlidePosition) throws -> (top: Int, bottom: Int) {
            let img = try XCTUnwrap(SlideRenderer.render(imagePath: path, text: "Hi", style: .box, position: p))
            let data = try XCTUnwrap(img.dataProvider?.data) as Data
            let bpr = img.bytesPerRow
            var rows: [Int] = []
            for y in 0..<img.height {
                for x in stride(from: 0, to: img.width, by: 4) {
                    let o = y * bpr + x * 4
                    if data[o] > 240 && data[o + 1] > 240 && data[o + 2] > 240 { rows.append(y); break }
                }
            }
            return (rows.first ?? -1, rows.last ?? -1)
        }
        let top = try textRows(.top), mid = try textRows(.middle), bottom = try textRows(.bottom)
        XCTAssertGreaterThan(top.top, -1)
        XCTAssertLessThan(top.top, mid.top)
        XCTAssertLessThan(mid.top, bottom.top)
        XCTAssertLessThanOrEqual(bottom.bottom, 1920 - Int(SlideRenderer.safeBottom) + 40)

        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let d = try store.create(title: "T", caption: "", why: "because", slides: [Slide(imagePath: path, text: "A", position: .bottom)])
        let got = try store.get(d.id)
        XCTAssertEqual(got.slides[0].position, .bottom)
        XCTAssertEqual(got.why, "because")
        // An old draft.json without position and why still decodes.
        let old = #"{"id":"x","title":"t","caption":"","created":"2026-11-01T10:00:00Z","status":"waiting","slides":[{"imagePath":"a.png","text":"a","style":"box"}]}"#
        let dec = try DraftStore.decoder.decode(Draft.self, from: Data(old.utf8))
        XCTAssertEqual(dec.slides[0].position, .middle)
        XCTAssertNil(dec.why)
    }

    func testUpdateCopiesPickedImage() throws {
        let store = DraftStore(root: tmp.appendingPathComponent("store"))
        let a = try makeImage(), b = try makeImage()
        var d = try store.create(title: "T", caption: "", slides: [Slide(imagePath: a, text: "A")])
        d.slides[0].imagePath = b
        d.slides[0].position = .top
        let saved = try store.update(d)
        XCTAssertFalse(saved.slides[0].imagePath.hasPrefix("/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.folder(for: d.id).appendingPathComponent(saved.slides[0].imagePath).path))
    }

    func testLicenseKeyFormat() {
        XCTAssertEqual(LicenseKeyFormat.format("  gmf-Test-1234\n"), "gmf-Test-1234")
        XCTAssertEqual(LicenseKeyFormat.format("abc def\tghi"), "abcdefghi")
        XCTAssertEqual(LicenseKeyFormat.format(""), "")
        XCTAssertTrue(LicenseKeyFormat.isComplete("GMF-TEST-TEST-TEST"))
        XCTAssertFalse(LicenseKeyFormat.isComplete("abc"))
    }

    func testAgentStreamParsing() {
        let tool = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__growmyfeed__make_slideshow","input":{"title":"Tea"}}]}}"#
        XCTAssertEqual(AgentStream.parse(tool).lines, ["make_slideshow \"Tea\""])
        XCTAssertEqual(AgentStream.parse(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"ToolSearch","input":{}}]}}"#).lines, [])
        XCTAssertEqual(AgentStream.parse(#"{"type":"result","is_error":true,"result":"Please run /login"}"#).error, "Please run /login")
        XCTAssertNil(AgentStream.parse(#"{"type":"result","is_error":false,"result":"ok"}"#).error)
        XCTAssertEqual(AgentStream.parse("plain line").lines, ["plain line"])
        XCTAssertEqual(AgentStream.parse(#"{"type":"system"}"#).lines, [])
    }

    func testOldDraftJSONDecodesWithoutNewFields() throws {
        let json = """
        {"id":"a","title":"T","caption":"c","created":"2026-01-01T10:00:00Z","status":"approved","slides":[]}
        """
        let d = try DraftStore.decoder.decode(Draft.self, from: Data(json.utf8))
        XCTAssertNil(d.scheduled)
        XCTAssertNil(d.stats)
    }

    func testScheduleAndStatsRoundTrip() throws {
        var d = Draft(id: "b", title: "T", caption: "c", created: Date(timeIntervalSince1970: 1_700_000_000), status: .posted, slides: [])
        d.scheduled = Date(timeIntervalSince1970: 1_800_000_000)
        d.stats = PostStats(views: 100, likes: 10, saves: 5, shares: 2, recorded: Date(timeIntervalSince1970: 1_800_100_000))
        let back = try DraftStore.decoder.decode(Draft.self, from: DraftStore.encoder.encode(d))
        XCTAssertEqual(back, d)
    }

    func testInsights() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func post(_ id: String, views: Int, saves: Int, slides: Int, hour: Int) -> Draft {
            var d = Draft(id: id, title: "P\(id)", caption: "", status: .posted,
                          slides: Array(repeating: Slide(imagePath: "a.png", text: "x"), count: slides))
            d.decided = cal.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: hour)) // Monday
            d.stats = PostStats(views: views, likes: 0, saves: saves, shares: 0)
            return d
        }
        let none = Insights.compute([Draft(id: "z", title: "Z", caption: "", slides: [])], calendar: cal)
        XCTAssertEqual(none.count, 0)
        XCTAssertEqual(none.summary, "")
        let all = [post("1", views: 100, saves: 10, slides: 4, hour: 8), post("2", views: 300, saves: 30, slides: 5, hour: 19),
                   post("3", views: 200, saves: 20, slides: 5, hour: 19)]
        let i = Insights.compute(all, calendar: cal)
        XCTAssertEqual(i.count, 3)
        XCTAssertEqual(i.top.first?.id, "2")
        XCTAssertEqual(i.averageViews, 200)
        XCTAssertEqual(i.saveRate, 0.1, accuracy: 0.0001)
        XCTAssertEqual(Insights.best(i.byTime)?.label, "Evening")
        XCTAssertEqual(Insights.best(i.bySlides)?.label, "5 slides")
        XCTAssertEqual(i.byWeekday.first?.label, "Monday")
        XCTAssertTrue(i.isEarly)
        XCTAssertTrue(i.summary.contains("Early signal, based on 3 posts"))
    }
}
