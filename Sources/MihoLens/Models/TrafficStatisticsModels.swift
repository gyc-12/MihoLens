import Foundation

enum TrafficStatisticsRange: String, CaseIterable, Sendable, Equatable {
    case day, week, month

    var bucketCount: Int {
        switch self {
        case .day: 24
        case .week: 7
        case .month: 30
        }
    }

    func bucketStart(for date: Date, calendar: Calendar) -> Date {
        guard self == .day else { return calendar.startOfDay(for: date) }
        let hour = calendar.dateInterval(of: .hour, for: date)?.start ?? date
        // A fractional DST transition can split a local clock hour into two distinct buckets.
        if let transition = calendar.timeZone.nextDaylightSavingTimeTransition(after: hour), transition <= date {
            return transition
        }
        return hour
    }

    func bucketStarts(now: Date, calendar: Calendar) -> [Int64] {
        var start = self.bucketStart(for: now, calendar: calendar)
        var starts: [Int64] = []
        for _ in 0..<self.bucketCount {
            starts.append(Int64(start.timeIntervalSince1970))
            start = self.bucketStart(for: start.addingTimeInterval(-1), calendar: calendar)
        }
        return starts.reversed()
    }
}

enum TrafficOutboundKind: Int, Codable, Sendable {
    case direct = 0, proxy = 1
}

enum TrafficOutboundFilter: String, CaseIterable, Sendable, Equatable {
    case all, proxy, direct

    var outbound: TrafficOutboundKind? {
        switch self {
        case .all: nil
        case .proxy: .proxy
        case .direct: .direct
        }
    }
}

enum TrafficRankingDimension: String, CaseIterable, Sendable, Equatable {
    case apps, domains, policies
}

struct TrafficTimeBucket: Sendable, Equatable {
    let timestamp: Date
    var upload: Int64 = 0
    var download: Int64 = 0
    var proxyBytes: Int64 = 0
    var directBytes: Int64 = 0
}

struct TrafficAppRanking: Sendable, Equatable {
    let appName: String
    let appPath: String
    let upload: Int64
    let download: Int64
    let proxyBytes: Int64
    let directBytes: Int64
    let connHits: Int64
    var totalBytes: Int64 { self.upload + self.download }
}

struct TrafficDomainRanking: Sendable, Equatable {
    let domain: String
    let upload: Int64
    let download: Int64
    let proxyBytes: Int64
    let directBytes: Int64
    let connHits: Int64
    var totalBytes: Int64 { self.upload + self.download }
}

struct TrafficDrilldownEntry: Sendable, Equatable {
    let name: String
    let path: String
    let upload: Int64
    let download: Int64
    let proxyBytes: Int64
    let directBytes: Int64
    var totalBytes: Int64 { self.upload + self.download }
}

struct TrafficStatisticsReport: Sendable, Equatable {
    let range: TrafficStatisticsRange
    let filter: TrafficOutboundFilter
    let totalUpload: Int64
    let totalDownload: Int64
    let proxyTotal: Int64
    let directTotal: Int64
    let series: [TrafficTimeBucket]
    let topApps: [TrafficAppRanking]
    let topDomains: [TrafficDomainRanking]
    var topPolicies: [TrafficDrilldownEntry] = []
}

struct TrafficUsageEntry: Sendable, Equatable {
    struct Key: Hashable, Sendable {
        let targetID: String
        let bucketTimestamp: Int64
        let appName: String
        let domain: String
        let outbound: TrafficOutboundKind
        var policy = ""
    }

    let key: Key
    var appPath: String
    var upload: Int64
    var download: Int64
    var connHits: Int64
}
