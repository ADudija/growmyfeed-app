import Foundation
import ImageIO

public enum MCPToolError: Error, CustomStringConvertible {
    case unknownTool
    case bad(String)
    public var description: String {
        switch self {
        case .unknownTool: "unknown tool"
        case .bad(let m): m
        }
    }
}

final class ResultBox<T: Sendable>: @unchecked Sendable { var value: T? }

public struct MCPTools: Sendable {
    public let store: DraftStore
    /// Where approve_draft exports slides; nil means the user's Approved folder (tests pass a scratch folder).
    public let approvedRoot: URL?
    let accounts: AccountStore
    let transport: HTTPTransport

    public init(store: DraftStore, approvedRoot: URL? = nil, accounts: AccountStore? = nil, transport: HTTPTransport = URLSessionTransport()) {
        self.store = store
        self.approvedRoot = approvedRoot
        self.accounts = accounts ?? AccountStore(root: store.root)
        self.accounts.migrate()
        self.transport = transport
        let folder = (try? Data(contentsOf: store.root.appendingPathComponent("settings.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["imageFolder"] as? String
        self.accounts.migrateFeeds(legacy: .legacy(root: store.root, imageFolderPath: folder))
    }

    static let note = " Nothing is posted unless the user turned on 'Let my agent post' in GrowMyFeed; then only approved drafts."

    static func tool(_ name: String, _ description: String, _ props: [String: Any], required: [String] = []) -> [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": props, "required": required] as [String: Any]]
    }

    static let accountHelp = "Optional: an account id or @handle from list_accounts. Default: the account the user is in (the active one)."
    static var accountProp: [String: Any] { ["type": "string", "description": accountHelp] }

    nonisolated(unsafe) public static let definitions: [[String: Any]] = [
        tool("get_brief", "Returns the brief of one account's feed (about, voice, platforms, language) so drafts match that account. Every account has its own feed; without `account` it is the active one." + note, ["account": accountProp]),
        tool("find_images", "Finds pictures for a topic and returns absolute file paths for make_slideshow. Looks in the user's own photo folder first; when nothing there fits, searches Pinterest and downloads matching pictures (if the user allows it). Use short visual keywords. If nothing is found, make text-only slides (empty image). The photo folder is the account's own; pass the same `account` as for make_slideshow." + note, [
            "account": accountProp,
            "topic": ["type": "string", "description": "Short visual keywords, e.g. 'tea pot morning light'"],
            "limit": ["type": "integer", "description": "Max results, 1 to 25 (larger values are lowered to 25), default 12"],
            "source": ["type": "string", "enum": ["auto", "folder", "pinterest"], "description": "Default auto: folder first, then Pinterest. Pinterest pictures are remade as original images automatically when you make the slideshow."],
        ], required: ["topic"]),
        tool("make_slideshow", "Creates a slideshow draft (1080x1920 slides with text over images). Returns the draft id and slide PNG paths. The draft belongs to `account` (default: the active account)." + note, [
            "account": accountProp,
            "title": ["type": "string", "description": "Required, at most 100 characters (longer is shortened)"],
            "caption": ["type": "string"],
            "why": ["type": "string", "description": "Optional: why this post should work"],
            "slides": ["type": "array", "description": "1 to 10 slides. Each slide's text is required and at most 220 characters (longer is shortened).", "maxItems": 10, "items": ["type": "object", "properties": [
                "image": ["type": "string", "description": "Absolute path to an image from find_images, or an empty string for a text slide on a colour background"],
                "text": ["type": "string", "description": "Required, at most 220 characters"],
                "style": ["type": "string", "enum": ["outline", "shadow", "box"]],
                "position": ["type": "string", "enum": ["top", "middle", "bottom"], "description": "Where the text sits. Default middle."],
            ], "required": ["text"]] as [String: Any]],
        ], required: ["title", "caption", "slides"]),
        tool("list_drafts", "Lists the drafts of one account with id, status (waiting, approved, skipped, posted) and title. Without `account`, the active account's." + note, [
            "account": accountProp,
            "status": ["type": "string", "enum": ["waiting", "approved", "skipped", "posted"]],
        ]),
        tool("get_draft", "Returns one draft (title, caption, slides, status) and its slide PNG paths." + note, [
            "id": ["type": "string", "description": "The 8-character draft id (lowercase hex) from list_drafts"],
        ], required: ["id"]),
        tool("find_trends", "Shows what is performing right now for a topic on public pages (Pinterest; TikTok and Instagram when signed in): a ranked list with hook, likes or views, slide count and url, plus which country the results come from. Use it before making posts and model drafts on one of the trends." + note, [
            "topic": ["type": "string", "description": "The user's niche or a keyword, e.g. 'skincare routine'"],
            "platform": ["type": "string", "enum": ["pinterest", "tiktok"], "description": "Default: all"],
            "limit": ["type": "integer", "description": "Max results, 1 to 25, default 10"],
        ], required: ["topic"]),
        tool("list_accounts", "Lists the accounts (Instagram, TikTok; there can be several per platform) the user connected in GrowMyFeed with their id and handle, a line about what each feed is about, which one is active, and whether you may post (the user's 'Let my agent post' switch). Use an account id as `account` in post_draft. Nothing is posted by this tool.", [:]),
        tool("post_draft", "Posts a draft to the user's connected Instagram and/or TikTok. Nothing is posted unless the user turned on 'Let my agent post' in GrowMyFeed. Only approved drafts are posted; a waiting draft is posted only when the user also turned on 'Let my agent keep posts', otherwise it is only planned and the user must approve it. Use list_accounts first. TikTok posts go to the user's TikTok drafts (the user opens TikTok to publish) unless you pass live: true; only do that when the user asked for a live post.", [
            "id": ["type": "string", "description": "The 8-character draft id from list_drafts"],
            "platforms": ["type": "array", "items": ["type": "string", "enum": ["instagram", "tiktok"]], "description": "Where to post. Optional when `account` is given (then its platform)."],
            "account": ["type": "string", "description": "Optional account id from list_accounts to post from. Default: the draft's own account."],
            "when": ["type": "string", "description": "Optional ISO 8601 time, e.g. 2026-12-01T18:30:00+01:00. A future time is only planned, never posted later by the agent."],
            "live": ["type": "boolean", "description": "TikTok only. Default false: the post lands in the user's TikTok drafts. true posts it live, using the privacy level the user chose."],
        ], required: ["id"]),
        tool("what_works", "Learning signal from the user's swipes on one account: counts of approved vs skipped drafts and the titles of the last 10 of each. Includes post stats (views, saves, best posting time, best slide count) once the user records them. Without `account`, the active account's." + note, ["account": accountProp]),
        tool("list_blueprints", "Lists proven slideshow formats (blueprints) you can remake for the user's feed: id, niche, slide count and title. Includes the ones the user imported from TikTok. Use get_blueprint for the full format." + note, [
            "niche": ["type": "string", "description": "Optional niche to filter by, e.g. 'Skincare'. Without it, every niche is listed."],
        ]),
        tool("get_blueprint", "Returns one blueprint in full: hook shape, what each slide does (hook, point, proof, cta), text style and why it works. Remake it with make_slideshow in the user's own words and pictures." + note, [
            "id": ["type": "string", "description": "The blueprint id from list_blueprints"],
        ], required: ["id"]),
    ] + editDefinitions

    static let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "webp", "gif", "tiff"]

    public func call(_ name: String, _ args: [String: Any]) throws -> String {
        // No license on this Mac: the tools stop too (missing key means an older settings file, so allow).
        if (storeSettings()["licensed"] as? Bool) == false {
            throw MCPToolError.bad("GrowMyFeed has no license on this Mac. Ask the user to add their license key in GrowMyFeed.")
        }
        switch name {
        case "get_brief": return getBrief(try account(args))
        case "find_images": return try findImages(args)
        case "make_slideshow": return try makeSlideshow(args)
        case "list_drafts":
            var status: DraftStatus?
            if let raw = args["status"] {
                guard let s = raw as? String, let st = DraftStatus(rawValue: s) else {
                    throw MCPToolError.bad("status must be one of: waiting, approved, skipped, posted")
                }
                status = st
            }
            let lines = try drafts(of: try account(args), status: status).map { "\($0.id)\t\($0.status.rawValue)\t\($0.slides.count) slides\t\(Self.oneLine($0.title, max: 80))" }
            return lines.isEmpty ? "No drafts." : lines.joined(separator: "\n")
        case "get_draft":
            guard let id = args["id"] as? String else { throw MCPToolError.bad("id is required") }
            guard id.range(of: "^[0-9a-f]{8}$", options: .regularExpression) != nil else {
                throw MCPToolError.bad("id must be 8 lowercase hex characters, like the ids list_drafts returns")
            }
            let d = try store.get(id)
            var out = String(decoding: try DraftStore.encoder.encode(d), as: UTF8.self)
            out += "\nslide PNGs:\n" + d.slides.indices.map { store.slidePNG(draftID: id, index: $0).path }.joined(separator: "\n")
            return out
        case "find_trends": return try findTrends(args)
        case "what_works": return try whatWorks(try account(args))
        case "list_blueprints": return listBlueprints(args)
        case "get_blueprint":
            guard let id = args["id"] as? String, !id.isEmpty else { throw MCPToolError.bad("id is required") }
            guard let b = BlueprintLibrary(storeRoot: store.root).get(id) else {
                throw MCPToolError.bad("No blueprint with id \(id). Use list_blueprints to see the ids.")
            }
            return b.detail
        case "edit_slide": return try editSlide(args)
        case "set_caption": return try setCaption(args)
        case "remix_draft": return try remixDraft(args)
        case "approve_draft": return try approveDraft(args)
        case "skip_draft": return try skipDraft(args)
        case "schedule_post": return try schedulePost(args)
        case "list_accounts": return listAccounts()
        case "post_draft": return try postDraft(args)
        default: throw MCPToolError.unknownTool
        }
    }

    /// One line, no tabs or newlines, capped.
    static func oneLine(_ s: String, max: Int) -> String {
        let flat = s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return flat.count > max ? String(flat.prefix(max - 1)) + "…" : flat
    }

    /// True when ImageIO can open the file as at least one image.
    static func decodable(_ url: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(src) > 0
    }

    /// The account an `account` argument names (id or @handle), else the active one; nil only when there are no accounts.
    func account(_ args: [String: Any]) throws -> Account? {
        if let ref = args["account"] as? String, !ref.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let a = accounts.resolve(ref) else { throw MCPToolError.bad("unknown account \(ref): use an id or @handle from list_accounts") }
            return a
        }
        return accounts.activeAccount()
    }

    /// The drafts that belong to an account (a draft without one belongs to the first account); all of them with no accounts.
    func drafts(of account: Account?, status: DraftStatus? = nil) throws -> [Draft] {
        let all = try store.list(status: status)
        guard let account else { return all }
        let first = accounts.accounts().first?.id
        return all.filter { ($0.accountID ?? first) == account.id }
    }

    func getBrief(_ account: Account?) -> String {
        guard let account else {
            let url = store.root.appendingPathComponent("brief.json")
            guard let data = try? Data(contentsOf: url), !data.isEmpty else {
                return "The brief is empty. Ask the user to fill it in GrowMyFeed, or ask them about their business, voice and platforms."
            }
            return String(decoding: data, as: UTF8.self)
        }
        let feed = accounts.feed(account.id)
        guard !feed.about.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "The brief of \(Self.label(account)) is empty. Ask the user to fill it in GrowMyFeed (Settings > Your feed), or ask them what this account is about, its voice and language."
        }
        let b = feed.brief(for: account)
        let json: [String: Any] = ["account": ["id": account.id, "handle": account.handle ?? "", "platform": account.platform.rawValue],
                                   "about": b.about, "voice": b.voice, "platforms": b.platforms, "language": b.language]
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func label(_ a: Account) -> String { a.handle.map { $0.hasPrefix("@") ? $0 : "@" + $0 } ?? "\(a.platform.rawValue) account \(a.id)" }

    func storeSettings() -> [String: Any] {
        (try? Data(contentsOf: store.root.appendingPathComponent("settings.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    func findImages(_ args: [String: Any]) throws -> String {
        guard let topic = args["topic"] as? String, !topic.trimmingCharacters(in: .whitespaces).isEmpty else { throw MCPToolError.bad("topic is required") }
        let requested = (args["limit"] as? Int) ?? 12
        let limit = min(max(1, requested), 25)
        let clamp = requested == limit ? "" : "\n(limit changed from \(requested) to \(limit); the allowed range is 1 to 25.)"
        return try findImagesBody(topic: topic, limit: limit, args: args) + clamp
    }

    func findImagesBody(topic: String, limit: Int, args: [String: Any]) throws -> String {
        let source = (args["source"] as? String) ?? "auto"
        let settings = storeSettings()
        // With accounts the folder is the account's own; with none, the app-wide one.
        let folderSetting = try account(args).map { accounts.feed($0.id).imageFolderPath } ?? (settings["imageFolder"] as? String)
        let folder = folderSetting.flatMap { $0.isEmpty ? nil : $0 }
        let pinterestOn = (settings["pinterest"] as? Bool) ?? true

        var folderHits: [(path: String, score: Int)] = []
        var folderNote = ""
        if source != "pinterest", let folder {
            var isDir: ObjCBool = false
            let expanded = (folder as NSString).expandingTildeInPath
            if !FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) || !isDir.boolValue {
                let msg = "The user's image folder is missing (\(expanded)): ask the user to pick it again in GrowMyFeed."
                if source == "folder" || !pinterestOn { return msg + (pinterestOn ? "" : " Meanwhile make text-only slides: pass an empty string as each slide's image.") }
                folderNote = msg + " Using Pinterest instead.\n"
            } else {
            folderHits = try scanFolder(folder, topic: topic, limit: limit)
            let matched = folderHits.filter { $0.score > 0 }.count
            if source == "folder" || matched > 0 || !pinterestOn {
                if folderHits.isEmpty { return "No images found in the user's folder." + (pinterestOn ? " Try source pinterest." : " Make text-only slides: pass an empty string as each slide's image.") }
                let head = matched == 0
                    ? "Nothing in the user's folder matches the topic. These are just their most recent images, so use them only if they fit:\n"
                    : "From the user's folder: \(matched) match the topic; the rest are their most recent images.\n"
                return head + folderHits.map(\.path).joined(separator: "\n")
            }
            }
        }

        if pinterestOn {
            do {
                let files = try PinterestSource(storeRoot: store.root).find(topic, limit: limit)
                return folderNote + "From Pinterest (other people's pictures, downloaded to this Mac; the user decides what gets posted). Pick ones that fit the slide text.\n"
                    + files.map(\.path).joined(separator: "\n")
            } catch {
                if !folderHits.isEmpty {
                    return folderNote + "Pinterest didn't work (\(error)). Recent images from the user's folder instead:\n" + folderHits.map(\.path).joined(separator: "\n")
                }
                return folderNote + "Pinterest didn't work (\(error)). Make text-only slides: pass an empty string as each slide's image."
            }
        }
        if source == "pinterest" { return "The user turned Pinterest off in GrowMyFeed. Use their folder or make text-only slides." }
        return "The user has no photo folder and Pinterest is off. Make text-only slides: pass an empty string as each slide's image. Mention once that they can add a folder or turn on Pinterest in GrowMyFeed (Settings › Images)."
    }

    /// Images in the folder, best keyword match first, then newest.
    func scanFolder(_ folder: String, topic: String, limit: Int) throws -> [(path: String, score: Int)] {
        let root = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: [.skipsHiddenFiles]) else {
            throw MCPToolError.bad("The image folder can't be read: \(root.path). Ask the user to pick it again in GrowMyFeed.")
        }
        let words = Set(topic.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 })
        var scored: [(path: String, score: Int, date: Date)] = []
        for case let url as URL in en {
            guard Self.imageExts.contains(url.pathExtension.lowercased()) else { continue }
            let rel = String(url.deletingPathExtension().path.dropFirst(root.path.count)).lowercased()
            let parts = Set(rel.split { !$0.isLetter && !$0.isNumber }.map(String.init))
            let score = words.filter { parts.contains($0) }.count
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            scored.append((url.path, score, date))
        }
        scored.sort { ($0.score, $0.date) > ($1.score, $1.date) }
        // Check the best candidates only: skip broken links, empty and undecodable files.
        var good: [(path: String, score: Int)] = []
        for c in scored {
            if good.count >= limit { break }
            let real = URL(fileURLWithPath: c.path).resolvingSymlinksInPath()
            let size = (try? real.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size > 0, Self.decodable(real) else { continue }
            good.append((c.path, c.score))
        }
        return good
    }

    func makeSlideshow(_ args: [String: Any]) throws -> String {
        var notes: [String] = []
        guard let rawTitle = args["title"] as? String, !rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MCPToolError.bad("title is required") }
        var title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.count > 100 { title = String(title.prefix(100)); notes.append("The title was shortened to 100 characters.") }
        guard let raw = args["slides"] as? [[String: Any]], !raw.isEmpty else { throw MCPToolError.bad("slides must be a non-empty array") }
        guard raw.count <= 10 else { throw MCPToolError.bad("a slideshow can have at most 10 slides; you sent \(raw.count)") }
        var slides: [Slide] = []
        for (i, s) in raw.enumerated() {
            let n = i + 1
            guard var text = (s["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw MCPToolError.bad("slide \(n) needs text (a non-empty string)")
            }
            if text.count > 220 { text = String(text.prefix(220)); notes.append("Slide \(n) text was shortened to 220 characters.") }
            var image = ""
            if let v = s["image"] {
                guard let path = v as? String else { throw MCPToolError.bad("slide \(n): image must be a string path, or an empty string for a text slide") }
                image = path
            }
            if !image.isEmpty {
                guard image.hasPrefix("/") else { throw MCPToolError.bad("slide \(n): image must be an absolute path (use a path from find_images): \(image)") }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: image, isDirectory: &isDir) else { throw MCPToolError.bad("slide \(n): image not found: \(image)") }
                guard !isDir.boolValue else { throw MCPToolError.bad("slide \(n): image is a folder, not a picture: \(image)") }
                guard FileManager.default.isReadableFile(atPath: image) else { throw MCPToolError.bad("slide \(n): image can't be read: \(image)") }
                guard Self.decodable(URL(fileURLWithPath: image)) else { throw MCPToolError.bad("slide \(n): the file isn't a picture that can be opened: \(image)") }
            }
            let style = (s["style"] as? String).flatMap(SlideStyle.init(rawValue:)) ?? .outline
            let position = (s["position"] as? String).flatMap(SlidePosition.init(rawValue:)) ?? .middle
            slides.append(Slide(imagePath: image, text: text, style: style, position: position))
        }
        let pinDir = PinterestSource(storeRoot: store.root).cache.standardizedFileURL.path
        let pinterest = slides.indices.filter { URL(fileURLWithPath: slides[$0].imagePath).standardizedFileURL.path.hasPrefix(pinDir + "/") }
        let draft = try store.create(title: title, caption: args["caption"] as? String ?? "", why: args["why"] as? String, slides: slides, accountID: try account(args)?.id)
        let remixNote = startRemix(draft, pinterest: pinterest)
        if !remixNote.isEmpty { notes.append(remixNote) }
        let pngs = draft.slides.indices.map { store.slidePNG(draftID: draft.id, index: $0).path }
        return "Draft \(draft.id) created and waiting for the user's swipe. Nothing was posted.\n"
            + (notes.isEmpty ? "" : notes.joined(separator: "\n") + "\n") + pngs.joined(separator: "\n")
    }

    /// Pinterest pictures are remade as original images in the background (`gmf remix`), so the agent never waits.
    /// Returns a note for the agent.
    func startRemix(_ draft: Draft, pinterest: [Int]) -> String {
        guard !pinterest.isEmpty else { return "" }
        guard (storeSettings()["redraw"] as? Bool) ?? true else { return "Pinterest pictures used as they are (Remix is off)." }
        guard let engine = RemixEngine.available(storeRoot: store.root) else {
            return "Pinterest pictures used as they are: to remake them as original images, sign in to Codex (ChatGPT app) or add an OpenAI key in GrowMyFeed › Settings › Images."
        }
        var d = draft
        d.remix = RemixState(engine: engine.rawValue, slides: pinterest, startedAt: Date())
        try? store.save(d)
        var launched = false
        if ProcessInfo.processInfo.processName == "gmf", let exe = Bundle.main.executablePath {
            launched = RemixJob.launch(gmf: exe, storeRoot: store.root, id: d.id)
        }
        guard launched else {
            d.remix = nil
            try? store.save(d)
            return "Pinterest pictures used as they are (the background remix could not be started)."
        }
        let speed = engine == .codex ? "about a minute per picture, with Codex" : "with the user's OpenAI key"
        return "Remixing \(pinterest.count) Pinterest picture\(pinterest.count == 1 ? "" : "s") into original images in the background (\(speed)). The slides update by themselves; you don't need to wait."
    }

    func listBlueprints(_ args: [String: Any]) -> String {
        let lib = BlueprintLibrary(storeRoot: store.root)
        let niche = args["niche"] as? String
        let list = lib.list(niche: niche)
        if list.isEmpty { return "No blueprints for that niche. Niches: " + lib.niches.joined(separator: ", ") }
        return list.map { "\($0.id)\t\($0.niche)\t\($0.slideCount) slides\t\(Self.oneLine($0.title, max: 80))" }.joined(separator: "\n")
    }

    func findTrends(_ args: [String: Any]) throws -> String {
        guard let topic = args["topic"] as? String, !topic.trimmingCharacters(in: .whitespaces).isEmpty else { throw MCPToolError.bad("topic is required") }
        let limit = min(max(1, (args["limit"] as? Int) ?? 10), 25)
        return try TrendSource(storeRoot: store.root).find(topic, platform: args["platform"] as? String, limit: limit).agentText
    }

    var autoPost: Bool { (storeSettings()["autoPost"] as? Bool) ?? false }

    func listAccounts() -> String {
        let active = accounts.activeAccount()?.id
        var lines = PostPlatform.allCases.filter { !accounts.isConnected($0) }.map { "\($0.rawValue): not connected" }
        for a in accounts.connectedAccounts() {
            let about = Self.oneLine(accounts.feed(a.id).about, max: 100)
            lines.append("account \(a.id): \(a.platform.rawValue) \(a.handle ?? "(name unknown)")" + (a.id == active ? " (active)" : "")
                         + " - about: " + (about.isEmpty ? "(not written yet)" : about))
        }
        let research = PostPlatform.allCases.filter { accounts.isSignedIn($0) }.map(\.rawValue)
        if !research.isEmpty { lines.append("research sign-in (reads trends, never posts): " + research.joined(separator: ", ")) }
        lines.append("posting by you: " + (autoPost ? "allowed" : "not allowed; post_draft only plans, the user confirms in GrowMyFeed"))
        return lines.joined(separator: "\n")
    }

    func postDraft(_ args: [String: Any]) throws -> String {
        guard let id = args["id"] as? String, id.range(of: "^[0-9a-f]{8}$", options: .regularExpression) != nil else {
            throw MCPToolError.bad("id must be 8 lowercase hex characters, like the ids list_drafts returns")
        }
        var account: Account?
        if let aid = args["account"] as? String, !aid.isEmpty {
            guard let a = accounts.account(aid), accounts.isConnected(a) else { throw MCPToolError.bad("unknown account \(aid): use an id from list_accounts") }
            account = a
        }
        let names = (args["platforms"] as? [String]) ?? []
        if names.isEmpty && account == nil { throw MCPToolError.bad("platforms is required: instagram and/or tiktok (or give an account)") }
        var platforms: [PostPlatform] = []
        for n in names {
            guard let p = PostPlatform(name: n) else { throw MCPToolError.bad("unknown platform \(n): use instagram or tiktok") }
            if !platforms.contains(p) { platforms.append(p) }
        }
        if let account {
            if platforms.isEmpty { platforms = [account.platform] }
            guard platforms.contains(account.platform) else { throw MCPToolError.bad("account \(account.id) is on \(account.platform.rawValue), which is not in platforms") }
        }
        var when: Date?
        if let w = args["when"] as? String, !w.isEmpty {
            guard let d = ISO8601DateFormatter().date(from: w) else { throw MCPToolError.bad("when must be an ISO 8601 time like 2026-12-01T18:30:00+01:00") }
            when = d
        }
        let live = (args["live"] as? Bool) ?? false
        var draft = try store.get(id)
        if draft.status == .posted { return "Draft \(id) is already posted. Nothing was done." }
        if draft.status == .skipped { throw MCPToolError.bad("The user skipped draft \(id). Do not post it.") }

        // Not allowed, or planned for later: plan it and leave the rest to the user.
        let future = (when ?? .distantPast) > Date()
        func plan(_ why: String, keepAccount: Bool = true) throws -> String {
            draft.platforms = platforms.map(\.label)
            if keepAccount, let account { draft.accountID = account.id }
            if let when { draft.scheduled = when }
            try store.save(draft)
            let at = when.map { " for \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
            return "Nothing was posted. \(why) Draft \(id) is planned\(at) for \(platforms.map(\.label).joined(separator: " and ")); the user confirms and posts it in GrowMyFeed."
        }
        if !autoPost { return try plan("The user has not turned on 'Let my agent post'.", keepAccount: false) }
        if future { return try plan("Posting later is not something you can do; the user is reminded.") }

        // Only approved drafts go out. A waiting one is approved first, the normal way, and only if the user allows that too.
        if draft.status == .waiting {
            guard autoApprove() else { return try plan("Draft \(id) is not approved yet: the user must approve it (swipe it in GrowMyFeed) before it can be posted.") }
            try ensureNotRemixing(draft)
            do { _ = try approver.approve(id) } catch { throw MCPToolError.bad("couldn't approve draft \(id): \(Redact.error(error))") }
            draft = try store.get(id)
        }
        guard draft.status == .approved else { return try plan("Draft \(id) is \(draft.status.rawValue), not approved: the user must approve it before it can be posted.") }

        let coordinator = PostCoordinator(store: store, accounts: accounts, transport: transport)
        if let account, draft.accountID != account.id { draft.accountID = account.id; try store.save(draft) }
        let (target, wanted, from) = (draft, platforms, account?.id)
        // `live` never overrides the user's choice in Settings: drafts stay drafts.
        let userAllowsLive = accounts.config().tiktokPostsPublicly
        let mode: PostMode = live && userAllowsLive ? .direct : .inboxDraft
        let results = Self.blocking { await coordinator.post(target, to: wanted, tiktokMode: mode, automatic: true, accountID: from) }
        var out = results.map { $0.outcome.map { "\($0.platform.rawValue): \($0.note)" } ?? "\($0.platform.rawValue): failed. \($0.error ?? "")" }.joined(separator: "\n")
        if live && !userAllowsLive && platforms.contains(.tiktok) { out += "\nThe user set TikTok to drafts, so this went to drafts." }
        return out
    }

    /// Runs async work to the end from the synchronous tool call (the agent tool process has nothing else to do meanwhile).
    static func blocking<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let box = ResultBox<T>()
        let sem = DispatchSemaphore(value: 0)
        Task.detached { box.value = await work(); sem.signal() }
        sem.wait()
        return box.value!
    }

    func whatWorks(_ account: Account?) throws -> String {
        let all = try drafts(of: account)
        let approved = all.filter { $0.status == .approved }
        let skipped = all.filter { $0.status == .skipped }
        func titles(_ ds: [Draft]) -> String {
            ds.isEmpty ? "  (none yet)" : ds.prefix(10).map { "  - \($0.title)" }.joined(separator: "\n")
        }
        let insights = Insights.compute(all)
        return "approved: \(approved.count), skipped: \(skipped.count), waiting: \(all.filter { $0.status == .waiting }.count)\n"
            + "Last approved:\n\(titles(approved))\nLast skipped:\n\(titles(skipped))"
            + (insights.count > 0 ? "\n" + insights.summary : "")
    }
}
