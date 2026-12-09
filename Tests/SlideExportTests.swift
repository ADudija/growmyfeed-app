import XCTest

final class SlideExportTests: XCTestCase {
    func testFileNamesAreNumbered() {
        XCTAssertEqual(SlideExport.fileName(index: 0), "01.png")
        XCTAssertEqual(SlideExport.fileName(index: 9), "10.png")
    }

    func testSingleNameUsesTitle() {
        XCTAssertEqual(SlideExport.singleName(title: "Five tea tricks", index: 1), "Five tea tricks 02.png")
        XCTAssertEqual(SlideExport.singleName(title: "a/b: c", index: 0), "a-b- c 01.png")
        XCTAssertEqual(SlideExport.cleanTitle("  "), "post")
    }

    func testWriteMakesNumberedFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let urls = try SlideExport.write([Data([1]), Data([2]), Data([3])], to: dir)
        XCTAssertEqual(urls.map(\.lastPathComponent), ["01.png", "02.png", "03.png"])
    }

    func testTextScaleStaysInsideSafeArea() throws {
        let long = String(repeating: "word ", count: 40)
        let big = try XCTUnwrap(SlideRenderer.textLayout(long, style: .outline, position: .middle, scale: 2))
        XCTAssertTrue(SlideRenderer.safeRect.contains(big.rect))
        let small = try XCTUnwrap(SlideRenderer.textLayout("Hi", style: .outline, position: .middle, scale: 0.5))
        XCTAssertEqual(small.pt, 52, accuracy: 0.1)
    }

    func testTextScaleRoundTripsAndDefaults() throws {
        var s = Slide(imagePath: "", text: "x")
        s.textScale = 0.7
        let back = try JSONDecoder().decode(Slide.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.textScale, 0.7)
        let old = try JSONDecoder().decode(Slide.self, from: Data(#"{"imagePath":"","text":"x"}"#.utf8))
        XCTAssertEqual(old.textScale, 1)
    }
}
