import Foundation

/// Tools that change drafts that already exist: edit a slide, the caption, remix, approve, skip, schedule.
extension MCPTools {
    static let idHelp = "The 8-character draft id (lowercase hex) from list_drafts or make_slideshow"

    nonisolated(unsafe) static let editDefinitions: [[String: Any]] = [
        tool("edit_slide", "Changes one slide of a draft: its text, style, position or picture. Only the fields you pass change. The slide is drawn again. Use this when the user asks for a change to a slide." + note, [
            "id": ["type": "string", "description": idHelp],
            "index": ["type": "integer", "description": "Slide number, starting at 1"],
            "text": ["type": "string", "description": "New slide text, at most 220 characters"],
            "style": ["type": "string", "enum": ["outline", "shadow", "box"]],
            "position": ["type": "string", "enum": ["top", "middle", "bottom"]],
            "image": ["type": "string", "description": "Absolute path to a picture from find_images, or an empty string for a text slide on a colour background"],
        ], required: ["id", "index"]),
        tool("set_caption", "Replaces a draft's caption (at most 2200 characters)." + note, [
            "id": ["type": "string", "description": idHelp],
            "caption": ["type": "string"],
        ], required: ["id", "caption"]),
        tool("remix_draft", "Makes a new draft from an existing one: the slides and caption are copied and the original stays as it is. Returns the new draft id; then change it with edit_slide and set_caption." + note, [
            "id": ["type": "string", "description": idHelp],
            "how": ["type": "string", "description": "What the new version should be, in a few words, e.g. 'shorter, a stronger first line'"],
        ], required: ["id", "how"]),
        tool("approve_draft", "Approves a waiting draft (exports it to the user's Approved folder). Works only when the user turned on \"Let my agent keep posts\" in Settings; otherwise it tells you to ask the user to swipe." + note, [
            "id": ["type": "string", "description": idHelp],
        ], required: ["id"]),
        tool("skip_draft", "Skips a waiting draft. Works only when the user turned on \"Let my agent keep posts\" in Settings; otherwise it tells you to ask the user to swipe." + note, [
            "id": ["type": "string", "description": idHelp],
        ], required: ["id"]),
        tool("schedule_post", "Plans when and where a draft gets posted: sets the time and the platforms (and, with `account`, which account it belongs to). The user gets a reminder at that time once the draft is approved. Nothing is posted by this tool." + note, [
            "id": ["type": "string", "description": idHelp],
            "at": ["type": "string", "description": "ISO 8601 date and time with a time zone, e.g. 2026-12-01T18:30:00+01:00. Must be in the future."],
            "platforms": ["type": "array", "items": ["type": "string", "enum": ["TikTok", "Instagram"]], "description": "TikTok, Instagram or both"],
            "account": ["type": "string", "description": "Optional: an account id or @handle from list_accounts. Default: the draft keeps its own account."],
        ], required: ["id", "at", "platforms"]),
    ]

    // MARK: Helpers

    static func validID(_ args: [String: Any]) throws -> String {
        guard let id = args["id"] as? String else { throw MCPToolError.bad("id is required") }
        guard id.range(of: "^[0-9a-f]{8}$", options: .regularExpression) != nil else {
            throw MCPToolError.bad("id must be 8 lowercase hex characters, like the ids list_drafts returns")
        }
        return id
    }

    func draft(_ id: String) throws -> Draft {
        do { return try store.get(id) } catch { throw MCPToolError.bad("no draft with id \(id)") }
    }

    /// A draft whose Pinterest pictures are still being remade is rewritten by that job: wait for it.
    func ensureNotRemixing(_ d: Draft) throws {
        if let r = d.remix, r.failed == nil, !r.isStale {
            throw MCPToolError.bad("Draft \(d.id) is still having its pictures remade in the background. Try again in a minute.")
        }
    }

    var approver: Approver {
        approvedRoot.map { Approver(store: store, outputRoot: $0) } ?? Approver(store: store)
    }

    static let backToWaiting = "The draft was approved; because it changed it is back to waiting and the user must approve it again."

    /// An edited approved draft is no longer what the user approved: back to waiting, exported folder to the Trash.
    func unapprove(_ id: String) throws {
        do { try approver.unapprove(id) } catch { throw MCPToolError.bad("couldn't put draft \(id) back to waiting: \(error)") }
    }

    func autoApprove() -> Bool { (storeSettings()["autoApprove"] as? Bool) == true }

    static let askToSwipe = "The user has not let their agent approve or skip drafts. Ask the user to swipe the draft approve or skip in GrowMyFeed."

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    // MARK: Tools

