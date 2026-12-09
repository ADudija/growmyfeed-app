import XCTest

final class MCPTests: XCTestCase {
    var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gmf-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    func server() -> MCPServer { MCPServer(store: DraftStore(root: tmp.appendingPathComponent("store")), approvedRoot: tmp.appendingPathComponent("approved")) }

    func json(_ s: String?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(s).utf8)) as? [String: Any])
    }

    func makeImage() throws -> String {
        let ctx = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        let url = tmp.appendingPathComponent("tea-\(UUID().uuidString.prefix(4)).png")
        try SlideRenderer.pngData(ctx.makeImage()!)!.write(to: url)
        return url.path
    }

    func testFraming() throws {
        let s = server()
        XCTAssertNil(s.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        let init1 = try json(s.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#))
        XCTAssertEqual(init1["id"] as? Int, 1)
        XCTAssertEqual((init1["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")
        let ping = try json(s.handle(line: #"{"jsonrpc":"2.0","id":"a","method":"ping"}"#))
        XCTAssertEqual(ping["id"] as? String, "a")
        let bad = try json(s.handle(line: "not json"))
        XCTAssertEqual((bad["error"] as? [String: Any])?["code"] as? Int, -32700)
        let unknown = try json(s.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"nope"}"#))
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? Int, -32601)
    }

    func testToolsList() throws {
        let r = try json(server().handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
        let tools = try XCTUnwrap((r["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }),
                       ["get_brief", "find_images", "make_slideshow", "list_drafts", "get_draft", "what_works", "find_trends",
                        "edit_slide", "set_caption", "remix_draft", "approve_draft", "skip_draft", "schedule_post", "list_accounts", "post_draft",
                        "list_blueprints", "get_blueprint"])
        for t in tools {
            XCTAssertNotNil(t["inputSchema"] as? [String: Any])
            XCTAssertTrue((t["description"] as? String ?? "").contains("Nothing is posted"))
        }
        let post = try XCTUnwrap(tools.first { $0["name"] as? String == "post_draft" })
        XCTAssertTrue((post["description"] as? String ?? "").contains("TikTok drafts"))
        let props = try XCTUnwrap((post["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
        XCTAssertNotNil(props["live"])
        XCTAssertFalse(((post["inputSchema"] as? [String: Any])?["required"] as? [String] ?? []).contains("live"))
    }

    func callTool(_ s: MCPServer, _ name: String, _ args: [String: Any]) throws -> (text: String, isError: Bool) {
        let req: [String: Any] = ["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": ["name": name, "arguments": args]]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: req), as: UTF8.self)
        let r = try json(s.handle(line: line))
        let res = try XCTUnwrap(r["result"] as? [String: Any])
        let text = try XCTUnwrap((res["content"] as? [[String: Any]])?.first?["text"] as? String)
        return (text, res["isError"] as? Bool ?? false)
    }

    func testMakeSlideshowCreatesDraft() throws {
        let s = server()
        let img = try makeImage()
        let out = try callTool(s, "make_slideshow", ["title": "Tea", "caption": "c", "why": "x",
                                                   "slides": [["image": img, "text": "Hi", "position": "top"]]])
        XCTAssertFalse(out.isError, out.text)
        let drafts = try s.tools.store.list()
        XCTAssertEqual(drafts.count, 1)
        XCTAssertTrue(out.text.contains(drafts[0].id))
        let png = s.tools.store.slidePNG(draftID: drafts[0].id, index: 0).path
        XCTAssertTrue(out.text.contains(png))
        XCTAssertTrue(FileManager.default.fileExists(atPath: png))
        XCTAssertTrue(try callTool(s, "list_drafts", [:]).text.contains("Tea"))
        XCTAssertTrue(try callTool(s, "what_works", [:]).text.contains("approved: 0"))
        XCTAssertTrue(try callTool(s, "make_slideshow", ["title": "T", "slides": []]).isError)
    }

    func testTextOnlySlidesWithoutImages() throws {
        let s = server()
        let out = try callTool(s, "make_slideshow", ["title": "Words", "slides": [["text": "One"], ["image": "", "text": "Two"]]])
        XCTAssertFalse(out.isError, out.text)
        let d = try s.tools.store.list()[0]
        XCTAssertEqual(d.slides.map(\.imagePath), ["", ""])
        for i in 0..<2 { XCTAssertTrue(FileManager.default.fileExists(atPath: s.tools.store.slidePNG(draftID: d.id, index: i).path)) }
        XCTAssertTrue(try callTool(s, "make_slideshow", ["title": "Bad", "slides": [["image": "/nope/x.png", "text": "a"]]]).isError)
    }

    func testDeleteMovesDraftOut() throws {
        let s = server()
        _ = try callTool(s, "make_slideshow", ["title": "Gone", "slides": [["text": "x"]]])
        let d = try s.tools.store.list()[0]
        try s.tools.store.delete(d.id)
        XCTAssertTrue(try s.tools.store.list().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: s.tools.store.folder(for: d.id).path))
    }

    func testFindImagesNeedsFolder() throws {
        let s = server()
        try FileManager.default.createDirectory(at: s.tools.store.root, withIntermediateDirectories: true)
        try Data(#"{"imageFolder":"","pinterest":false}"#.utf8).write(to: s.tools.store.root.appendingPathComponent("settings.json"))
        let r = try callTool(s, "find_images", ["topic": "tea"])
        XCTAssertFalse(r.isError, "no folder is not an error: the agent makes text slides")
        XCTAssertTrue(r.text.contains("text-only slides"))
        let folder = tmp.appendingPathComponent("pics/Tea")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: try makeImage(), toPath: folder.appendingPathComponent("green.png").path)
        try FileManager.default.createDirectory(at: s.tools.store.root, withIntermediateDirectories: true)
        try Data(#"{"imageFolder":"\#(tmp.path)/pics","pinterest":false}"#.utf8).write(to: s.tools.store.root.appendingPathComponent("settings.json"))
        let ok = try callTool(s, "find_images", ["topic": "tea"])
        XCTAssertFalse(ok.isError)
        XCTAssertTrue(ok.text.contains("green.png"))
    }

    func testPinterestPictureWithoutKeyIsKeptAndExplained() throws {
        let s = server()
        let pinDir = PinterestSource(storeRoot: s.tools.store.root).cache
        try FileManager.default.createDirectory(at: pinDir, withIntermediateDirectories: true)
        let pic = pinDir.appendingPathComponent("pin-test.png")
        try FileManager.default.copyItem(atPath: try makeImage(), toPath: pic.path)
        let r = try callTool(s, "make_slideshow", ["title": "T", "caption": "c", "slides": [["image": pic.path, "text": "Hi"]]])
        XCTAssertFalse(r.isError)
        XCTAssertTrue(r.text.contains("add an OpenAI key") || r.text.contains("Remixing") || r.text.contains("used as they are"), r.text)
    }

    func slideshowError(_ s: MCPServer, _ slides: [[String: Any]], title: String = "T") throws -> String {
        let r = try callTool(s, "make_slideshow", ["title": title, "slides": slides])
        XCTAssertTrue(r.isError, r.text)
        return r.text
    }

    func testMakeSlideshowValidation() throws {
        let s = server()
        XCTAssertTrue(try slideshowError(s, [["text": "a"], ["image": "rel/x.png", "text": "b"]]).contains("slide 2"))
        XCTAssertTrue(try slideshowError(s, [["image": tmp.path, "text": "b"]]).contains("folder"))
        let junk = tmp.appendingPathComponent("junk.png")
        try Data("not an image".utf8).write(to: junk)
        XCTAssertTrue(try slideshowError(s, [["image": junk.path, "text": "b"]]).contains("slide 1"))
        XCTAssertTrue(try slideshowError(s, [["image": 5, "text": "b"]]).contains("string"))
        XCTAssertTrue(try slideshowError(s, [["text": "  "]]).contains("slide 1"))
        XCTAssertTrue(try slideshowError(s, Array(repeating: ["text": "x"], count: 11)).contains("at most 10"))
        XCTAssertTrue(try callTool(s, "make_slideshow", ["title": "  ", "slides": [["text": "x"]]]).isError)
        let long = String(repeating: "a", count: 300)
        let ok = try callTool(s, "make_slideshow", ["title": String(repeating: "t", count: 150), "slides": [["text": long]]])
        XCTAssertFalse(ok.isError, ok.text)
        XCTAssertTrue(ok.text.contains("Slide 1 text was shortened"))
        let d = try s.tools.store.list()[0]
        XCTAssertEqual(d.title.count, 100)
        XCTAssertEqual(try s.tools.store.get(d.id).slides[0].text.count, 220)
    }

    func testDraftToolsValidation() throws {
        let s = server()
        XCTAssertTrue(try callTool(s, "get_draft", ["id": "../etc"]).isError)
        XCTAssertTrue(try callTool(s, "get_draft", ["id": "ABCDEF12"]).isError)
        let bad = try callTool(s, "list_drafts", ["status": "nope"])
        XCTAssertTrue(bad.isError && bad.text.contains("posted"))
        XCTAssertTrue(try callTool(s, "list_drafts", ["status": 3]).isError)
        _ = try callTool(s, "make_slideshow", ["title": "Line\none\ttab", "slides": [["text": "x"]]])
        let list = try callTool(s, "list_drafts", [:]).text
        XCTAssertEqual(list.split(separator: "\n").count, 1)
        XCTAssertEqual(list.split(separator: "\t").count, 4)
    }

    func testFindImagesSkipsBrokenAndMatchesWholeWords() throws {
        let s = server()
        let root = tmp.appendingPathComponent("pics2")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Tea"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: try makeImage(), toPath: root.appendingPathComponent("Tea/green.png").path)
        try Data().write(to: root.appendingPathComponent("empty.png"))
        try Data("junk".utf8).write(to: root.appendingPathComponent("junk.jpg"))
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("dead.png").path, withDestinationPath: "/nope/zzz.png")
        try FileManager.default.createDirectory(at: s.tools.store.root, withIntermediateDirectories: true)
        let settings = s.tools.store.root.appendingPathComponent("settings.json")
        try Data(#"{"imageFolder":"\#(root.path)","pinterest":false}"#.utf8).write(to: settings)
        let r = try callTool(s, "find_images", ["topic": "tea", "limit": 99])
        XCTAssertTrue(r.text.contains("green.png"))
        XCTAssertFalse(r.text.contains("empty.png") || r.text.contains("junk.jpg") || r.text.contains("dead.png"), r.text)
        XCTAssertTrue(r.text.contains("1 to 25"), "clamping is mentioned")
        let none = try callTool(s, "find_images", ["topic": "te a"]).text
        XCTAssertTrue(none.contains("Nothing in the user's folder matches"), none)
        try Data(#"{"imageFolder":"\#(tmp.path)/gone","pinterest":false}"#.utf8).write(to: settings)
        XCTAssertTrue(try callTool(s, "find_images", ["topic": "tea"]).text.contains("pick it again in GrowMyFeed"))
    }

    func testRemixStateStaleAndOldJSON() throws {
        var st = RemixState(engine: "openai", slides: [0])
        XCTAssertFalse(st.isStale)
        st.startedAt = Date().addingTimeInterval(-16 * 60)
        XCTAssertTrue(st.isStale)
        st.failed = "OpenAI key refused"
        XCTAssertFalse(st.isStale)
        let old = try JSONDecoder().decode(RemixState.self, from: Data(#"{"engine":"codex","slides":[1]}"#.utf8))
        XCTAssertNil(old.startedAt)
        XCTAssertNil(old.failed)
    }

    func testPinterestPrefixNeedsSlash() throws {
        let s = server()
        let pinDir = PinterestSource(storeRoot: s.tools.store.root).cache
        let sibling = pinDir.deletingLastPathComponent().appendingPathComponent("pinterest-other")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let pic = sibling.appendingPathComponent("a.png")
        try FileManager.default.copyItem(atPath: try makeImage(), toPath: pic.path)
        let r = try callTool(s, "make_slideshow", ["title": "T", "slides": [["image": pic.path, "text": "Hi"]]])
        XCTAssertFalse(r.isError, r.text)
        XCTAssertFalse(r.text.contains("Pinterest"), r.text)
    }

    func testPinterestParseSkipsAdsAndVideos() throws {
        let body = #"""
        {"resource_response":{"data":{"results":[
          {"type":"pin","id":"1","grid_title":"Tea","images":{"orig":{"url":"https://i.pinimg.com/originals/a.jpg","width":600,"height":900}}},
          {"type":"pin","id":"2","is_promoted":true,"images":{"orig":{"url":"https://i.pinimg.com/originals/b.jpg"}}},
          {"type":"pin","id":"3","videos":{"x":1},"images":{"orig":{"url":"https://i.pinimg.com/originals/c.jpg"}}},
          {"type":"story","id":"4"}
        ]}}}
        """#
        let pins = try PinterestSource.parse(Data(body.utf8))
        XCTAssertEqual(pins.map(\.title), ["Tea"])
        XCTAssertEqual(pins.first?.height, 900)
        XCTAssertThrowsError(try PinterestSource.parse(Data("<html>".utf8)))
    }

    // MARK: Connector

    func testCodexMergeKeepsOtherSections() {
        let old = "model = \"x\"\n\n[mcp_servers.other]\ncommand = \"o\"\n\n[tui]\ntheme = \"a\"\n"
        let added = CodexConfig.setting(in: old, gmfPath: "/A/gmf")
        XCTAssertTrue(added.hasPrefix(old))
        XCTAssertTrue(added.contains("[mcp_servers.growmyfeed]\ncommand = \"/A/gmf\""))
        XCTAssertEqual(CodexConfig.setting(in: added, gmfPath: "/A/gmf"), added)
        // Replacing a section in the middle keeps the rest.
        let mid = "[a]\nx = 1\n\n[mcp_servers.growmyfeed]\ncommand = \"/old\"\nargs = [\"mcp\"]\n\n[b]\ny = 2\n"
        let re = CodexConfig.setting(in: mid, gmfPath: "/new")
        XCTAssertEqual(re, "[a]\nx = 1\n\n[mcp_servers.growmyfeed]\ncommand = \"/new\"\nargs = [\"mcp\"]\n\n[b]\ny = 2\n")
        XCTAssertEqual(CodexConfig.removing(from: added), old)
    }

    func testConnectIsIdempotentAndBacksUp() throws {
        let home = tmp.appendingPathComponent("home")
        let codexDir = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let original = "model = \"x\"\n[tui]\ntheme = \"a\"\n"
        try original.write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        try #"{"numStartups":3,"mcpServers":{"other":{"command":"o"}}}"#.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        let c = AgentConnector(home: home, gmfPath: "/A/gmf", useClaudeCLI: false)
        for agent in [Agent.codex, .claudeCode] {
            XCTAssertFalse(c.status(agent).connected)
            try c.connect(agent)
            XCTAssertTrue(c.status(agent).connected)
        }
        let codexAfter = try String(contentsOf: codexDir.appendingPathComponent("config.toml"), encoding: .utf8)
        let claudeAfter = try Data(contentsOf: home.appendingPathComponent(".claude.json"))
        XCTAssertEqual(try String(contentsOf: codexDir.appendingPathComponent("config.toml.bak-growmyfeed"), encoding: .utf8), original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude.json.bak-growmyfeed").path))
        // Second connect changes nothing.
        try c.connect(.codex)
        try c.connect(.claudeCode)
        XCTAssertEqual(try String(contentsOf: codexDir.appendingPathComponent("config.toml"), encoding: .utf8), codexAfter)
        XCTAssertEqual(try Data(contentsOf: home.appendingPathComponent(".claude.json")), claudeAfter)
        let servers = try XCTUnwrap((try JSONSerialization.jsonObject(with: claudeAfter) as? [String: Any])?["mcpServers"] as? [String: Any])
        XCTAssertNotNil(servers["other"])
        // Disconnect restores.
        try c.disconnect(.codex)
        try c.disconnect(.claudeCode)
        XCTAssertEqual(try String(contentsOf: codexDir.appendingPathComponent("config.toml"), encoding: .utf8), original)
        XCTAssertFalse(c.status(.claudeCode).connected)
        XCTAssertTrue(c.status(.openclaw).manual)
    }

    func testStaleEntryCountsAsConnectedAndIsRepointed() throws {
        let home = tmp.appendingPathComponent("home2")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try #"{"mcpServers":{"growmyfeed":{"command":"/old/gmf","args":["mcp"]}}}"#.write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        let c = AgentConnector(home: home, gmfPath: "/new/gmf", useClaudeCLI: false)
        XCTAssertTrue(c.status(.claudeCode).connected)
        XCTAssertEqual(c.refreshPaths(), [.claudeCode])
        XCTAssertTrue(c.claudeEntryMatches())
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude.json.bak-growmyfeed").path))
        XCTAssertEqual(c.refreshPaths(), [])
        // No entry: nothing is added.
        let empty = tmp.appendingPathComponent("home3")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertEqual(AgentConnector(home: empty, gmfPath: "/new/gmf", useClaudeCLI: false).refreshPaths(), [])
    }

    // MARK: Agent edit tools

    func makeDraft(_ s: MCPServer, slides: Int = 2) throws -> String {
        let img = try makeImage()
        let list: [[String: Any]] = (1...slides).map { ["image": img, "text": "Slide \($0)"] }
        _ = try callTool(s, "make_slideshow", ["title": "Tea", "caption": "old", "slides": list])
        return try s.tools.store.list()[0].id
    }

    func allowAgent(_ s: MCPServer, _ on: Bool) throws {
        try FileManager.default.createDirectory(at: s.tools.store.root, withIntermediateDirectories: true)
        try Data(#"{"autoApprove":\#(on)}"#.utf8).write(to: s.tools.store.root.appendingPathComponent("settings.json"))
    }

    func testEditSlideChangesOnlyGivenFields() throws {
        let s = server()
        let id = try makeDraft(s)
        let before = try Data(contentsOf: s.tools.store.slidePNG(draftID: id, index: 0))
        let r = try callTool(s, "edit_slide", ["id": id, "index": 2, "text": "Brand new", "style": "box", "position": "top"])
        XCTAssertFalse(r.isError, r.text)
        let d = try s.tools.store.get(id)
        XCTAssertEqual(d.slides[1].text, "Brand new")
        XCTAssertEqual(d.slides[1].style, .box)
        XCTAssertEqual(d.slides[1].position, .top)
        XCTAssertEqual(d.slides[0].text, "Slide 1")
        XCTAssertTrue(r.text.contains(s.tools.store.slidePNG(draftID: id, index: 1).path))
        XCTAssertEqual(try Data(contentsOf: s.tools.store.slidePNG(draftID: id, index: 0)), before)
        // A picture swap copies the new file in; "" makes a text slide.
        let other = try makeImage()
        XCTAssertFalse(try callTool(s, "edit_slide", ["id": id, "index": 1, "image": other]).isError)
        XCTAssertFalse(try s.tools.store.get(id).slides[0].imagePath.hasPrefix("/"))
        XCTAssertFalse(try callTool(s, "edit_slide", ["id": id, "index": 1, "image": ""]).isError)
        XCTAssertEqual(try s.tools.store.get(id).slides[0].imagePath, "")
        XCTAssertFalse(try callTool(s, "edit_slide", ["id": id, "index": 1, "text": String(repeating: "x", count: 300)]).isError)
        XCTAssertEqual(try s.tools.store.get(id).slides[0].text.count, 220)
    }

    func testEditSlideRejectsBadInput() throws {
        let s = server()
        let id = try makeDraft(s)
        XCTAssertTrue(try callTool(s, "edit_slide", ["id": "../etc", "index": 1, "text": "x"]).isError)
        XCTAssertTrue(try callTool(s, "edit_slide", ["id": "ABCDEF12", "index": 1, "text": "x"]).isError)
        XCTAssertTrue(try callTool(s, "edit_slide", ["id": "deadbeef", "index": 1, "text": "x"]).isError)
        XCTAssertTrue(try callTool(s, "edit_slide", ["id": id, "index": 0, "text": "x"]).isError)
        XCTAssertTrue(try callTool(s, "edit_slide", ["id": id, "index": 3, "text": "x"]).isError)
        XCTAssertTrue(try callTool(s, "edit_slide", ["id": id, "index": 1]).isError)
        XCTAssertTrue(try callTool(s, "edit_slide", ["id": id, "index": 1, "style": "neon"]).isError)
        XCTAssertTrue(try callTool(s, "edit_slide", ["id": id, "index": 1, "image": "/nope/x.png"]).isError)
        XCTAssertEqual(try s.tools.store.get(id).slides[0].text, "Slide 1")
    }

    func testSetCaption() throws {
        let s = server()
        let id = try makeDraft(s)
        XCTAssertFalse(try callTool(s, "set_caption", ["id": id, "caption": "fresh #tea"]).isError)
        XCTAssertEqual(try s.tools.store.get(id).caption, "fresh #tea")
        XCTAssertTrue(try callTool(s, "set_caption", ["id": "nothex!!", "caption": "x"]).isError)
        XCTAssertTrue(try callTool(s, "set_caption", ["id": id]).isError)
        XCTAssertFalse(try callTool(s, "set_caption", ["id": id, "caption": String(repeating: "a", count: 3000)]).isError)
        XCTAssertEqual(try s.tools.store.get(id).caption.count, 2200)
    }

    func testRemixDraftCopiesAndKeepsOriginal() throws {
        let s = server()
        let id = try makeDraft(s)
        _ = try callTool(s, "edit_slide", ["id": id, "index": 1, "style": "shadow"])
        let r = try callTool(s, "remix_draft", ["id": id, "how": "shorter"])
        XCTAssertFalse(r.isError, r.text)
        let all = try s.tools.store.list()
        XCTAssertEqual(all.count, 2)
        let new = try XCTUnwrap(all.first { $0.id != id })
        XCTAssertTrue(r.text.contains(new.id))
        XCTAssertEqual(new.status, .waiting)
        XCTAssertEqual(new.slides.map(\.text), ["Slide 1", "Slide 2"])
        XCTAssertEqual(new.slides[0].style, .shadow)
        XCTAssertEqual(new.caption, "old")
        XCTAssertTrue(new.title.hasSuffix("(remix)"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: s.tools.store.slidePNG(draftID: new.id, index: 1).path))
        // The copy is its own draft: editing it leaves the original alone.
        _ = try callTool(s, "edit_slide", ["id": new.id, "index": 1, "text": "Changed"])
        XCTAssertEqual(try s.tools.store.get(id).slides[0].text, "Slide 1")
        XCTAssertTrue(try callTool(s, "remix_draft", ["id": id, "how": " "]).isError)
        XCTAssertTrue(try callTool(s, "remix_draft", ["id": "deadbeef", "how": "x"]).isError)
    }

    func testApproveAndSkipNeedTheSetting() throws {
        let s = server()
        let id = try makeDraft(s)
        let ask = try callTool(s, "approve_draft", ["id": id])
        XCTAssertFalse(ask.isError)
        XCTAssertTrue(ask.text.contains("swipe"))
        XCTAssertTrue(try callTool(s, "skip_draft", ["id": id]).text.contains("swipe"))
        XCTAssertEqual(try s.tools.store.get(id).status, .waiting)
        try allowAgent(s, false)
        XCTAssertTrue(try callTool(s, "approve_draft", ["id": id]).text.contains("swipe"))
        XCTAssertEqual(try s.tools.store.get(id).status, .waiting)

        try allowAgent(s, true)
        let ok = try callTool(s, "approve_draft", ["id": id])
        XCTAssertFalse(ok.isError, ok.text)
        let d = try s.tools.store.get(id)
        XCTAssertEqual(d.status, .approved)
        let folder = try XCTUnwrap(d.approvedFolderPath)
        XCTAssertTrue(folder.hasPrefix(tmp.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder + "/caption.txt"))
        XCTAssertTrue(try callTool(s, "approve_draft", ["id": id]).text.contains("already"))
        XCTAssertTrue(try callTool(s, "approve_draft", ["id": "zzzzzzzz"]).isError)

        let id2 = try makeDraft(s)
        XCTAssertFalse(try callTool(s, "skip_draft", ["id": id2]).isError)
        XCTAssertEqual(try s.tools.store.get(id2).status, .skipped)
        XCTAssertTrue(try callTool(s, "skip_draft", ["id": id]).text.contains("left as it is"))
        XCTAssertEqual(try s.tools.store.get(id).status, .approved)
    }

    func testSchedulePost() throws {
        let s = server()
        let id = try makeDraft(s)
        let when = Date().addingTimeInterval(86_400)
        let iso = ISO8601DateFormatter().string(from: when)
        let r = try callTool(s, "schedule_post", ["id": id, "at": iso, "platforms": ["tiktok", "Instagram", "TikTok"]])
        XCTAssertFalse(r.isError, r.text)
        let d = try s.tools.store.get(id)
        XCTAssertEqual(d.platforms, ["TikTok", "Instagram"])
        XCTAssertEqual(try XCTUnwrap(d.scheduled).timeIntervalSince1970, when.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(d.status, .waiting)
        XCTAssertNil(d.scheduleOptions, "an agent plan stays a reminder: no server job")
        let past = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-86_400))
        XCTAssertTrue(try callTool(s, "schedule_post", ["id": id, "at": past, "platforms": ["TikTok"]]).isError)
        XCTAssertTrue(try callTool(s, "schedule_post", ["id": id, "at": "tomorrow", "platforms": ["TikTok"]]).isError)
        XCTAssertTrue(try callTool(s, "schedule_post", ["id": id, "at": iso, "platforms": ["Myspace"]]).isError)
        XCTAssertTrue(try callTool(s, "schedule_post", ["id": id, "at": iso, "platforms": []]).isError)
        XCTAssertTrue(try callTool(s, "schedule_post", ["id": "12345", "at": iso, "platforms": ["TikTok"]]).isError)
        try s.tools.store.setStatus(id, .skipped)
        XCTAssertTrue(try callTool(s, "schedule_post", ["id": id, "at": iso, "platforms": ["TikTok"]]).isError)
    }

    func testBlueprintTools() throws {
        let s = server()
        let all = try callTool(s, "list_blueprints", [:])
        XCTAssertFalse(all.isError, all.text)
        XCTAssertGreaterThanOrEqual(all.text.split(separator: "\n").count, 40)
        let skin = try callTool(s, "list_blueprints", ["niche": "skincare"])
        let rows = skin.text.split(separator: "\n")
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.allSatisfy { $0.contains("\tSkincare\t") })
        XCTAssertTrue(try callTool(s, "list_blueprints", ["niche": "Nonsense"]).text.contains("No blueprints"))
        let id = String(try XCTUnwrap(rows.first?.split(separator: "\t").first))
        let one = try callTool(s, "get_blueprint", ["id": id])
        XCTAssertFalse(one.isError, one.text)
        XCTAssertTrue(one.text.contains("slide 1 (hook)"))
        XCTAssertTrue(try callTool(s, "get_blueprint", ["id": "nope"]).isError)
        XCTAssertTrue(try callTool(s, "get_blueprint", [:]).isError)
    }
}
