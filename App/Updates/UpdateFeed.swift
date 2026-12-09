import Foundation

/// Which appcast the updater reads. The Info.plist feed, unless the Bool default `GMFLocalUpdateFeed` is true and the
/// date default `GMFLocalUpdateFeedUntil` is still ahead (and not more than 48 hours ahead): then only the fixed local
/// test feed below. The flag expires on its own; no other address can come from preferences.
enum UpdateFeed {
    static let localTest = "http://127.0.0.1:8750/appcast.xml"
    static let flagKey = "GMFLocalUpdateFeed"
    static let untilKey = "GMFLocalUpdateFeedUntil"
    static let maxAhead: TimeInterval = 48 * 3600

    /// True only while `until` lies in the future and no further than 48 hours ahead.
    static func flagActive(until: Date?, now: Date = Date()) -> Bool {
        guard let until else { return false }
        let ahead = until.timeIntervalSince(now)
        return ahead > 0 && ahead <= maxAhead
    }

    static func url(plistFeed: String?, defaults: UserDefaults, now: Date = Date()) -> String? {
        #if DEBUG
        let on = defaults.object(forKey: flagKey) as? Bool == true
        return on && flagActive(until: defaults.object(forKey: untilKey) as? Date, now: now) ? localTest : plistFeed
        #else
        // Release builds only ever use the feed baked into Info.plist.
        return plistFeed
        #endif
    }
}
