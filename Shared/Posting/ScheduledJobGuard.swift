import Foundation

/// The one rule for server jobs: a job exists only while its draft is still wanted. Every place that changes a draft's status,
/// plan or existence ends in `enforce`, which cancels the jobs of drafts that were posted by hand, skipped, moved back, deleted,
/// unscheduled or already sent, so a new path that forgets to cancel is still caught.
public enum ScheduledJobGuard {
    /// Whether the job must come off the server, given the draft as it is now (nil: deleted).
    public static func shouldCancel(_ draft: Draft?, job: JobCredential) -> Bool {
        // The Mac has posted and is telling the server: nothing to cancel any more.
        if job.unsentResult != nil || job.cancelRequested { return false }
        guard let d = draft else { return true }
        // `.posted` means SOME platform went out; the job is still wanted unless its own platform went.
        if (d.status != .approved && d.status != .posted) || d.scheduled == nil { return true }
        let went = Set((d.postedTo ?? []) + (d.pendingPlatforms ?? []))
        return went.contains(job.postPlatform.rawValue)
    }

    /// Cancels every job that is no longer wanted. Returns how many could not be confirmed (they are retried at the next sync).
    @discardableResult
    public static func enforce(_ service: ServerScheduleService) async -> Int {
        var open = 0
        for (draftID, job) in service.vault.jobs() where shouldCancel(try? service.store.get(draftID), job: job) {
            do { try await service.cancel(draftID: draftID) } catch { open += 1 }
        }
        return open
    }
}

/// A TikTok post made by hand (Post button, agent post_draft) for a draft that also has a server job.
public enum ManualClaim: Sendable {
    /// No job: post as usual.
    case free
    /// The job was claimed: post, then report the result.
    case claimed(JobCredential)
    /// The server (its worker) already has it.
    case taken
    /// The server could not be asked, so nothing is posted: it might be posting the same thing.
    case unreachable
}

extension ServerScheduleService {
    static func interruptedNote(_ p: PostPlatform) -> String { "Interrupted. Check \(p.label) before trying again." }
    static let inFlightFor: TimeInterval = 10 * 60

    func claimForManualPost(_ draftID: String, platform: PostPlatform) async -> ManualClaim {
        // A job of another platform is not touched by a post to this one.
        guard let cred = vault.job(draftID), cred.postPlatform == platform else { return .free }
        guard let (_, status) = try? await send("POST", "/jobs/\(cred.jobID)/claim", headers: headers(cred)) else { return .unreachable }
        switch status {
        case 200: return .claimed(await markInFlight(draftID, cred))
        case 404:
            try? vault.setJob(nil, for: draftID)
            return .free
        case 409: return .taken
        default: return .unreachable
        }
    }

    /// Stores the safe answer first: if the app dies while posting, the server hears "check TikTok", never "failed".
    func markInFlight(_ draftID: String, _ cred: JobCredential) async -> JobCredential {
        var c = cred
        c.unsentResult = JobResult(state: "pending", note: Self.interruptedNote(c.postPlatform), publishID: nil, inbox: false)
        c.inFlightSince = now()
        try? vault.setJob(c, for: draftID)
        return c
    }

    /// What the Mac's own post says to the server.
    func report(_ draftID: String, _ cred: JobCredential, _ result: JobResult) async {
        var c = cred
        c.unsentResult = result
        c.inFlightSince = nil
        try? vault.setJob(c, for: draftID)
        try? await sendResult(draftID, c)
    }

    func report(_ draftID: String, _ cred: JobCredential, outcome: PostOutcome?, error: String?) async {
        let r = outcome.map { JobResult(outcome: $0) } ?? JobResult(state: "failed", note: error ?? "\(cred.postPlatform.label) did not take it.", publishID: nil, inbox: false)
        await report(draftID, cred, r)
    }

    /// The agent's plan for a draft, following the user's settings (never the agent's choice): drafts, or public when the user allows it.
    func agentOptions(for draft: Draft) -> ScheduleOptions? {
        // One server job per draft: TikTok when the plan has it, otherwise Instagram (which has no drafts mode and no privacy level).
        let planned = draft.platforms ?? []
        if !planned.contains("TikTok"), planned.contains("Instagram"), let account = accounts.account(for: draft, on: .instagram), accounts.isConnected(account) {
            return ScheduleOptions(accountID: account.id, mode: .direct, visibility: .public)
        }
        guard planned.contains("TikTok"), let account = accounts.account(for: draft, on: .tiktok), accounts.isConnected(account) else { return nil }
        let config = accounts.config()
        return ScheduleOptions(accountID: account.id, mode: config.tiktokPostsPublicly ? .direct : .drafts,
                               visibility: config.tiktokPostsPublicly ? ScheduleVisibility(tiktokLevel: config.tiktokPrivacy) : .onlyMe)
    }

    /// An agent's plan (a time and TikTok, no options yet) of a draft the user has approved since: it becomes a server job now,
    /// if 'Let my agent post' is on. Tried once; the draft then carries options (and the reason, if it failed).
    public func createAgentJobs(autoPost: Bool) async {
        guard autoPost else { return }
        for d in (try? store.list()) ?? [] where d.status == .approved && d.scheduleOptions == nil && vault.job(d.id) == nil {
            guard let at = d.scheduled, at > now().addingTimeInterval(-300), let o = agentOptions(for: d) else { continue }
            do { try await submit(draftID: d.id, at: at, options: o) }
            catch {
                var failed = (try? store.get(d.id)) ?? d
                failed.scheduleOptions = ScheduleOptions(accountID: o.accountID, mode: o.mode, visibility: o.visibility, offMac: false)
                failed.serverNote = Redact.error(error)
                try? store.save(failed)
            }
        }
    }
}
