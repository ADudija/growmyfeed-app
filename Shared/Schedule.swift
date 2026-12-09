import Foundation

/// Direct posts go live at the time; drafts land in the platform's own drafts (TikTok inbox) for the user to publish.
public enum ScheduleMode: String, Codable, CaseIterable, Sendable {
    case direct, drafts

    public var label: String { self == .direct ? "Direct" : "TikTok drafts" }
}

public enum ScheduleVisibility: String, Codable, CaseIterable, Sendable {
    case `public`, friends, onlyMe

    public var label: String {
        switch self {
        case .public: "Public"
        case .friends: "Friends"
        case .onlyMe: "Only me"
        }
    }
}

/// What the Schedule sheet saves with a draft.
public struct ScheduleOptions: Codable, Equatable, Sendable {
    public var accountID: String?
    public var mode: ScheduleMode
    public var visibility: ScheduleVisibility
    /// True when the post is also handed to the server, so it goes out with the Mac off.
    public var offMac: Bool

    public init(accountID: String? = nil, mode: ScheduleMode = .direct, visibility: ScheduleVisibility = .public, offMac: Bool = false) {
        self.accountID = accountID
        self.mode = mode
        self.visibility = visibility
        self.offMac = offMac
    }
}

/// Where scheduled posts are sent so they go out while the Mac is off. The app uses ServerScheduleService; the local stub is for tests.
public protocol ScheduleService: Sendable {
    /// Platforms the service can post for; Instagram follows TikTok.
    func supports(_ platform: PostPlatform) -> Bool
    func submit(draftID: String, at: Date, options: ScheduleOptions) async throws
    func cancel(draftID: String) async throws
}

/// Keeps jobs in memory only; nothing leaves the Mac.
public actor LocalScheduleService: ScheduleService {
    public private(set) var jobs: [String: Date] = [:]

    public init() {}

    public nonisolated func supports(_ platform: PostPlatform) -> Bool { platform == .tiktok }

    public func submit(draftID: String, at: Date, options: ScheduleOptions) async throws { jobs[draftID] = at }

    public func cancel(draftID: String) async throws { jobs[draftID] = nil }
}

public enum ScheduleCopy {
    /// The server could not take the post: only the reminder on this Mac is left.
    public static let macOnlyNote = "Will post only if your Mac is on"

    /// What the Calendar says under a card: what the server did while the Mac was off, or its note as it is.
    public static func serverLine(_ draft: Draft, calendar: Calendar = .current) -> String? {
        offResult(draft, calendar: calendar) ?? draft.serverNote
    }

    /// "Posted 09:00 while your Mac was off", or nil when the Mac posted it.
    public static func offResult(_ draft: Draft, calendar: Calendar = .current) -> String? {
        guard let at = draft.serverPostedAt else { return nil }
        let c = calendar.dateComponents([.hour, .minute], from: at)
        return String(format: "Posted %02d:%02d while your Mac was off", c.hour ?? 0, c.minute ?? 0)
    }
}