    func editSlide(_ args: [String: Any]) throws -> String {
        let id = try Self.validID(args)
        guard let index = args["index"] as? Int, index >= 1 else { throw MCPToolError.bad("index is required: the slide number, starting at 1") }
        var d = try draft(id)
        guard index <= d.slides.count else { throw MCPToolError.bad("draft \(id) has \(d.slides.count) slides; index \(index) is too high") }
        try ensureNotRemixing(d)
        guard d.status != .posted else { throw MCPToolError.bad("draft \(id) is already posted and can't be changed") }
        let wasApproved = d.status == .approved
        var notes: [String] = []
        var changed = false
        let i = index - 1
        if let v = args["text"] {
            guard var text = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw MCPToolError.bad("text must be a non-empty string")
            }
            if text.count > 220 { text = String(text.prefix(220)); notes.append("The text was shortened to 220 characters.") }
            d.slides[i].text = text
            changed = true
        }
        if let v = args["style"] {
            guard let s = (v as? String).flatMap(SlideStyle.init(rawValue:)) else { throw MCPToolError.bad("style must be one of: outline, shadow, box") }
            d.slides[i].style = s
            changed = true
        }
        if let v = args["position"] {
            guard let p = (v as? String).flatMap(SlidePosition.init(rawValue:)) else { throw MCPToolError.bad("position must be one of: top, middle, bottom") }
            d.slides[i].position = p
            changed = true
        }
        if let v = args["image"] {
            guard let path = v as? String else { throw MCPToolError.bad("image must be a string path, or an empty string for a text slide") }
            if !path.isEmpty {
                guard path.hasPrefix("/") else { throw MCPToolError.bad("image must be an absolute path (use a path from find_images): \(path)") }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { throw MCPToolError.bad("image not found: \(path)") }
                guard !isDir.boolValue else { throw MCPToolError.bad("image is a folder, not a picture: \(path)") }
                guard FileManager.default.isReadableFile(atPath: path) else { throw MCPToolError.bad("image can't be read: \(path)") }
                guard Self.decodable(URL(fileURLWithPath: path)) else { throw MCPToolError.bad("the file isn't a picture that can be opened: \(path)") }
            }
            d.slides[i].imagePath = path
            changed = true
        }
        guard changed else { throw MCPToolError.bad("nothing to change: pass text, style, position or image") }
        do { d = try store.update(d) } catch { throw MCPToolError.bad("\(error)") }
        if wasApproved { notes.append(Self.backToWaiting) ; try unapprove(id) }
        return "Slide \(index) of draft \(id) updated.\n" + (notes.isEmpty ? "" : notes.joined(separator: "\n") + "\n")
            + store.slidePNG(draftID: id, index: i).path
    }

    func setCaption(_ args: [String: Any]) throws -> String {
        let id = try Self.validID(args)
        guard var caption = args["caption"] as? String else { throw MCPToolError.bad("caption is required") }
        var d = try draft(id)
        try ensureNotRemixing(d)
        guard d.status != .posted else { throw MCPToolError.bad("draft \(id) is already posted and can't be changed") }
        let wasApproved = d.status == .approved
        var note = ""
        if caption.count > 2200 { caption = String(caption.prefix(2200)); note = " (shortened to 2200 characters)" }
        d.caption = caption
        do { try store.save(d) } catch { throw MCPToolError.bad("\(error)") }
        if wasApproved { try unapprove(id); note += " " + Self.backToWaiting }
        return "Caption of draft \(id) updated\(note)."
    }

    func remixDraft(_ args: [String: Any]) throws -> String {
        let id = try Self.validID(args)
        guard let how = (args["how"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !how.isEmpty else {
            throw MCPToolError.bad("how is required: say what the new version should be")
        }
        let d = try draft(id)
        let folder = store.folder(for: id)
        let slides = d.slides.map { s in
            Slide(imagePath: s.imagePath.isEmpty ? "" : folder.appendingPathComponent(s.imagePath).path,
                  text: s.text, style: s.style, position: s.position, textScale: s.textScale)
        }
        var title = d.title
        if !title.hasSuffix(" (remix)") { title = String((title + " (remix)").suffix(100)) }
        let short = Self.oneLine(how, max: 160)
        let new: Draft
        do { new = try store.create(title: title, caption: d.caption, why: "Remix of \(id): \(short)", slides: slides, accountID: d.accountID) }
        catch { throw MCPToolError.bad("\(error)") }
        let pngs = new.slides.indices.map { store.slidePNG(draftID: new.id, index: $0).path }
        return "Draft \(new.id) created from \(id) and waiting for the user's swipe. Change it with edit_slide and set_caption to make it: \(short). Nothing was posted.\n"
            + pngs.joined(separator: "\n")
    }

    func approveDraft(_ args: [String: Any]) throws -> String {
        let id = try Self.validID(args)
        let d = try draft(id)
        guard autoApprove() else { return Self.askToSwipe }
        try ensureNotRemixing(d)
        if d.status == .approved || d.status == .posted { return "Draft \(id) is already \(d.status.rawValue)." }
        do {
            let folder = try approver.approve(id)
            return "Draft \(id) approved and exported to \(folder.path). It is not posted: the user posts it by hand."
        } catch { throw MCPToolError.bad("couldn't approve draft \(id): \(error)") }
    }

    func skipDraft(_ args: [String: Any]) throws -> String {
        let id = try Self.validID(args)
        let d = try draft(id)
        guard autoApprove() else { return Self.askToSwipe }
        guard d.status == .waiting else { return "Draft \(id) is \(d.status.rawValue), not waiting, so it was left as it is." }
        do { try store.setStatus(id, .skipped) } catch { throw MCPToolError.bad("\(error)") }
        return "Draft \(id) skipped."
    }

    func schedulePost(_ args: [String: Any]) throws -> String {
        let id = try Self.validID(args)
        guard let at = args["at"] as? String, let when = Self.parseDate(at.trimmingCharacters(in: .whitespaces)) else {
            throw MCPToolError.bad("at must be an ISO 8601 date and time with a time zone, like 2026-12-01T18:30:00+01:00")
        }
        guard when > Date().addingTimeInterval(-60) else { throw MCPToolError.bad("at is in the past; pick a time that is still to come") }
        guard let raw = args["platforms"] as? [String], !raw.isEmpty else { throw MCPToolError.bad("platforms must list TikTok, Instagram or both") }
        var platforms: [String] = []
        for p in raw {
            guard let name = ["tiktok": "TikTok", "instagram": "Instagram"][p.lowercased().trimmingCharacters(in: .whitespaces)] else {
                throw MCPToolError.bad("unknown platform \"\(p)\": use TikTok or Instagram")
            }
            if !platforms.contains(name) { platforms.append(name) }
        }
        var d = try draft(id)
        guard d.status == .waiting || d.status == .approved else {
            throw MCPToolError.bad("draft \(id) is \(d.status.rawValue); only waiting or approved drafts can be scheduled")
        }
        if (args["account"] as? String)?.isEmpty == false, let owner = try account(args) {
            guard platforms.compactMap({ PostPlatform(name: $0) }).contains(owner.platform) else {
                throw MCPToolError.bad("\(Self.label(owner)) is on \(owner.platform.label), which is not in platforms")
            }
            d.accountID = owner.id
        }
        d.scheduled = when
        d.platforms = platforms
        d.scheduleOptions = nil   // an agent plan: the app may turn it into a server job when the user approves it
        do { try store.save(d) } catch { throw MCPToolError.bad("\(error)") }
        let tail = d.status == .approved ? "The user gets a reminder then." : "The user gets a reminder then, once they approve it."
        return "Draft \(id) planned for \(at) on \(platforms.joined(separator: " and ")). \(tail) Nothing was posted." + serverJob(d, at: when)
    }

    /// With 'Let my agent post' on, an approved TikTok plan also becomes a server job, so it goes out with the Mac off. It
    /// follows the user's settings (drafts or public, and their privacy level); the agent never picks them. Off, or for a draft
    /// that is not approved yet, the plan stays a reminder (the app makes the job when the user approves it). Whenever the plan
    /// changes and no new job is made, the old job comes off the server.
    private func serverJob(_ d: Draft, at when: Date) -> String {
        let service = ServerScheduleService(store: store, accounts: accounts, transport: transport)
        let id = d.id
        guard autoPost, d.status == .approved, let options = service.agentOptions(for: d) else {
            let left: Bool = Self.blocking {
                do { try await service.cancel(draftID: id); return false } catch { return service.vault.job(id) != nil }
            }
            return left ? " The earlier plan could not be taken off the server yet; it will be cancelled again soon." : ""
        }
        let failure: String? = Self.blocking {
            do { try await service.submit(draftID: id, at: when, options: options); return nil }
            catch { return Redact.error(error) }
        }
        if let failure { return " TikTok: not handed to the server (\(failure)); the reminder on the user's Mac is all there is." }
        return " TikTok: also handed to GrowMyFeed's server, so it posts with the Mac off (\(options.mode == .direct ? "as the user's public setting says" : "to the user's TikTok drafts"))."
    }
}
