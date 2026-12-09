import Foundation

extension AppModel {
    /// Asks TikTok and Instagram for the numbers of posted drafts that are due (see StatsSchedule), then shows them.
    /// `onOpen`: Learn was opened; otherwise the background check after +1h, +24h, +7d and once a day.
    func refreshStats(onOpen: Bool) {
        guard !statsRefreshing else { return }
        statsRefreshing = true
        let coord = coordinator
        Task {
            let report = await coord.refreshStats(onOpen: onOpen)
            statsRefreshing = false
            if report.updated > 0 || !report.reconnect.isEmpty { reload() }
        }
    }

    /// Platforms of the shown posts whose sign-in cannot read numbers yet.
    var statsReconnect: [PostPlatform] {
        let names = Set(posted.flatMap { $0.statsReconnect ?? [] })
        return PostPlatform.allCases.filter { names.contains($0.rawValue) }
    }
}
