import Foundation

public enum SlideStyle: String, Codable, CaseIterable, Sendable {
    case outline, shadow, box

    public var label: String { rawValue.capitalized }
}

public enum SlidePosition: String, Codable, CaseIterable, Sendable {
    case top, middle, bottom

    public var label: String { rawValue.capitalized }
}

public enum DraftStatus: String, Codable, Sendable {
    /// `approved` is shown as "Ready" in the app; `posted` is set by hand after posting.
    case waiting, approved, skipped, posted
}

public struct Slide: Codable, Equatable, Sendable {
    public var imagePath: String
    public var text: String
    public var style: SlideStyle
    public var position: SlidePosition
    /// 1 is the automatic size; the editor's corner handles change it.
    public var textScale: Double

    public init(imagePath: String, text: String, style: SlideStyle = .outline, position: SlidePosition = .middle, textScale: Double = 1) {
        self.textScale = textScale
        self.imagePath = imagePath
        self.text = text
        self.style = style
        self.position = position
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        imagePath = try c.decode(String.self, forKey: .imagePath)
        text = try c.decode(String.self, forKey: .text)
        style = try c.decodeIfPresent(SlideStyle.self, forKey: .style) ?? .outline
        position = try c.decodeIfPresent(SlidePosition.self, forKey: .position) ?? .middle
        textScale = try c.decodeIfPresent(Double.self, forKey: .textScale) ?? 1
    }
}

/// Numbers the user types in after posting by hand.
public struct PostStats: Codable, Equatable, Sendable {
    public var views: Int
    public var likes: Int
    public var saves: Int
    public var shares: Int
    public var recorded: Date
    /// When the platform last gave these numbers; nil means the user typed them.
    public var fetchedAt: Date?

    public init(views: Int, likes: Int, saves: Int, shares: Int, recorded: Date = Date(), fetchedAt: Date? = nil) {
        self.views = views
        self.likes = likes
        self.saves = saves
        self.shares = shares
        self.recorded = recorded
        self.fetchedAt = fetchedAt
    }

    /// Typed by the user rather than read from the platform.
    public var typed: Bool { fetchedAt == nil }

    /// What the platform reported. A number it did not report stays as it was (a typed number is never replaced by nothing).
    public func merging(_ f: FetchedStats, at now: Date) -> PostStats {
        PostStats(views: f.views ?? views, likes: f.likes ?? likes, saves: f.saves ?? saves, shares: f.shares ?? shares,
                  recorded: recorded, fetchedAt: now)
    }
}

/// Numbers read from a platform; nil for a number the platform did not give.
public struct FetchedStats: Equatable, Sendable {
    public var views: Int?, likes: Int?, saves: Int?, shares: Int?
    public init(views: Int? = nil, likes: Int? = nil, saves: Int? = nil, shares: Int? = nil) {
        self.views = views; self.likes = likes; self.saves = saves; self.shares = shares
    }
    public var isEmpty: Bool { views == nil && likes == nil && saves == nil && shares == nil }
}

/// The platform's id of a post made from GrowMyFeed, kept to read its numbers later.
public struct PostRef: Codable, Equatable, Sendable {
    public var platform: String
    public var accountID: String?
    /// Instagram: the media id. TikTok: the publish_id.
    public var id: String
    /// TikTok: the video id, once the publish status has given it.
    public var videoID: String?
    public init(platform: String, accountID: String?, id: String, videoID: String? = nil) {
        self.platform = platform; self.accountID = accountID; self.id = id; self.videoID = videoID
    }
}

public struct Draft: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var caption: String
    public var created: Date
    public var status: DraftStatus
    public var slides: [Slide]
    /// Why the agent made this draft; shown in the swipe inspector.
    public var why: String?
    /// When the draft was approved, skipped or posted.
    public var decided: Date?
    /// When the draft was last approved (decided is overwritten by later changes).
    public var approvedAt: Date?
    /// When the user marked it posted.
    public var postedAt: Date?
    /// Where it went out, when posted from GrowMyFeed ("instagram", "tiktok", "phone", "folder").
    public var postedTo: [String]?
    /// Platforms that took the post but have not made it live yet ("tiktok": sent to the inbox, or still processing).
    public var pendingPlatforms: [String]?
    /// The folder the approved slides were exported to (set by the approver).
    public var approvedFolderPath: String?
    public var platforms: [String]?
    /// The account this draft belongs to (an id from accounts.json); nil in old drafts until they are assigned one.
    public var accountID: String?
    /// Planned post time; only meaningful for approved drafts.
    public var scheduled: Date?
    /// How a post planned in the Schedule sheet goes out; nil for plain reminders (and agent plans).
    public var scheduleOptions: ScheduleOptions?
    /// Set when GrowMyFeed's server posted it while the Mac was off.
    public var serverPostedAt: Date?
    /// What the server last said about this draft's job (queued, posting, paused, done, pending, failed, cancelled); nil without one.
    public var serverState: String?
    /// The server's own sentence for the state, shown as it is ("Waiting for your licence", "It's in your TikTok drafts").
    public var serverNote: String?
    /// Views, likes, saves and shares, once the user records them.
    public var stats: PostStats?
    /// The platform ids of where it went out from GrowMyFeed, for reading views back.
    public var postRefs: [PostRef]?
    /// When the platforms were last asked for numbers.
    public var statsCheckedAt: Date?
    /// Platforms whose sign-in lacks the permission to read numbers ("tiktok", "instagram").
    public var statsReconnect: [String]?
    /// Set while Pinterest pictures are being remade in the background.
    public var remix: RemixState?

    /// When the post went out, as well as we know: marked posted, else planned, else decided.
    public var postTime: Date? { postedAt ?? scheduled ?? decided }

    public init(id: String, title: String, caption: String, created: Date = Date(),
                status: DraftStatus = .waiting, slides: [Slide], why: String? = nil) {
        self.why = why
        self.id = id
        self.title = title
        self.caption = caption
        self.created = created
        self.status = status
        self.slides = slides
    }
}

/// Input shape of `gmf make --json` (same as the future MCP make_slideshow).
public struct MakeRequest: Codable, Sendable {
    public struct SlideInput: Codable, Sendable {
        public var image: String
        public var text: String
        public var style: SlideStyle?
        public var position: SlidePosition?
    }
    public var title: String
    public var caption: String?
    public var why: String?
    public var slides: [SlideInput]
}

/// A background remix in progress: which engine, and which slides hold Pinterest pictures.
public struct RemixState: Codable, Equatable, Sendable {
    public var engine: String
    public var slides: [Int]
    /// When the job was started; nil in old drafts.
    public var startedAt: Date?
    /// Short reason when no (or only some) pictures could be remixed; the rest keep their original picture.
    public var failed: String?
    public init(engine: String, slides: [Int], startedAt: Date? = nil, failed: String? = nil) {
        self.engine = engine; self.slides = slides; self.startedAt = startedAt; self.failed = failed
    }
    /// Running for over 15 minutes without a failure: the background job is probably dead (`gmf remix <id>` retries).
    public var isStale: Bool {
        guard failed == nil, let startedAt else { return false }
        return Date().timeIntervalSince(startedAt) > 15 * 60
    }
}
