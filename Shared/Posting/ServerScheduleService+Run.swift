import Foundation

/// Claiming at due time while the Mac is on, and reading back what the server did while it was off.
extension ServerScheduleService {
    static let inboxLine = "It's in your TikTok drafts"
    static let pausedLine = "Waiting for your licence"

    func headers(_ cred: JobCredential) -> [String: String] { ["X-Job-Secret": cred.secret] }

    // MARK: Mac first

    /// Posts the jobs that are due from this Mac. The server's claim is the lock: nothing is posted here unless it said yes
    /// (the worker may be posting the same job). Returns one sentence per job this Mac posted.
    @discardableResult
    public func runDue() async -> [String] {
        var notes: [String] = []
        for (draftID, cred) in vault.jobs() where cred.unsentResult == nil && !cred.cancelRequested && cred.dueAt <= now() {
            if let line = await runOne(draftID, cred) { notes.append(line) }
        }
        return notes
    }

    func runOne(_ draftID: String, _ cred: JobCredential) async -> String? {
        // A post the user moved back, deleted or sent by hand must not go out from the server either.
        let current = try? store.get(draftID)
        guard let draft = current, !ScheduledJobGuard.shouldCancel(current, job: cred) else {
            try? await cancel(draftID: draftID)
            return nil
        }
        guard let lock = PostLock.acquire(root: store.root, id: draftID, now: now()) else { return nil }
        defer { lock.release() }
        guard let (_, status) = try? await send("POST", "/jobs/\(cred.jobID)/claim", headers: headers(cred)) else { return nil }
        switch status {
        case 200: return await postClaimed(draftID, draft, cred)
        case 409, 404: try? await refresh(draftID, cred); return nil   // the server has it: just read its answer
        default: return nil
        }
    }

    func postClaimed(_ draftID: String, _ draft: Draft, _ cred: JobCredential) async -> String {
        let coordinator = PostCoordinator(store: store, accounts: accounts, transport: transport, sleep: sleep, now: now)
        let held = await markInFlight(draftID, cred)
        let result: JobResult
        do {
            let platform = cred.postPlatform
            guard let account = accounts.account(cred.accountID) else { throw PostingError.notConnected(platform) }
            let urls = cred.imageKeys.compactMap { URL(string: server.url("/i/" + $0)) }
            guard urls.count == cred.imageKeys.count else { throw PostingError.api("A picture address was not valid.") }
            let token = try await coordinator.freshToken(account)
            let poster: PostingService = platform == .instagram
                ? InstagramPoster(token: token, transport: transport, sleep: sleep)
                : TikTokPoster(token: token, transport: transport, sleep: sleep, privacy: cred.visibility.tiktokLevel)
            let o = try await poster.post(title: draft.title, caption: cred.caption, imageURLs: urls, mode: cred.mode == .direct ? .direct : .inboxDraft)
            result = JobResult(outcome: o)
        } catch {
            result = JobResult(state: "failed", note: Redact.error(error), publishID: nil, inbox: false)
        }
        record(draftID, result, platform: cred.postPlatform, coordinator: coordinator, postedAt: nil)
        await report(draftID, held, result)
        return result.note
    }

    /// Tells the server what the Mac posted. Until the server confirms, the result stays in the Keychain and every sync repeats it.
    func sendResult(_ draftID: String, _ cred: JobCredential) async throws {
        guard let result = cred.unsentResult else { return }
        let (data, status) = try await send("POST", "/jobs/\(cred.jobID)/done", headers: headers(cred), json: result.body)
        // 409: the server no longer waits for a result (it timed the job out). Either way there is nothing left to send.
        guard (200..<300).contains(status) || status == 409 || status == 404 else { throw refusal(data, status) }
        try vault.setJob(nil, for: draftID)
    }

    // MARK: Reading back

    /// Looks at every open job: repeats unsent results and cancels, adopts a token the worker rotated, and updates the drafts.
    public func sync() async {
        await ScheduledJobGuard.enforce(self)
        for (draftID, cred) in vault.jobs() {
            if let since = cred.inFlightSince, now().timeIntervalSince(since) < Self.inFlightFor { continue }
            if cred.unsentResult != nil { try? await sendResult(draftID, cred) }
            else if cred.cancelRequested { try? await finishCancel(draftID, cred) }
            else { try? await refresh(draftID, cred) }
        }
        for accountID in vault.links().keys {
            if let a = accounts.account(accountID) { _ = try? await adoptRotatedToken(for: a) }
        }
    }

    func refresh(_ draftID: String, _ cred: JobCredential) async throws {
        let (data, status) = try await send("GET", "/jobs/\(cred.jobID)", headers: headers(cred))
        switch status {
        case 200: try apply(HTTP.json(data), draftID: draftID)
        case 404:
            try vault.setJob(nil, for: draftID)
            try note(draftID, state: nil, text: "The server lost this post, so it only goes out if your Mac is on.")
        default: throw refusal(data, status)
        }
    }

    /// One answer of GET /jobs/:id into the draft. Finished states end the job on this Mac too.
    func apply(_ job: [String: Any], draftID: String) throws {
        let state = job["state"] as? String ?? ""
        let result = job["result"] as? [String: Any]
        let text = result?["note"] as? String
        let inbox = result?["inbox"] as? Bool ?? false
        let at = (job["updatedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? now()
        let coordinator = PostCoordinator(store: store, accounts: accounts, transport: transport, sleep: sleep, now: now)
        let draft = try store.get(draftID)
        let platform = vault.job(draftID)?.postPlatform ?? .tiktok
        let place = platform.rawValue
        switch state {
        case "queued", "posting":
            try note(draftID, state: state, text: nil)
        case "paused":
            try note(draftID, state: state, text: Self.pausedLine)
        case "done":
            let byMac = (draft.postedTo ?? []).contains(place)
            if inbox {
                try? coordinator.markPending(draftID, [place])
                try note(draftID, state: state, text: Self.inboxLine, ended: true)
            } else {
                try? coordinator.markPosted(draftID, to: [place])
                try note(draftID, state: state, text: nil, ended: true, postedAt: byMac ? nil : at)
            }
            try vault.setJob(nil, for: draftID)
        case "pending":
            try? coordinator.markPending(draftID, [place])
            try note(draftID, state: state, text: text ?? "Check \(platform.label) before trying again.", ended: true)
            try vault.setJob(nil, for: draftID)
        case "failed", "cancelled":
            try note(draftID, state: state, text: text ?? (state == "failed" ? "\(platform.label) did not take it." : "This post was cancelled."), ended: true)
            try vault.setJob(nil, for: draftID)
        default:
            break
        }
    }

    /// The Mac posted it itself: show the result on the draft the same way a server result is shown.
    func record(_ draftID: String, _ r: JobResult, platform: PostPlatform, coordinator: PostCoordinator, postedAt: Date?) {
        if r.state == "done" && !r.inbox { try? coordinator.markPosted(draftID, to: [platform.rawValue]) }
        else if r.state != "failed" { try? coordinator.markPending(draftID, [platform.rawValue]) }
        let text = r.inbox ? Self.inboxLine : (r.state == "done" ? nil : r.note)
        try? note(draftID, state: r.state, text: text, ended: true, postedAt: postedAt)
    }
}
