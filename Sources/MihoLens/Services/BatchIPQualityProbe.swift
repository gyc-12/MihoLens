import CoreFoundation
import Darwin
import Foundation

enum NodeIPQualitySource: String, Equatable, Sendable {
    case ipPure = "ippure"
    case ipQuery = "ipquery"

    var displayName: String {
        switch self {
        case .ipPure: "IPPure"
        case .ipQuery: "IPQuery"
        }
    }
}

enum BatchIPQualityRateLimitSource: Hashable, Sendable {
    case ipPure
    case ipQuery
    case ipWhoIs
    case ripeStat
    case dnsGoogle
}

enum NodeIPPurityTier: String, Equatable, Sendable, CaseIterable {
    case veryClean // 0...15
    case low       // 16...39
    case moderate  // 40...69
    case high      // 70...100
    case unknown

    static func from(score: Int?) -> Self {
        guard let score, (0...100).contains(score) else { return .unknown }
        switch score {
        case ...15: return .veryClean
        case 16...39: return .low
        case 40...69: return .moderate
        default: return .high
        }
    }

    var isLowRisk: Bool {
        self == .veryClean || self == .low
    }

    var isElevatedOrHighRisk: Bool {
        self == .moderate || self == .high
    }

    var titleKey: String {
        "ui.batch_ip_quality.tier.\(self.rawValue)"
    }
}

enum NodeIPQualityFailure: Error, Equatable, Sendable {
    case rateLimited
    case blocked
    case challenge
    case timeout
    case unreachable
    case proxyUnavailable
    case proxyAuthRequired
    case invalidResponse
    case routeSelectionMismatch

    var isProxyFatal: Bool {
        self == .proxyUnavailable || self == .proxyAuthRequired
    }

    var titleKey: String {
        switch self {
        case .rateLimited: "ui.batch_ip_quality.failure.rate_limited"
        case .blocked: "ui.batch_ip_quality.failure.blocked"
        case .challenge: "ui.batch_ip_quality.failure.challenge"
        case .timeout: "ui.common.timeout"
        case .unreachable: "ui.sites.unreachable"
        case .proxyUnavailable: "ui.sites.proxy_unavailable"
        case .proxyAuthRequired: "ui.sites.proxy_auth_required"
        case .invalidResponse: "ui.sites.issue.response"
        case .routeSelectionMismatch: "ui.batch_ip_quality.failure.route_mismatch"
        }
    }
}

enum NodeIPQualityCacheLookup: Equatable, Sendable {
    case ipQuery
    case ipv4Echo

    var displayName: String {
        switch self {
        case .ipQuery: "IPQuery"
        case .ipv4Echo: "ipify"
        }
    }
}

struct NodeIPQualityReport: Equatable, Sendable {
    let primaryIP: String
    var ipv4: String?
    var ipv6: String?
    let countryCode: String?
    let country: String?
    let region: String?
    let city: String?
    let asnNumber: String?
    let asnOrg: String?
    let fraudScore: Int?
    let purityTier: NodeIPPurityTier
    var ipType: EgressIPType
    let ipOrigin: EgressIPOrigin
    var riskFlags: [EgressIPRiskFlag]
    let source: NodeIPQualitySource
    var fallbackReason: NodeIPQualityFailure?
    var cacheLookup: NodeIPQualityCacheLookup? = nil
    var secondaryFailure: NodeIPQualityFailure? = nil
    var scoreSource: NodeIPQualitySource? = nil
    var alternateEgressIP: String? = nil
    var scoreAddressFamily: EgressIPAddressFamily? = nil
    var originSource: EgressIPOriginSource? = nil
    var riskFlagCoverage: EgressRiskFlagCoverage = .unchecked
    var primaryHTTPStatus: Int? = nil
    var primaryRequestAttempted: Bool = true
    var primaryCacheHit: Bool = false
    var primaryCooldownSkipped: Bool = false

    var primaryFailure: NodeIPQualityFailure? {
        self.fallbackReason
    }

    init(
        primaryIP: String,
        ipv4: String?,
        ipv6: String?,
        countryCode: String?,
        country: String?,
        region: String?,
        city: String?,
        asnNumber: String?,
        asnOrg: String?,
        fraudScore: Int?,
        purityTier: NodeIPPurityTier,
        ipType: EgressIPType,
        ipOrigin: EgressIPOrigin,
        riskFlags: [EgressIPRiskFlag],
        source: NodeIPQualitySource,
        fallbackReason: NodeIPQualityFailure? = nil,
        cacheLookup: NodeIPQualityCacheLookup? = nil,
        secondaryFailure: NodeIPQualityFailure? = nil,
        scoreSource: NodeIPQualitySource? = nil,
        alternateEgressIP: String? = nil,
        scoreAddressFamily: EgressIPAddressFamily? = nil,
        originSource: EgressIPOriginSource? = nil,
        riskFlagCoverage: EgressRiskFlagCoverage = .unchecked,
        primaryHTTPStatus: Int? = nil,
        primaryRequestAttempted: Bool = true,
        primaryCacheHit: Bool = false,
        primaryCooldownSkipped: Bool = false)
    {
        self.primaryIP = primaryIP
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.countryCode = countryCode
        self.country = country
        self.region = region
        self.city = city
        self.asnNumber = asnNumber
        self.asnOrg = asnOrg
        self.fraudScore = fraudScore
        self.purityTier = purityTier
        self.ipType = ipType
        self.ipOrigin = ipOrigin
        self.riskFlags = riskFlags
        self.source = source
        self.fallbackReason = fallbackReason
        self.cacheLookup = cacheLookup
        self.secondaryFailure = secondaryFailure
        self.scoreSource = scoreSource
        self.alternateEgressIP = alternateEgressIP
        self.scoreAddressFamily = scoreAddressFamily ?? (fraudScore != nil ? EgressIPAddressFamily.from(ip: primaryIP) : nil)
        self.originSource = originSource
        self.riskFlagCoverage = riskFlagCoverage
        self.primaryHTTPStatus = primaryHTTPStatus
        self.primaryRequestAttempted = primaryRequestAttempted
        self.primaryCacheHit = primaryCacheHit
        self.primaryCooldownSkipped = primaryCooldownSkipped
    }

    var checkedRiskFlags: Bool {
        self.riskFlagCoverage != .unchecked
    }

    /// Unified final risk verdict combining numeric score and explicit risk flags (Tor/Abuser/VPN/Proxy).
    var effectiveRiskLevel: EgressIPRiskLevel {
        EgressIPIntelligence.unifiedRiskLevel(score: self.fraudScore, flags: self.riskFlags)
    }

    var isLowRisk: Bool {
        self.effectiveRiskLevel == .clean
    }

    var isElevatedOrHighRisk: Bool {
        self.effectiveRiskLevel == .moderate || self.effectiveRiskLevel == .high
    }

    var actualScoreSource: NodeIPQualitySource? {
        self.fraudScore == nil ? nil : self.scoreSource ?? self.source
    }

    var actualScoreFamily: EgressIPAddressFamily? {
        self.fraudScore == nil ? nil : self.scoreAddressFamily ?? EgressIPAddressFamily.from(ip: self.primaryIP)
    }

    var isDegraded: Bool {
        self.source != .ipPure || self.fallbackReason != nil
    }

    var significantRiskFlags: [EgressIPRiskFlag] {
        self.riskFlags.filter { $0 != .datacenter }
    }

    var ipv4Prefix24: String? {
        (self.ipv4 ?? (BatchIPQualityProbe.validIPv4(self.primaryIP) ? self.primaryIP : nil))
            .flatMap(IPCIDRMatcher.ipv4Prefix24)
    }

    var ipv6Prefix64: String? {
        (self.ipv6 ?? (BatchIPQualityProbe.validIPv6(self.primaryIP) ? self.primaryIP : nil))
            .flatMap { IPCIDRMatcher.ipv6Prefix($0, bits: 64) }
    }

    var isNative: Bool {
        if case .native = self.ipOrigin { return true }
        return false
    }

    var locationSummary: String? {
        let parts = [self.countryCode, self.city?.trimmedNonEmpty ?? self.region?.trimmedNonEmpty]
            .compactMap { $0?.trimmedNonEmpty }
        guard !parts.isEmpty else { return self.country?.trimmedNonEmpty }
        return parts.joined(separator: " · ")
    }

    func withDualStack(ipv4: String?, ipv6: String?) -> Self {
        var report = self
        report.ipv4 = ipv4
        report.ipv6 = ipv6
        return report
    }

    func withAlternateEgressIP(_ alternateIP: String?) -> Self {
        var report = self
        report.alternateEgressIP = alternateIP
        return report
    }

    func withEnrichedIPType(_ type: EgressIPType) -> Self {
        guard self.ipType == .unknown, type != .unknown else { return self }
        var report = self
        report.ipType = type
        if type == .hosting, !report.riskFlags.contains(.datacenter) {
            report.riskFlags.append(.datacenter)
        }
        return report
    }

    func merged(withFallback fallback: Self) -> Self {
        var combinedFlags = self.riskFlags
        for flag in fallback.riskFlags where !combinedFlags.contains(flag) {
            combinedFlags.append(flag)
        }
        let usePrimaryScore = self.fraudScore != nil
        let mergedCoverage: EgressRiskFlagCoverage = if self.riskFlagCoverage == .complete || fallback.riskFlagCoverage == .complete {
            .complete
        } else if self.riskFlagCoverage == .partial || fallback.riskFlagCoverage == .partial {
            .partial
        } else {
            .unchecked
        }
        return Self(
            primaryIP: self.primaryIP,
            ipv4: self.ipv4 ?? fallback.ipv4,
            ipv6: self.ipv6 ?? fallback.ipv6,
            countryCode: self.countryCode ?? fallback.countryCode,
            country: self.country ?? fallback.country,
            region: self.region ?? fallback.region,
            city: self.city ?? fallback.city,
            asnNumber: self.asnNumber ?? fallback.asnNumber,
            asnOrg: self.asnOrg ?? fallback.asnOrg,
            fraudScore: self.fraudScore ?? fallback.fraudScore,
            purityTier: usePrimaryScore ? self.purityTier : fallback.purityTier,
            ipType: self.ipType != .unknown ? self.ipType : fallback.ipType,
            ipOrigin: self.ipOrigin != .unknown ? self.ipOrigin : fallback.ipOrigin,
            riskFlags: combinedFlags,
            source: self.source,
            fallbackReason: nil,
            scoreSource: self.actualScoreSource ?? fallback.actualScoreSource,
            scoreAddressFamily: usePrimaryScore ? self.actualScoreFamily : fallback.actualScoreFamily,
            originSource: self.ipOrigin != .unknown ? self.originSource : fallback.originSource,
            riskFlagCoverage: mergedCoverage,
            primaryHTTPStatus: self.primaryHTTPStatus ?? fallback.primaryHTTPStatus,
            primaryRequestAttempted: self.primaryRequestAttempted,
            primaryCacheHit: self.primaryCacheHit || fallback.primaryCacheHit,
            primaryCooldownSkipped: self.primaryCooldownSkipped)
    }

    func withCacheLookup(_ lookup: NodeIPQualityCacheLookup, primaryFailure: NodeIPQualityFailure?,
                         secondaryFailure: NodeIPQualityFailure? = nil) -> Self {
        var report = self
        report.fallbackReason = primaryFailure
        report.cacheLookup = lookup
        report.secondaryFailure = secondaryFailure
        report.primaryCacheHit = true
        return report
    }

    func withPrimaryObservation(
        failure: NodeIPQualityFailure?,
        httpStatus: Int?,
        attempted: Bool,
        cooldownSkipped: Bool,
        cacheHit: Bool) -> Self
    {
        var report = self
        report.fallbackReason = failure
        report.primaryHTTPStatus = httpStatus
        report.primaryRequestAttempted = attempted
        report.primaryCooldownSkipped = cooldownSkipped
        report.primaryCacheHit = cacheHit
        return report
    }

    func withoutTransientFallbackContext() -> Self {
        let ip = BatchIPQualityProbe.canonicalIP(self.primaryIP) ?? self.primaryIP
        return Self(
            primaryIP: ip,
            ipv4: BatchIPQualityProbe.validIPv4(ip) ? ip : nil,
            ipv6: BatchIPQualityProbe.validIPv6(ip) ? ip : nil,
            countryCode: self.countryCode,
            country: self.country,
            region: self.region,
            city: self.city,
            asnNumber: self.asnNumber,
            asnOrg: self.asnOrg,
            fraudScore: self.fraudScore,
            purityTier: self.purityTier,
            ipType: self.ipType,
            ipOrigin: self.ipOrigin,
            riskFlags: self.riskFlags,
            source: self.source,
            fallbackReason: nil,
            scoreSource: self.scoreSource,
            scoreAddressFamily: self.scoreAddressFamily,
            originSource: self.originSource,
            riskFlagCoverage: self.riskFlagCoverage,
            primaryHTTPStatus: nil,
            primaryRequestAttempted: true,
            primaryCacheHit: false,
            primaryCooldownSkipped: false)
    }
}

enum BatchIPQualityOutcome: Equatable, Sendable {
    case succeeded(NodeIPQualityReport)
    case failed(reason: NodeIPQualityFailure, detectedIP: String? = nil, ipv6: String? = nil)
}

enum BatchIPQualityStatus: Equatable, Sendable {
    case pending
    case checking
    case completed(report: NodeIPQualityReport, elapsedMs: Int)
    case failed(reason: NodeIPQualityFailure, detectedIP: String? = nil, ipv6: String? = nil, elapsedMs: Int)

    var isFinished: Bool {
        switch self {
        case .completed, .failed: true
        case .pending, .checking: false
        }
    }

    var isSucceeded: Bool {
        if case .completed = self { return true }
        return false
    }

    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }

    var report: NodeIPQualityReport? {
        if case let .completed(report, _) = self { return report }
        return nil
    }

    var failureReason: NodeIPQualityFailure? {
        if case let .failed(reason, _, _, _) = self { return reason }
        return nil
    }

    var elapsedMs: Int? {
        switch self {
        case let .completed(_, ms), let .failed(_, _, _, ms): ms
        case .pending, .checking: nil
        }
    }

    var sortTier: Int {
        switch self {
        case let .completed(report, _):
            return report.fraudScore != nil ? 0 : 1
        case .checking:
            return 2
        case .failed:
            return 3
        case .pending:
            return 4
        }
    }
}

struct BatchIPQualityNodeItem: Identifiable, Equatable, Sendable {
    let id: String
    let nodeName: String
    let orderIndex: Int
    var status: BatchIPQualityStatus

    init(nodeName: String, orderIndex: Int, status: BatchIPQualityStatus = .pending) {
        self.id = nodeName
        self.nodeName = nodeName
        self.orderIndex = orderIndex
        self.status = status
    }
}

enum BatchIPQualityFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case lowRisk
    case allUnlocked
    case residential
    case native
    case elevatedRisk
    case targetUnlocked
    case hasIPv6
    case failed

    var id: Self { self }

    func matches(
        _ status: BatchIPQualityStatus,
        targetCheck: NodeTargetCheckRecord? = nil) -> Bool
    {
        switch self {
        case .all:
            return true
        case .lowRisk:
            return status.report?.isLowRisk == true
        case .allUnlocked:
            return targetCheck?.isUnlocked == true
        case .residential:
            return status.report?.ipType == .residential
        case .native:
            return status.report?.isNative == true
        case .elevatedRisk:
            return status.report?.isElevatedOrHighRisk == true
        case .targetUnlocked:
            return targetCheck?.isUnlocked == true
        case .hasIPv6:
            switch status {
            case let .completed(report, _):
                return report.ipv6 != nil
            case let .failed(_, _, ipv6, _):
                return ipv6 != nil
            case .pending, .checking:
                return false
            }
        case .failed:
            return status.isFailure
        }
    }

    func matches(
        _ status: BatchIPQualityStatus,
        targetChecks: [BatchAIUnlockTarget: NodeTargetCheckRecord]) -> Bool
    {
        if self == .allUnlocked {
            guard status.isSucceeded else { return false }
            return BatchAIUnlockTarget.allCases.allSatisfy { targetChecks[$0]?.isUnlocked == true }
        }
        return self.matches(status, targetCheck: nil)
    }
}

enum BatchIPQualitySortOption: String, CaseIterable, Identifiable, Sendable {
    case riskScore
    case latency
    case unlockedCount
    case aiRecommended

    var id: Self { self }
}

struct BatchIPQualityExitDistribution: Equatable, Sendable {
    let validNodeCount: Int
    let uniqueExitCount: Int
    let uniqueIPv4Count: Int
    let uniqueIPv6Count: Int
    let sharedIPNodeCount: Int
    let sharedIPGroupCount: Int
    let ipv4Slash24Counts: [String: Int]
    let ipv6Slash64Counts: [String: Int]
    let asnUniqueIPCounts: [String: Int]
    let splitEgressNodeCount: Int
    let primarySuccessCount: Int
    let degradedCount: Int
    let rateLimitedCount: Int
    let failedCount: Int

    var sharedSlash24ClusterCount: Int {
        self.ipv4Slash24Counts.values.filter { $0 > 1 }.count
    }

    var sharedSlash64ClusterCount: Int {
        self.ipv6Slash64Counts.values.filter { $0 > 1 }.count
    }

    var sharedASNClusterCount: Int {
        self.asnUniqueIPCounts.values.filter { $0 > 1 }.count
    }

    var uniqueASNCount: Int {
        self.asnUniqueIPCounts.count
    }

    static func summarize(from items: [BatchIPQualityNodeItem]) -> Self {
        var validNodes = 0
        var primaryIPCounts: [String: Int] = [:]
        var uniqueIPv4s = Set<String>()
        var uniqueIPv6s = Set<String>()
        var ipv4BySlash24: [String: Set<String>] = [:]
        var ipv6BySlash64: [String: Set<String>] = [:]
        var ipsByASN: [String: Set<String>] = [:]
        var splitCount = 0
        var primarySuccess = 0
        var degraded = 0
        var rateLimited = 0
        var failed = 0

        for item in items {
            switch item.status {
            case let .completed(report, _):
                validNodes += 1
                let canonicalPrimary = BatchIPQualityProbe.canonicalIP(report.primaryIP) ?? report.primaryIP
                primaryIPCounts[canonicalPrimary, default: 0] += 1
                if let v4 = report.ipv4.flatMap(BatchIPQualityProbe.canonicalIP) ?? (BatchIPQualityProbe.validIPv4(canonicalPrimary) ? canonicalPrimary : nil) {
                    uniqueIPv4s.insert(v4)
                    if let prefix = IPCIDRMatcher.ipv4Prefix24(v4) {
                        ipv4BySlash24[prefix, default: []].insert(v4)
                    }
                }
                if let v6 = report.ipv6.flatMap(BatchIPQualityProbe.canonicalIP) ?? (BatchIPQualityProbe.validIPv6(canonicalPrimary) ? canonicalPrimary : nil) {
                    uniqueIPv6s.insert(v6)
                    if let prefix = IPCIDRMatcher.ipv6Prefix(v6, bits: 64) {
                        ipv6BySlash64[prefix, default: []].insert(v6)
                    }
                }
                if let asn = report.asnNumber?.trimmedNonEmpty {
                    ipsByASN[asn, default: []].insert(canonicalPrimary)
                }
                if report.alternateEgressIP != nil {
                    splitCount += 1
                }
                if report.isDegraded {
                    degraded += 1
                    if report.fallbackReason == .rateLimited || report.secondaryFailure == .rateLimited {
                        rateLimited += 1
                    }
                } else {
                    primarySuccess += 1
                }
            case let .failed(reason, _, _, _):
                failed += 1
                if reason == .rateLimited {
                    rateLimited += 1
                }
            case .pending, .checking:
                break
            }
        }

        let sharedGroups = primaryIPCounts.values.filter { $0 > 1 }
        return Self(
            validNodeCount: validNodes,
            uniqueExitCount: primaryIPCounts.count,
            uniqueIPv4Count: uniqueIPv4s.count,
            uniqueIPv6Count: uniqueIPv6s.count,
            sharedIPNodeCount: sharedGroups.reduce(0, +),
            sharedIPGroupCount: sharedGroups.count,
            ipv4Slash24Counts: ipv4BySlash24.mapValues(\.count),
            ipv6Slash64Counts: ipv6BySlash64.mapValues(\.count),
            asnUniqueIPCounts: ipsByASN.mapValues(\.count),
            splitEgressNodeCount: splitCount,
            primarySuccessCount: primarySuccess,
            degradedCount: degraded,
            rateLimitedCount: rateLimited,
            failedCount: failed)
    }
}

enum BatchIPQualityCandidateBuilder {
    static func sortedItems(_ items: [BatchIPQualityNodeItem]) -> [BatchIPQualityNodeItem] {
        self.sortedItems(items, sortBy: .riskScore)
    }

    /// All comparators derive total strict weak ordering keys so Swift's sort never encounters cycles.
    static func sortedItems(
        _ items: [BatchIPQualityNodeItem],
        sortBy: BatchIPQualitySortOption,
        latencies: [String: Int] = [:],
        targetChecks: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]] = [:],
        preferredTarget: BatchAIUnlockTarget? = nil,
        aiRanking: [String: Int] = [:]) -> [BatchIPQualityNodeItem]
    {
        switch sortBy {
        case .aiRecommended:
            guard !aiRanking.isEmpty else {
                return self.sortedItems(
                    items,
                    sortBy: .riskScore,
                    latencies: latencies,
                    targetChecks: targetChecks,
                    preferredTarget: preferredTarget,
                    aiRanking: aiRanking)
            }
            return items.sorted { lhs, rhs in
                Self.aiRecommendedSortKey(lhs, aiRanking: aiRanking, latencies: latencies)
                    < Self.aiRecommendedSortKey(rhs, aiRanking: aiRanking, latencies: latencies)
            }

        case .unlockedCount:
            return items.sorted { lhs, rhs in
                let lKey = (
                    -Self.unlockedTargetCount(for: lhs.nodeName, targetChecks: targetChecks),
                    Self.riskSortKey(lhs, latencies: latencies))
                let rKey = (
                    -Self.unlockedTargetCount(for: rhs.nodeName, targetChecks: targetChecks),
                    Self.riskSortKey(rhs, latencies: latencies))
                return lKey < rKey
            }

        case .latency:
            return items.sorted { lhs, rhs in
                let lKey = (
                    Self.latencySortKey(for: lhs.nodeName, in: latencies),
                    lhs.status.sortTier,
                    lhs.orderIndex)
                let rKey = (
                    Self.latencySortKey(for: rhs.nodeName, in: latencies),
                    rhs.status.sortTier,
                    rhs.orderIndex)
                return lKey < rKey
            }

        case .riskScore:
            return items.sorted { lhs, rhs in
                Self.riskSortKey(lhs, latencies: latencies) < Self.riskSortKey(rhs, latencies: latencies)
            }
        }
    }

    /// Orders AI-sorted rows: recommended → candidate → unranked valid nodes (local risk order)
    /// → avoid → failed → pending. Model order is preserved inside recommended/candidate/avoid.
    private struct AIRecommendedSortKey: Comparable {
        let tierBucket: Int
        let aiOrder: Int
        let riskKey: RiskSortKey

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.tierBucket != rhs.tierBucket { return lhs.tierBucket < rhs.tierBucket }
            if lhs.aiOrder != rhs.aiOrder { return lhs.aiOrder < rhs.aiOrder }
            return lhs.riskKey < rhs.riskKey
        }
    }

    private static func aiRecommendedSortKey(
        _ item: BatchIPQualityNodeItem,
        aiRanking: [String: Int],
        latencies: [String: Int]) -> AIRecommendedSortKey
    {
        let riskKey = Self.riskSortKey(item, latencies: latencies)
        switch item.status {
        case .pending, .checking:
            return AIRecommendedSortKey(tierBucket: 4, aiOrder: 0, riskKey: riskKey)
        case .failed:
            return AIRecommendedSortKey(tierBucket: 3, aiOrder: 0, riskKey: riskKey)
        case .completed:
            if let rank = aiRanking[item.nodeName] {
                if rank >= AIAdvisorRankingOrder.avoidOffset {
                    return AIRecommendedSortKey(
                        tierBucket: 2,
                        aiOrder: rank - AIAdvisorRankingOrder.avoidOffset,
                        riskKey: riskKey)
                }
                return AIRecommendedSortKey(tierBucket: 0, aiOrder: rank, riskKey: riskKey)
            }
            // Valid nodes the model did not comment on stay between candidates and avoid entries.
            return AIRecommendedSortKey(tierBucket: 1, aiOrder: 0, riskKey: riskKey)
        }
    }

    private struct RiskSortKey: Comparable {
        let statusTier: Int
        let effectiveRiskRank: Int
        let scoreSourceRank: Int
        let scoreFamilyRank: Int
        let scoreValue: Int
        let residentialRank: Int
        let nativeRank: Int
        let latencyKey: Int
        let orderIndex: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.statusTier != rhs.statusTier { return lhs.statusTier < rhs.statusTier }
            if lhs.effectiveRiskRank != rhs.effectiveRiskRank { return lhs.effectiveRiskRank < rhs.effectiveRiskRank }
            if lhs.scoreSourceRank != rhs.scoreSourceRank { return lhs.scoreSourceRank < rhs.scoreSourceRank }
            if lhs.scoreFamilyRank != rhs.scoreFamilyRank { return lhs.scoreFamilyRank < rhs.scoreFamilyRank }
            if lhs.scoreValue != rhs.scoreValue { return lhs.scoreValue < rhs.scoreValue }
            if lhs.residentialRank != rhs.residentialRank { return lhs.residentialRank < rhs.residentialRank }
            if lhs.nativeRank != rhs.nativeRank { return lhs.nativeRank < rhs.nativeRank }
            if lhs.latencyKey != rhs.latencyKey { return lhs.latencyKey < rhs.latencyKey }
            return lhs.orderIndex < rhs.orderIndex
        }
    }

    private static func riskSortKey(_ item: BatchIPQualityNodeItem, latencies: [String: Int]) -> RiskSortKey {
        if let report = item.status.report {
            return RiskSortKey(
                statusTier: item.status.sortTier,
                effectiveRiskRank: report.effectiveRiskLevel.sortRank,
                scoreSourceRank: Self.scoreSourceSortRank(report.actualScoreSource),
                scoreFamilyRank: report.actualScoreFamily?.sortOrder ?? 2,
                scoreValue: report.fraudScore ?? Int.max,
                residentialRank: report.ipType == .residential ? 0 : 1,
                nativeRank: report.isNative ? 0 : 1,
                latencyKey: Self.latencySortKey(for: item.nodeName, in: latencies),
                orderIndex: item.orderIndex)
        }
        return RiskSortKey(
            statusTier: item.status.sortTier,
            effectiveRiskRank: 99,
            scoreSourceRank: 99,
            scoreFamilyRank: 99,
            scoreValue: Int.max,
            residentialRank: 1,
            nativeRank: 1,
            latencyKey: Self.latencySortKey(for: item.nodeName, in: latencies),
            orderIndex: item.orderIndex)
    }

    /// Keeps one representative node per unique normalized exit IP while preserving nodes without a resolved IP.
    static func deduplicatedItems(
        _ items: [BatchIPQualityNodeItem],
        latencies: [String: Int] = [:],
        targetChecks: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]] = [:],
        preferredTarget: BatchAIUnlockTarget? = nil,
        pinnedRepresentatives: Set<String> = []) -> [BatchIPQualityNodeItem]
    {
        var bestByIP: [String: BatchIPQualityNodeItem] = [:]
        var ungrouped: [BatchIPQualityNodeItem] = []

        for item in items {
            guard let ip = item.status.report.flatMap({ BatchIPQualityProbe.canonicalIP($0.primaryIP) }) else {
                ungrouped.append(item)
                continue
            }
            if let existing = bestByIP[ip] {
                if self.isBetterRepresentative(
                    item,
                    than: existing,
                    latencies: latencies,
                    targetChecks: targetChecks,
                    preferredTarget: preferredTarget,
                    pinnedRepresentatives: pinnedRepresentatives)
                {
                    bestByIP[ip] = item
                }
            } else {
                bestByIP[ip] = item
            }
        }

        let keptNames = Set(bestByIP.values.map(\.nodeName)).union(ungrouped.map(\.nodeName))
        return items.filter { keptNames.contains($0.nodeName) }
    }

    private static func isBetterRepresentative(
        _ candidate: BatchIPQualityNodeItem,
        than existing: BatchIPQualityNodeItem,
        latencies: [String: Int],
        targetChecks: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]],
        preferredTarget: BatchAIUnlockTarget?,
        pinnedRepresentatives: Set<String>) -> Bool
    {
        let cPinned = pinnedRepresentatives.contains(candidate.nodeName)
        let ePinned = pinnedRepresentatives.contains(existing.nodeName)
        if cPinned != ePinned { return cPinned }

        let cKey = (
            self.targetSortRank(for: candidate.nodeName, targetChecks: targetChecks, preferredTarget: preferredTarget),
            self.latencySortKey(for: candidate.nodeName, in: latencies),
            candidate.status.report?.isDegraded == false ? 0 : 1,
            candidate.orderIndex)
        let eKey = (
            self.targetSortRank(for: existing.nodeName, targetChecks: targetChecks, preferredTarget: preferredTarget),
            self.latencySortKey(for: existing.nodeName, in: latencies),
            existing.status.report?.isDegraded == false ? 0 : 1,
            existing.orderIndex)
        return cKey < eKey
    }

    private static func latencySortKey(for nodeName: String, in latencies: [String: Int]) -> Int {
        guard let value = latencies[nodeName], value > 0 else { return Int.max }
        return value
    }

    private static func scoreSourceSortRank(_ source: NodeIPQualitySource?) -> Int {
        switch source {
        case .ipPure: 0
        case .ipQuery: 1
        case nil: 2
        }
    }

    private static func unlockedTargetCount(
        for nodeName: String,
        targetChecks: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]]) -> Int
    {
        (targetChecks[nodeName] ?? [:]).values.count(where: \.isUnlocked)
    }

    private static func targetSortRank(
        for nodeName: String,
        targetChecks: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]],
        preferredTarget: BatchAIUnlockTarget?) -> Int
    {
        let checks = targetChecks[nodeName] ?? [:]
        guard let record = NodeTargetCheckRecord.resolvedRecord(from: checks, preferredTarget: preferredTarget) else {
            return 2
        }
        return record.sortRank
    }

    static func sharedIPCounts(from items: [BatchIPQualityNodeItem]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for item in items {
            if let ip = item.status.report.flatMap({ BatchIPQualityProbe.canonicalIP($0.primaryIP) }) {
                counts[ip, default: 0] += 1
            }
        }
        return counts
    }

    static func lowRiskNodeNames(from items: [BatchIPQualityNodeItem], latencies: [String: Int] = [:]) -> [String] {
        self.sortedItems(items, sortBy: .riskScore, latencies: latencies)
            .filter { $0.status.report?.isLowRisk == true }
            .map(\.nodeName)
    }

    static func retryNodes(from items: [BatchIPQualityNodeItem], candidates: [String]) -> [String] {
        let retry = Set(items.filter { $0.status.isFailure }.map(\.nodeName))
        return candidates.filter(retry.contains)
    }

    static func degradedNodes(from items: [BatchIPQualityNodeItem], candidates: [String]) -> [String] {
        let degraded = Set(items.filter { $0.status.report?.isDegraded == true }.map(\.nodeName))
        return candidates.filter(degraded.contains)
    }

    static func matchesSearch(
        _ item: BatchIPQualityNodeItem,
        query: String,
        targetChecks: [BatchAIUnlockTarget: NodeTargetCheckRecord] = [:]) -> Bool
    {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if item.nodeName.localizedCaseInsensitiveContains(trimmed) { return true }
        if let report = item.status.report {
            let fields: [String?] = [
                report.primaryIP,
                report.ipv4,
                report.ipv6,
                report.alternateEgressIP,
                report.ipv4Prefix24,
                report.ipv6Prefix64,
                report.countryCode,
                report.country,
                report.region,
                report.city,
                report.asnNumber,
                report.asnOrg,
                report.source.displayName,
                report.actualScoreSource?.displayName,
            ]
            if fields.compactMap({ $0 }).contains(where: { $0.localizedCaseInsensitiveContains(trimmed) }) {
                return true
            }
        } else if case let .failed(_, detectedIP, ipv6, _) = item.status {
            if [detectedIP, ipv6].compactMap({ $0 }).contains(where: { $0.localizedCaseInsensitiveContains(trimmed) }) {
                return true
            }
        }
        for check in targetChecks.values {
            if let observedIP = check.observedIP, observedIP.localizedCaseInsensitiveContains(trimmed) {
                return true
            }
            if check.target.displayName.localizedCaseInsensitiveContains(trimmed) {
                return true
            }
        }
        return false
    }
}

/// A result belongs to both a detection setting and the selected dependency routes of its tested nodes.
struct BatchIPQualityResultScope: Equatable {
    let includeIPv6: Bool
    let selectedRoutes: [String: String]
    let dialerRoutes: [String: String]

    static func capture(includeIPv6: Bool, nodes: [String], groups: [ProxyGroup],
                        dialers: [String: String]) -> Self {
        let byName = Dictionary(groups.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var selectedRoutes: [String: String] = [:]
        var dialerRoutes: [String: String] = [:]
        var pending = nodes
        var seen = Set<String>()
        while let node = pending.popLast() {
            guard seen.insert(node).inserted else { continue }
            if let target = byName[node]?.now, !target.isEmpty {
                selectedRoutes[node] = target
                pending.append(target)
            }
            if let dialer = dialers[node] ?? byName[node]?.dialerProxy, !dialer.isEmpty {
                dialerRoutes[node] = dialer
                pending.append(dialer)
            }
        }
        return Self(includeIPv6: includeIPv6, selectedRoutes: selectedRoutes, dialerRoutes: dialerRoutes)
    }

    func matchesRuntimeSelections(_ actual: [String: ProxyGroup], runtimeDialers: [String: String] = [:]) -> Bool {
        let selectionsMatch = self.selectedRoutes.allSatisfy { actual[$0.key]?.now == $0.value }
        guard selectionsMatch else { return false }
        return self.dialerRoutes.allSatisfy { node, expectedDialer in
            if let observed = actual[node]?.dialerProxy ?? runtimeDialers[node] {
                return observed == expectedDialer
            }
            // If runtime API omits dialerProxy for a node, keep prior check if node still exists.
            return actual[node] != nil || runtimeDialers.isEmpty
        }
    }
}

enum BatchIPQualityAIAutoTrigger {
    static func shouldAutoGenerate(
        aiConfigured: Bool,
        isCancelled: Bool,
        validNodeCount: Int,
        environmentValid: Bool) -> Bool
    {
        aiConfigured && !isCancelled && validNodeCount > 0 && environmentValid
    }
}

enum BatchIPQualityEvent: Equatable, Sendable {
    case startingCore
    case running(workerCount: Int)
    case nodeChecking(nodeName: String)
    case nodeProfileCompleted(nodeName: String, outcome: BatchIPQualityOutcome, elapsedMs: Int)
    case nodeTargetCompleted(nodeName: String, target: BatchAIUnlockTarget, record: NodeTargetCheckRecord)
    case nodeInspectionCompleted(nodeName: String, inspection: NodeDeepInspectionReport)
    case nodeCompleted(nodeName: String, outcome: BatchIPQualityOutcome, elapsedMs: Int)
}

actor BatchIPQualityCache {
    private var reportsByIP: [String: NodeIPQualityReport] = [:]

    func cachedReport(for ip: String) -> NodeIPQualityReport? {
        guard let key = BatchIPQualityProbe.canonicalIP(ip) else { return nil }
        return self.reportsByIP[key]
    }

    func store(_ report: NodeIPQualityReport) {
        guard BatchIPQualityProbe.canonicalIP(report.primaryIP) != nil else { return }
        let normalized = report.withoutTransientFallbackContext()
        if let existing = self.reportsByIP[normalized.primaryIP] {
            if existing.source == .ipPure && normalized.source != .ipPure {
                self.reportsByIP[normalized.primaryIP] = existing.merged(withFallback: normalized)
                return
            }
            if existing.source == normalized.source, existing.ipType != .unknown, normalized.ipType == .unknown {
                self.reportsByIP[normalized.primaryIP] = existing.merged(withFallback: normalized)
                return
            }
        }
        self.reportsByIP[normalized.primaryIP] = normalized
    }
}

/// Coalesces concurrent targeted IP lookups without spreading single-worker proxy failures,
/// supports immediate waiter cancellation and batch-level cancellation, and applies per-source cooldowns.
actor BatchIPQualityFetchCoordinator {
    static let defaultRateLimitCooldownSeconds: TimeInterval = 8
    static let maxRateLimitCooldownSeconds: TimeInterval = 120

    private enum SharedIPQueryOutcome: Sendable {
        case shared(Result<NodeIPQualityReport, NodeIPQualityFailure>)
        case retryIndependently
    }

    private enum SharedIPWhoIsOutcome: Sendable {
        case shared(ProviderEvidenceItem?)
        case retryIndependently
    }

    private enum SharedRIPEstatOutcome: Sendable {
        case shared(RIPEstatOwnershipInfo?)
        case retryIndependently
    }

    private enum SharedPTROutcome: Sendable {
        case shared(String?)
        case retryIndependently
    }

    private var cooldownUntil: [BatchIPQualityRateLimitSource: ContinuousClock.Instant] = [:]
    private var inFlightIPQueryWaiters: [String: [UUID: CheckedContinuation<SharedIPQueryOutcome, Never>]] = [:]
    private var inFlightIPWhoIsWaiters: [String: [UUID: CheckedContinuation<SharedIPWhoIsOutcome, Never>]] = [:]
    private var inFlightRIPEstatWaiters: [String: [UUID: CheckedContinuation<SharedRIPEstatOutcome, Never>]] = [:]
    private var inFlightPTRWaiters: [String: [UUID: CheckedContinuation<SharedPTROutcome, Never>]] = [:]
    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var isCancelledBatch = false
    private var ipQueryEvidenceByIP: [String: NodeIPQualityReport] = [:]
    private var ipWhoIsEvidenceByIP: [String: ProviderEvidenceItem] = [:]
    private var ripeByIP: [String: RIPEstatOwnershipInfo] = [:]
    private var ptrByIP: [String: String] = [:]

    func cachedIPQueryEvidence(for ip: String) -> NodeIPQualityReport? {
        guard let key = BatchIPQualityProbe.canonicalIP(ip) else { return nil }
        return self.ipQueryEvidenceByIP[key]
    }

    func storeIPQueryEvidence(_ report: NodeIPQualityReport) {
        guard let key = BatchIPQualityProbe.canonicalIP(report.primaryIP) else { return }
        self.ipQueryEvidenceByIP[key] = report
    }

    func cachedIPWhoIsEvidence(for ip: String) -> ProviderEvidenceItem? {
        guard let key = BatchIPQualityProbe.canonicalIP(ip) else { return nil }
        return self.ipWhoIsEvidenceByIP[key]
    }

    func storeIPWhoIsEvidence(_ evidence: ProviderEvidenceItem, for ip: String) {
        guard let key = BatchIPQualityProbe.canonicalIP(ip) else { return }
        self.ipWhoIsEvidenceByIP[key] = evidence
    }

    func cachedRIPEstat(for ip: String) -> RIPEstatOwnershipInfo? {
        guard let key = BatchIPQualityProbe.canonicalIP(ip) else { return nil }
        return self.ripeByIP[key]
    }

    func storeRIPEstat(_ info: RIPEstatOwnershipInfo, for ip: String) {
        guard let key = BatchIPQualityProbe.canonicalIP(ip) else { return }
        self.ripeByIP[key] = info
    }

    func cachedPTR(for ip: String) -> String? {
        guard let key = BatchIPQualityProbe.canonicalIP(ip) else { return nil }
        return self.ptrByIP[key]
    }

    func storePTR(_ hostname: String, for ip: String) {
        guard let key = BatchIPQualityProbe.canonicalIP(ip) else { return }
        self.ptrByIP[key] = hostname
    }

    func isCoolingDown(_ source: BatchIPQualityRateLimitSource) -> Bool {
        guard let deadline = self.cooldownUntil[source] else { return false }
        if ContinuousClock.now >= deadline {
            self.cooldownUntil[source] = nil
            return false
        }
        return true
    }

    func recordRateLimit(for source: BatchIPQualityRateLimitSource, retryAfterSeconds: TimeInterval?) {
        let clamped = min(
            Self.maxRateLimitCooldownSeconds,
            max(1.0, retryAfterSeconds ?? Self.defaultRateLimitCooldownSeconds))
        let deadline = ContinuousClock.now + .milliseconds(Int((clamped * 1000).rounded()))
        if let existing = self.cooldownUntil[source], existing >= deadline {
            return
        }
        self.cooldownUntil[source] = deadline
    }

    func cancelAll() {
        self.isCancelledBatch = true
        for task in self.activeTasks.values {
            task.cancel()
        }
        self.activeTasks.removeAll()

        let ipQueryWaiters = self.inFlightIPQueryWaiters
        self.inFlightIPQueryWaiters.removeAll()
        for map in ipQueryWaiters.values {
            for continuation in map.values {
                continuation.resume(returning: .retryIndependently)
            }
        }

        let whoIsWaiters = self.inFlightIPWhoIsWaiters
        self.inFlightIPWhoIsWaiters.removeAll()
        for map in whoIsWaiters.values {
            for continuation in map.values {
                continuation.resume(returning: .retryIndependently)
            }
        }

        let ripeWaiters = self.inFlightRIPEstatWaiters
        self.inFlightRIPEstatWaiters.removeAll()
        for map in ripeWaiters.values {
            for continuation in map.values {
                continuation.resume(returning: .retryIndependently)
            }
        }

        let ptrWaiters = self.inFlightPTRWaiters
        self.inFlightPTRWaiters.removeAll()
        for map in ptrWaiters.values {
            for continuation in map.values {
                continuation.resume(returning: .retryIndependently)
            }
        }
    }

    func coalesceIPQuery(
        for targetIP: String,
        cache: BatchIPQualityCache? = nil,
        operation: @escaping @Sendable () async -> Result<NodeIPQualityReport, NodeIPQualityFailure>) async -> Result<NodeIPQualityReport, NodeIPQualityFailure>
    {
        let key = BatchIPQualityProbe.canonicalIP(targetIP) ?? targetIP

        while !Task.isCancelled && !self.isCancelledBatch {
            if let cache, let cached = await cache.cachedReport(for: key) {
                return .success(cached)
            }

            if self.inFlightIPQueryWaiters[key] != nil {
                let waiterID = UUID()
                let sharedOutcome = await withTaskCancellationHandler {
                    await withCheckedContinuation { (continuation: CheckedContinuation<SharedIPQueryOutcome, Never>) in
                        if self.isCancelledBatch || Task.isCancelled {
                            continuation.resume(returning: .retryIndependently)
                        } else if var waiters = self.inFlightIPQueryWaiters[key] {
                            waiters[waiterID] = continuation
                            self.inFlightIPQueryWaiters[key] = waiters
                        } else {
                            continuation.resume(returning: .retryIndependently)
                        }
                    }
                } onCancel: {
                    Task { await self.cancelIPQueryWaiter(key: key, waiterID: waiterID) }
                }

                if Task.isCancelled || self.isCancelledBatch {
                    return .failure(.timeout)
                }
                switch sharedOutcome {
                case let .shared(result):
                    return result
                case .retryIndependently:
                    // Leader hit a worker-specific failure or cancellation; loop to check cache or become leader.
                    continue
                }
            }

            // Become the leader for this IP.
            self.inFlightIPQueryWaiters[key] = [:]
            let taskID = UUID()
            let leaderTask = Task {
                await operation()
            }
            let handleTask = Task { _ = await leaderTask.value }
            self.activeTasks[taskID] = handleTask

            let result = await withTaskCancellationHandler {
                await leaderTask.value
            } onCancel: {
                leaderTask.cancel()
            }

            self.activeTasks[taskID] = nil

            // Commit successful report to cache BEFORE releasing in-flight waiters to close the cache window.
            let waiterOutcome: SharedIPQueryOutcome
            switch result {
            case let .success(report):
                if let cache {
                    await cache.store(report)
                }
                waiterOutcome = .shared(.success(report))
            case .failure(.rateLimited):
                waiterOutcome = .shared(.failure(.rateLimited))
            case .failure:
                // Never propagate one worker's proxy/network/timeout failure to sibling workers.
                waiterOutcome = .retryIndependently
            }

            let waiters = self.inFlightIPQueryWaiters.removeValue(forKey: key) ?? [:]
            for continuation in waiters.values {
                continuation.resume(returning: waiterOutcome)
            }
            return result
        }

        return .failure(.timeout)
    }

    func coalesceIPWhoIsEvidence(
        for targetIP: String,
        operation: @escaping @Sendable () async -> ProviderEvidenceItem?) async -> ProviderEvidenceItem?
    {
        let key = BatchIPQualityProbe.canonicalIP(targetIP) ?? targetIP

        while !Task.isCancelled && !self.isCancelledBatch {
            if self.inFlightIPWhoIsWaiters[key] != nil {
                let waiterID = UUID()
                let outcome = await withTaskCancellationHandler {
                    await withCheckedContinuation { (continuation: CheckedContinuation<SharedIPWhoIsOutcome, Never>) in
                        if self.isCancelledBatch || Task.isCancelled {
                            continuation.resume(returning: .retryIndependently)
                        } else if var waiters = self.inFlightIPWhoIsWaiters[key] {
                            waiters[waiterID] = continuation
                            self.inFlightIPWhoIsWaiters[key] = waiters
                        } else {
                            continuation.resume(returning: .retryIndependently)
                        }
                    }
                } onCancel: {
                    Task { await self.cancelIPWhoIsWaiter(key: key, waiterID: waiterID) }
                }

                if Task.isCancelled || self.isCancelledBatch {
                    return nil
                }
                switch outcome {
                case let .shared(evidence):
                    return evidence
                case .retryIndependently:
                    if self.isCoolingDown(.ipWhoIs) { return nil }
                    continue
                }
            }

            if self.isCoolingDown(.ipWhoIs) { return nil }
            self.inFlightIPWhoIsWaiters[key] = [:]
            let taskID = UUID()
            let leaderTask = Task {
                await operation()
            }
            let handleTask = Task { _ = await leaderTask.value }
            self.activeTasks[taskID] = handleTask

            let result = await withTaskCancellationHandler {
                await leaderTask.value
            } onCancel: {
                leaderTask.cancel()
            }

            self.activeTasks[taskID] = nil
            let waiterOutcome: SharedIPWhoIsOutcome = result.map(SharedIPWhoIsOutcome.shared) ?? .retryIndependently
            let waiters = self.inFlightIPWhoIsWaiters.removeValue(forKey: key) ?? [:]
            for continuation in waiters.values {
                continuation.resume(returning: waiterOutcome)
            }
            return result
        }

        return nil
    }

    func coalesceRIPEstat(
        for targetIP: String,
        operation: @escaping @Sendable () async -> RIPEstatOwnershipInfo?) async -> RIPEstatOwnershipInfo?
    {
        let key = BatchIPQualityProbe.canonicalIP(targetIP) ?? targetIP

        while !Task.isCancelled && !self.isCancelledBatch {
            if self.inFlightRIPEstatWaiters[key] != nil {
                let waiterID = UUID()
                let outcome = await withTaskCancellationHandler {
                    await withCheckedContinuation { (continuation: CheckedContinuation<SharedRIPEstatOutcome, Never>) in
                        if self.isCancelledBatch || Task.isCancelled {
                            continuation.resume(returning: .retryIndependently)
                        } else if var waiters = self.inFlightRIPEstatWaiters[key] {
                            waiters[waiterID] = continuation
                            self.inFlightRIPEstatWaiters[key] = waiters
                        } else {
                            continuation.resume(returning: .retryIndependently)
                        }
                    }
                } onCancel: {
                    Task { await self.cancelRIPEstatWaiter(key: key, waiterID: waiterID) }
                }

                if Task.isCancelled || self.isCancelledBatch {
                    return nil
                }
                switch outcome {
                case let .shared(info):
                    return info
                case .retryIndependently:
                    if self.isCoolingDown(.ripeStat) { return nil }
                    continue
                }
            }

            if self.isCoolingDown(.ripeStat) { return nil }
            self.inFlightRIPEstatWaiters[key] = [:]
            let taskID = UUID()
            let leaderTask = Task {
                await operation()
            }
            let handleTask = Task { _ = await leaderTask.value }
            self.activeTasks[taskID] = handleTask

            let result = await withTaskCancellationHandler {
                await leaderTask.value
            } onCancel: {
                leaderTask.cancel()
            }

            self.activeTasks[taskID] = nil
            let waiterOutcome: SharedRIPEstatOutcome = result.map(SharedRIPEstatOutcome.shared) ?? .retryIndependently
            let waiters = self.inFlightRIPEstatWaiters.removeValue(forKey: key) ?? [:]
            for continuation in waiters.values {
                continuation.resume(returning: waiterOutcome)
            }
            return result
        }

        return nil
    }

    func coalescePTR(
        for targetIP: String,
        operation: @escaping @Sendable () async -> String?) async -> String?
    {
        let key = BatchIPQualityProbe.canonicalIP(targetIP) ?? targetIP

        while !Task.isCancelled && !self.isCancelledBatch {
            if self.inFlightPTRWaiters[key] != nil {
                let waiterID = UUID()
                let outcome = await withTaskCancellationHandler {
                    await withCheckedContinuation { (continuation: CheckedContinuation<SharedPTROutcome, Never>) in
                        if self.isCancelledBatch || Task.isCancelled {
                            continuation.resume(returning: .retryIndependently)
                        } else if var waiters = self.inFlightPTRWaiters[key] {
                            waiters[waiterID] = continuation
                            self.inFlightPTRWaiters[key] = waiters
                        } else {
                            continuation.resume(returning: .retryIndependently)
                        }
                    }
                } onCancel: {
                    Task { await self.cancelPTRWaiter(key: key, waiterID: waiterID) }
                }

                if Task.isCancelled || self.isCancelledBatch {
                    return nil
                }
                switch outcome {
                case let .shared(hostname):
                    return hostname
                case .retryIndependently:
                    if self.isCoolingDown(.dnsGoogle) { return nil }
                    continue
                }
            }

            if self.isCoolingDown(.dnsGoogle) { return nil }
            self.inFlightPTRWaiters[key] = [:]
            let taskID = UUID()
            let leaderTask = Task {
                await operation()
            }
            let handleTask = Task { _ = await leaderTask.value }
            self.activeTasks[taskID] = handleTask

            let result = await withTaskCancellationHandler {
                await leaderTask.value
            } onCancel: {
                leaderTask.cancel()
            }

            self.activeTasks[taskID] = nil
            let waiterOutcome: SharedPTROutcome = result.map(SharedPTROutcome.shared) ?? .retryIndependently
            let waiters = self.inFlightPTRWaiters.removeValue(forKey: key) ?? [:]
            for continuation in waiters.values {
                continuation.resume(returning: waiterOutcome)
            }
            return result
        }

        return nil
    }

    private func cancelIPQueryWaiter(key: String, waiterID: UUID) {
        guard var waiters = self.inFlightIPQueryWaiters[key],
              let continuation = waiters.removeValue(forKey: waiterID)
        else { return }
        self.inFlightIPQueryWaiters[key] = waiters
        continuation.resume(returning: .retryIndependently)
    }

    private func cancelIPWhoIsWaiter(key: String, waiterID: UUID) {
        guard var waiters = self.inFlightIPWhoIsWaiters[key],
              let continuation = waiters.removeValue(forKey: waiterID)
        else { return }
        self.inFlightIPWhoIsWaiters[key] = waiters
        continuation.resume(returning: .retryIndependently)
    }

    private func cancelRIPEstatWaiter(key: String, waiterID: UUID) {
        guard var waiters = self.inFlightRIPEstatWaiters[key],
              let continuation = waiters.removeValue(forKey: waiterID)
        else { return }
        self.inFlightRIPEstatWaiters[key] = waiters
        continuation.resume(returning: .retryIndependently)
    }

    private func cancelPTRWaiter(key: String, waiterID: UUID) {
        guard var waiters = self.inFlightPTRWaiters[key],
              let continuation = waiters.removeValue(forKey: waiterID)
        else { return }
        self.inFlightPTRWaiters[key] = waiters
        continuation.resume(returning: .retryIndependently)
    }
}

/// Runs concurrent per-node IP quality checks (IPPure primary + IPQuery fallback + optional IPv6 egress) in an isolated temporary mihomo core.
struct BatchIPQualityProbe: Sendable {
    static let defaultConcurrency = 4
    static let maxConcurrency = IsolatedBatchProbeRunner.maxConcurrency
    static let primaryTimeoutSeconds = 10
    static let ipEchoTimeoutSeconds = 6

    static let ipPureURL = NetworkDiagnosticsProbe.ipPureURL
    static let ipQuerySelfURL = "https://api.ipquery.io/?format=json"
    static let ipWhoIsBaseURL = "https://ipwho.is/"
    static let ipv4EchoURL = NetworkDiagnosticsProbe.ipv4FallbackURL
    static let ipv6EchoURL = NetworkDiagnosticsProbe.ipv6URL

    static func ipQueryURL(for ip: String) -> String {
        "\(NetworkDiagnosticsProbe.ipQueryBaseURL)\(ip)?format=json"
    }

    static func ipWhoIsURL(for ip: String) -> String {
        "\(self.ipWhoIsBaseURL)\(ip)"
    }

    let binary: String
    let home: URL
    let startupTimeout: Duration
    let inactivityTimeout: Duration

    init(binary: String, home: URL, startupTimeout: Duration = .seconds(25), inactivityTimeout: Duration = .seconds(90)) {
        self.binary = binary
        self.home = home
        self.startupTimeout = startupTimeout
        self.inactivityTimeout = inactivityTimeout
    }

    static func defaultFetch(proxy: URL, target: String, maxTime: Int) async throws -> GeminiPage {
        try await GeminiRegionProbe.fetchJSON(proxy: proxy, target: target, maxTime: maxTime)
    }

    func run(
        configData: Data,
        nodes: [String],
        selectedNodes: [String: String] = [:],
        providerName: String? = nil,
        includeIPv6: Bool = true,
        concurrency: Int = defaultConcurrency,
        stabilitySampleCount: Int = NodeDeepInspectionProbe.stabilitySampleCount,
        stabilityIntervalMilliseconds: Int = NodeDeepInspectionProbe.stabilityIntervalMilliseconds,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage = defaultFetch,
        pageFetch: @escaping @Sendable (URL, String) async throws -> GeminiPage = GeminiRegionProbe.fetchPage,
        onEvent: @escaping @Sendable (BatchIPQualityEvent) async -> Void) async throws
    {
        let runner = IsolatedBatchProbeRunner(
            binary: self.binary,
            home: self.home,
            startupTimeout: self.startupTimeout,
            inactivityTimeout: self.inactivityTimeout,
            tempDirectoryPrefix: "miholens-batch-ipquality-")
        let cache = BatchIPQualityCache()
        let coordinator = BatchIPQualityFetchCoordinator()

        try await withTaskCancellationHandler {
            defer { Task { await coordinator.cancelAll() } }
            try await runner.run(
                configData: configData,
                nodes: nodes,
                selectedNodes: selectedNodes,
                providerName: providerName,
                concurrency: concurrency,
                forceIPv6: includeIPv6,
                probeNode: { nodeName, proxyURL in
                    try await Self.checkNodeMerged(
                        nodeName: nodeName,
                        proxy: proxyURL,
                        includeIPv6: includeIPv6,
                        cache: cache,
                        coordinator: coordinator,
                        stabilitySampleCount: stabilitySampleCount,
                        stabilityIntervalMilliseconds: stabilityIntervalMilliseconds,
                        profileFetch: fetch,
                        pageFetch: pageFetch) { event in
                            await onEvent(event)
                        }
                },
                onSwitchError: { _, error in
                    .failed(reason: (error as? BatchAIUnlockError) == .routeSelectionMismatch
                        ? .routeSelectionMismatch : .unreachable, ipv6: nil)
                },
                onLifecycle: { event in
                    switch event {
                    case .startingCore:
                        await onEvent(.startingCore)
                    case let .running(workerCount):
                        await onEvent(.running(workerCount: workerCount))
                    case let .nodeChecking(nodeName):
                        await onEvent(.nodeChecking(nodeName: nodeName))
                    }
                },
                onNodeCompleted: { nodeName, outcome, elapsedMs in
                    await onEvent(.nodeCompleted(nodeName: nodeName, outcome: outcome, elapsedMs: elapsedMs))
                })
        } onCancel: {
            Task { await coordinator.cancelAll() }
        }
    }

    /// Runs the exit profile, all four unlock targets and ownership verification for one node in a single worker.
    /// Exit profile and ownership queries use the JSON channel (`profileFetch`, 256 KiB limit); unlock targets use
    /// the HTML page channel (`pageFetch`, 8 MiB limit) so full HTML pages are accepted.
    static func checkNodeMerged(
        nodeName: String,
        proxy: URL,
        includeIPv6: Bool,
        cache: BatchIPQualityCache,
        coordinator: BatchIPQualityFetchCoordinator,
        stabilitySampleCount: Int = NodeDeepInspectionProbe.stabilitySampleCount,
        stabilityIntervalMilliseconds: Int = NodeDeepInspectionProbe.stabilityIntervalMilliseconds,
        profileFetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage = defaultFetch,
        pageFetch: @escaping @Sendable (URL, String) async throws -> GeminiPage = GeminiRegionProbe.fetchPage,
        onEvent: @escaping @Sendable (BatchIPQualityEvent) async -> Void) async throws -> BatchIPQualityOutcome
    {
        let googleTask = Task {
            await GeminiRegionProbe.checkGoogleLocation(proxy: proxy, fetch: pageFetch)
        }
        defer { googleTask.cancel() }
        let outcome: BatchIPQualityOutcome = try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                // Google is fetched once per node and shared between Gemini + Google and Google Geo.
                group.addTask {
                    let started = ContinuousClock.now
                    let google = await googleTask.value
                    try Task.checkCancellation()
                    await Self.emitTargetEvent(
                        nodeName: nodeName,
                        target: .googleLocation,
                        outcome: BatchAIUnlockDetailedOutcome(result: google, googleLocation: nil, observedIP: nil),
                        started: started,
                        onEvent: onEvent)
                }
                group.addTask {
                    let started = ContinuousClock.now
                    async let gemini = GeminiRegionProbe.check(proxy: proxy, fetch: pageFetch)
                    let google = await googleTask.value
                    let outcome = await BatchAIUnlockDetailedOutcome(result: gemini, googleLocation: google, observedIP: nil)
                    try Task.checkCancellation()
                    await Self.emitTargetEvent(
                        nodeName: nodeName,
                        target: .geminiAndGoogle,
                        outcome: outcome,
                        started: started,
                        onEvent: onEvent)
                }
                group.addTask {
                    let started = ContinuousClock.now
                    let outcome = await GeminiRegionProbe.checkChatGPTWithObservation(proxy: proxy, fetch: pageFetch)
                    try Task.checkCancellation()
                    await Self.emitTargetEvent(
                        nodeName: nodeName,
                        target: .chatGPT,
                        outcome: BatchAIUnlockDetailedOutcome(
                            result: outcome.result,
                            googleLocation: nil,
                            observedIP: outcome.observedIP),
                        started: started,
                        onEvent: onEvent)
                }
                group.addTask {
                    let started = ContinuousClock.now
                    let outcome = await NetworkDiagnosticsProbe.checkClaudeWithObservation(proxy: proxy, fetch: pageFetch)
                    try Task.checkCancellation()
                    await Self.emitTargetEvent(
                        nodeName: nodeName,
                        target: .claude,
                        outcome: BatchAIUnlockDetailedOutcome(
                            result: outcome.result,
                            googleLocation: nil,
                            observedIP: outcome.observedIP),
                        started: started,
                        onEvent: onEvent)
                }

                let profileStarted = ContinuousClock.now
                let profileOutcome = await Self.checkNode(
                    proxy: proxy,
                    includeIPv6: includeIPv6,
                    cache: cache,
                    coordinator: coordinator,
                    fetch: profileFetch)
                let profileElapsed = Self.elapsedMilliseconds(since: profileStarted)
                try Task.checkCancellation()
                await onEvent(.nodeProfileCompleted(
                    nodeName: nodeName,
                    outcome: profileOutcome,
                    elapsedMs: profileElapsed))

                if case let .succeeded(report) = profileOutcome {
                    // Ownership verification and 3-sample exit stability run concurrently inside this worker.
                    // Stability reuses profile/ownership metadata and does not issue IPQuery lookups.
                    async let ownershipInspection = NodeDeepInspectionProbe.inspectOwnership(
                        nodeName: nodeName,
                        profile: report,
                        proxy: proxy,
                        coordinator: coordinator,
                        fetch: profileFetch)
                    async let stabilityOutcome = NodeDeepInspectionProbe.sampleStabilityOverProxy(
                        proxy: proxy,
                        includeIPv6: includeIPv6,
                        samples: stabilitySampleCount,
                        intervalMilliseconds: stabilityIntervalMilliseconds,
                        knownMetadata: NodeDeepInspectionProbe.stabilityMetadata(from: report),
                        fetchIPQueryMetadata: false,
                        failOnProxyError: false,
                        fetch: profileFetch)
                    let ownership = await ownershipInspection
                    let stabilityResult = await stabilityOutcome
                    try Task.checkCancellation()
                    let stability: ExitStabilityReport
                    switch stabilityResult {
                    case let .success(report):
                        stability = report
                    case let .failure(error):
                        if error is CancellationError || Task.isCancelled { throw CancellationError() }
                        // Failed sampling is recorded as insufficient evidence, never fails the node profile.
                        stability = ExitStabilityReport.insufficient(sampleCount: stabilitySampleCount)
                    }
                    var inspection = ownership ?? Self.fallbackInspection(
                        nodeName: nodeName,
                        profile: report,
                        stability: nil)
                    inspection.stability = NodeDeepInspectionProbe.enrichStability(stability, using: inspection)
                    await onEvent(.nodeInspectionCompleted(nodeName: nodeName, inspection: inspection))
                }

                try Task.checkCancellation()
                try await group.waitForAll()
                return profileOutcome
            }
        } onCancel: {
            googleTask.cancel()
        }
        return outcome
    }

    private static func emitTargetEvent(
        nodeName: String,
        target: BatchAIUnlockTarget,
        outcome: BatchAIUnlockDetailedOutcome,
        started: ContinuousClock.Instant,
        onEvent: @escaping @Sendable (BatchIPQualityEvent) async -> Void) async
    {
        let record = NodeTargetCheckRecord(
            target: target,
            result: outcome.result,
            googleLocation: outcome.googleLocation,
            observedIP: outcome.observedIP,
            checkedAt: Date(),
            elapsedMs: Self.elapsedMilliseconds(since: started))
        await onEvent(.nodeTargetCompleted(nodeName: nodeName, target: target, record: record))
    }

    private static func fallbackInspection(
        nodeName: String,
        profile: NodeIPQualityReport,
        stability: ExitStabilityReport?) -> NodeDeepInspectionReport
    {
        let canonical = BatchIPQualityProbe.canonicalIP(profile.primaryIP) ?? profile.primaryIP
        let ipv4 = profile.ipv4.flatMap(BatchIPQualityProbe.canonicalIP)
            ?? (BatchIPQualityProbe.validIPv4(canonical) ? canonical : nil)
        let ipv6 = profile.ipv6.flatMap(BatchIPQualityProbe.canonicalIP)
            ?? (BatchIPQualityProbe.validIPv6(canonical) ? canonical : nil)
        return NodeDeepInspectionReport(
            nodeName: nodeName,
            inspectedAt: Date(),
            primaryIPv4: ipv4,
            primaryIPv6: ipv6,
            alternateEgressIP: profile.alternateEgressIP,
            providerEvidences: [],
            hasTypeConflict: false,
            hasGeoProviderConflict: false,
            rirBroadcastCountryMismatch: nil,
            ripestat: nil,
            ptrHostname: nil,
            dualStack: nil,
            stability: stability)
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = ContinuousClock.now - start
        return max(1, Int(elapsed.components.seconds * 1000)
            + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
    }

    private struct PrimaryObservation {
        let failure: NodeIPQualityFailure?
        let httpStatus: Int?
        let attempted: Bool
        let cooldownSkipped: Bool
        let cacheHit: Bool
    }

    private struct PrimaryProbeResult {
        let result: Result<NodeIPQualityReport, NodeIPQualityFailure>
        let observation: PrimaryObservation
    }

    static func checkNode(
        proxy: URL,
        includeIPv6: Bool,
        cache: BatchIPQualityCache = BatchIPQualityCache(),
        coordinator: BatchIPQualityFetchCoordinator = BatchIPQualityFetchCoordinator(),
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage = defaultFetch) async -> BatchIPQualityOutcome
    {
        async let ipv4AnchorTask = Self.fetchIPv4Anchor(proxy: proxy, fetch: fetch)
        async let primaryTask = Self.probePrimaryIPPure(proxy: proxy, coordinator: coordinator, fetch: fetch)
        async let ipv6Task: String? = includeIPv6
            ? Self.fetchIPv6Address(proxy: proxy, fetch: fetch)
            : nil

        let primaryOutcome = await primaryTask
        let primaryResult = primaryOutcome.result
        let anchorResult = await ipv4AnchorTask

        if case let .failure(fatal) = primaryResult, fatal.isProxyFatal {
            return .failed(reason: fatal, detectedIP: nil, ipv6: nil)
        }
        if case let .failure(fatal) = anchorResult, fatal.isProxyFatal {
            return .failed(reason: fatal, detectedIP: nil, ipv6: nil)
        }

        let anchorIPv4: String? = if case let .success(ip) = anchorResult { ip } else { nil }

        switch primaryResult {
        case let .success(pureReport):
            await cache.store(pureReport)

            if let anchorIPv4, Self.validIPv4(pureReport.primaryIP), pureReport.primaryIP != anchorIPv4 {
                let splitOutcome = await Self.resolveForTargetIP(
                    anchorIPv4,
                    alternateEgressIP: pureReport.primaryIP,
                    primaryFailure: nil,
                    primaryObservation: primaryOutcome.observation,
                    proxy: proxy,
                    cache: cache,
                    coordinator: coordinator,
                    fetch: fetch)
                let detectedIPv6 = await ipv6Task
                return Self.attachDualStack(to: splitOutcome, anchorIPv4: anchorIPv4, detectedIPv6: detectedIPv6)
            }

            let detectedIPv6 = await ipv6Task
            if Self.validIPv6(pureReport.primaryIP) {
                return .succeeded(pureReport.withDualStack(ipv4: anchorIPv4, ipv6: pureReport.primaryIP))
            }
            return .succeeded(pureReport.withDualStack(ipv4: pureReport.primaryIP, ipv6: detectedIPv6))

        case let .failure(primaryFailure):
            guard !Task.isCancelled else {
                return .failed(reason: primaryFailure, detectedIP: anchorIPv4, ipv6: nil)
            }
            if let anchorIPv4 {
                let targetOutcome = await Self.resolveForTargetIP(
                    anchorIPv4,
                    alternateEgressIP: nil,
                    primaryFailure: primaryFailure,
                    primaryObservation: primaryOutcome.observation,
                    proxy: proxy,
                    cache: cache,
                    coordinator: coordinator,
                    fetch: fetch)
                let detectedIPv6 = await ipv6Task
                return Self.attachDualStack(to: targetOutcome, anchorIPv4: anchorIPv4, detectedIPv6: detectedIPv6)
            }

            let fallbackResult = await Self.probeFallbackIPQuery(
                proxy: proxy,
                targetIP: nil,
                fallbackReason: primaryFailure,
                coordinator: coordinator,
                fetch: fetch)
            switch fallbackResult {
            case let .success(queryReport):
                let resolved = await Self.finalizeIPQueryReport(
                    queryReport,
                    primaryFailure: primaryFailure,
                    primaryObservation: primaryOutcome.observation,
                    alternateEgressIP: nil,
                    proxy: proxy,
                    cache: cache,
                    coordinator: coordinator,
                    fetch: fetch)
                let detectedIPv6 = await ipv6Task
                if Self.validIPv6(resolved.primaryIP) {
                    return .succeeded(resolved.withDualStack(ipv4: nil, ipv6: resolved.primaryIP))
                }
                return .succeeded(resolved.withDualStack(ipv4: resolved.primaryIP, ipv6: detectedIPv6))
            case let .failure(fallbackFailure):
                if fallbackFailure.isProxyFatal {
                    return .failed(reason: fallbackFailure, detectedIP: nil, ipv6: nil)
                }
                let detectedIPv6 = await ipv6Task
                let reason = Self.preferredFailure(primary: primaryFailure, fallback: fallbackFailure)
                return .failed(reason: reason, detectedIP: nil, ipv6: detectedIPv6)
            }
        }
    }

    private static func attachDualStack(
        to outcome: BatchIPQualityOutcome,
        anchorIPv4: String,
        detectedIPv6: String?) -> BatchIPQualityOutcome
    {
        switch outcome {
        case let .succeeded(report):
            return .succeeded(report.withDualStack(ipv4: anchorIPv4, ipv6: detectedIPv6))
        case let .failed(reason, detectedIP, _):
            return .failed(reason: reason, detectedIP: detectedIP ?? anchorIPv4, ipv6: detectedIPv6)
        }
    }

    private static func resolveForTargetIP(
        _ targetIP: String,
        alternateEgressIP: String?,
        primaryFailure: NodeIPQualityFailure?,
        primaryObservation: PrimaryObservation,
        proxy: URL,
        cache: BatchIPQualityCache,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage) async -> BatchIPQualityOutcome
    {
        if let cached = await cache.cachedReport(for: targetIP) {
            return .succeeded(cached
                .withCacheLookup(.ipv4Echo, primaryFailure: primaryFailure)
                .withAlternateEgressIP(alternateEgressIP)
                .withPrimaryObservation(
                    failure: primaryFailure,
                    httpStatus: primaryObservation.httpStatus,
                    attempted: primaryObservation.attempted,
                    cooldownSkipped: primaryObservation.cooldownSkipped,
                    cacheHit: true))
        }

        let queryResult = await coordinator.coalesceIPQuery(for: targetIP, cache: cache) {
            await Self.probeFallbackIPQuery(
                proxy: proxy,
                targetIP: targetIP,
                fallbackReason: nil,
                coordinator: coordinator,
                fetch: fetch)
        }

        switch queryResult {
        case var .success(queryReport):
            queryReport.fallbackReason = primaryFailure
            let resolved = await Self.finalizeIPQueryReport(
                queryReport,
                primaryFailure: primaryFailure,
                primaryObservation: PrimaryObservation(
                    failure: primaryFailure,
                    httpStatus: primaryObservation.httpStatus,
                    attempted: primaryObservation.attempted,
                    cooldownSkipped: primaryObservation.cooldownSkipped,
                    cacheHit: false),
                alternateEgressIP: alternateEgressIP,
                proxy: proxy,
                cache: cache,
                coordinator: coordinator,
                fetch: fetch)
            return .succeeded(resolved)

        case let .failure(fallbackFailure):
            if fallbackFailure.isProxyFatal {
                return .failed(reason: fallbackFailure, detectedIP: targetIP, ipv6: nil)
            }
            if let cached = await cache.cachedReport(for: targetIP) {
                return .succeeded(cached
                    .withCacheLookup(.ipv4Echo, primaryFailure: primaryFailure, secondaryFailure: fallbackFailure)
                    .withAlternateEgressIP(alternateEgressIP)
                    .withPrimaryObservation(
                        failure: primaryFailure,
                        httpStatus: primaryObservation.httpStatus,
                        attempted: primaryObservation.attempted,
                        cooldownSkipped: primaryObservation.cooldownSkipped,
                        cacheHit: true))
            }
            let reason = primaryFailure.map { Self.preferredFailure(primary: $0, fallback: fallbackFailure) } ?? fallbackFailure
            return .failed(reason: reason, detectedIP: targetIP, ipv6: nil)
        }
    }

    private static func finalizeIPQueryReport(
        _ queryReport: NodeIPQualityReport,
        primaryFailure: NodeIPQualityFailure?,
        primaryObservation: PrimaryObservation,
        alternateEgressIP: String?,
        proxy: URL,
        cache: BatchIPQualityCache,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage) async -> NodeIPQualityReport
    {
        if let cached = await cache.cachedReport(for: queryReport.primaryIP) {
            if cached.source == .ipPure {
                let merged = cached.merged(withFallback: queryReport)
                await cache.store(merged)
                return merged
                    .withCacheLookup(.ipQuery, primaryFailure: primaryFailure)
                    .withAlternateEgressIP(alternateEgressIP)
                    .withPrimaryObservation(
                        failure: primaryFailure,
                        httpStatus: primaryObservation.httpStatus,
                        attempted: primaryObservation.attempted,
                        cooldownSkipped: primaryObservation.cooldownSkipped,
                        cacheHit: true)
            }
            if queryReport.ipType == .unknown, cached.ipType != .unknown {
                let enriched = queryReport.withEnrichedIPType(cached.ipType)
                await cache.store(enriched)
                return enriched
                    .withAlternateEgressIP(alternateEgressIP)
                    .withPrimaryObservation(
                        failure: primaryFailure,
                        httpStatus: primaryObservation.httpStatus,
                        attempted: primaryObservation.attempted,
                        cooldownSkipped: primaryObservation.cooldownSkipped,
                        cacheHit: true)
            }
        }

        var resolved = queryReport
        let targetIP = resolved.primaryIP
        if resolved.ipType == .unknown {
            let evidence: ProviderEvidenceItem? = if let cachedEvidence = await coordinator.cachedIPWhoIsEvidence(for: targetIP) {
                cachedEvidence
            } else {
                await coordinator.coalesceIPWhoIsEvidence(for: targetIP, operation: {
                    let fetched = await Self.fetchIPWhoIsEvidence(
                        for: targetIP,
                        proxy: proxy,
                        coordinator: coordinator,
                        fetch: fetch)
                    if let fetched {
                        await coordinator.storeIPWhoIsEvidence(fetched, for: targetIP)
                    }
                    return fetched
                })
            }
            if let evidence, let enrichedType = evidence.ipType, enrichedType != .unknown {
                resolved = resolved.withEnrichedIPType(enrichedType)
            }
        }
        await cache.store(resolved)
        return resolved
            .withAlternateEgressIP(alternateEgressIP)
            .withPrimaryObservation(
                failure: primaryFailure,
                httpStatus: primaryObservation.httpStatus,
                attempted: primaryObservation.attempted,
                cooldownSkipped: primaryObservation.cooldownSkipped,
                cacheHit: primaryObservation.cacheHit)
    }

    // MARK: - Single Source Probes

    private static func probePrimaryIPPure(
        proxy: URL,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> PrimaryProbeResult
    {
        if await coordinator.isCoolingDown(.ipPure) {
            return PrimaryProbeResult(
                result: .failure(.rateLimited),
                observation: PrimaryObservation(
                    failure: .rateLimited,
                    httpStatus: nil,
                    attempted: false,
                    cooldownSkipped: true,
                    cacheHit: false))
        }
        do {
            let page = try await fetch(proxy, self.ipPureURL, self.primaryTimeoutSeconds)
            if page.status == 429 || (page.status == 503 && page.retryAfterSeconds != nil) {
                await coordinator.recordRateLimit(for: .ipPure, retryAfterSeconds: page.retryAfterSeconds)
                return PrimaryProbeResult(
                    result: .failure(.rateLimited),
                    observation: PrimaryObservation(
                        failure: .rateLimited,
                        httpStatus: page.status,
                        attempted: true,
                        cooldownSkipped: false,
                        cacheHit: false))
            }
            if page.status != 200 {
                let challenge = page.isCloudflareChallengeHeader || Self.looksLikeChallenge(page.html)
                let failure: NodeIPQualityFailure = challenge ? .challenge : (page.status == 403 ? .blocked : .invalidResponse)
                return PrimaryProbeResult(
                    result: .failure(failure),
                    observation: PrimaryObservation(
                        failure: failure,
                        httpStatus: page.status,
                        attempted: true,
                        cooldownSkipped: false,
                        cacheHit: false))
            }
            if let report = Self.parseIPPure(Data(page.html.utf8)) {
                let observed = report.withPrimaryObservation(
                    failure: nil,
                    httpStatus: 200,
                    attempted: true,
                    cooldownSkipped: false,
                    cacheHit: false)
                return PrimaryProbeResult(
                    result: .success(observed),
                    observation: PrimaryObservation(
                        failure: nil,
                        httpStatus: 200,
                        attempted: true,
                        cooldownSkipped: false,
                        cacheHit: false))
            }
            let challenge = page.isCloudflareChallengeHeader || Self.looksLikeChallenge(page.html)
            let failure: NodeIPQualityFailure = challenge ? .challenge : .invalidResponse
            return PrimaryProbeResult(
                result: .failure(failure),
                observation: PrimaryObservation(
                    failure: failure,
                    httpStatus: page.status,
                    attempted: true,
                    cooldownSkipped: false,
                    cacheHit: false))
        } catch {
            let failure = self.classifyError(error)
            return PrimaryProbeResult(
                result: .failure(failure),
                observation: PrimaryObservation(
                    failure: failure,
                    httpStatus: nil,
                    attempted: true,
                    cooldownSkipped: false,
                    cacheHit: false))
        }
    }

    static func probeFallbackIPQuery(
        proxy: URL,
        targetIP: String?,
        fallbackReason: NodeIPQualityFailure?,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> Result<NodeIPQualityReport, NodeIPQualityFailure>
    {
        if await coordinator.isCoolingDown(.ipQuery) {
            return .failure(.rateLimited)
        }
        let targetURL = targetIP.map(Self.ipQueryURL(for:)) ?? self.ipQuerySelfURL
        do {
            let page = try await fetch(proxy, targetURL, self.primaryTimeoutSeconds)
            if page.status == 429 || (page.status == 503 && page.retryAfterSeconds != nil) {
                await coordinator.recordRateLimit(for: .ipQuery, retryAfterSeconds: page.retryAfterSeconds)
                return .failure(.rateLimited)
            }
            if page.status == 403 || page.isCloudflareChallengeHeader {
                return .failure(.blocked)
            }
            guard page.status == 200 else {
                return .failure(self.looksLikeChallenge(page.html) ? .blocked : .invalidResponse)
            }
            if let report = Self.parseIPQuery(Data(page.html.utf8), expectedIP: targetIP, fallbackReason: fallbackReason) {
                return .success(report)
            }
            return .failure(self.looksLikeChallenge(page.html) ? .blocked : .invalidResponse)
        } catch {
            return .failure(self.classifyError(error))
        }
    }

    static func fetchIPWhoIsEvidence(
        for targetIP: String,
        proxy: URL,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> ProviderEvidenceItem?
    {
        guard !Task.isCancelled else { return nil }
        if await coordinator.isCoolingDown(.ipWhoIs) { return nil }
        guard let page = try? await fetch(proxy, Self.ipWhoIsURL(for: targetIP), self.ipEchoTimeoutSeconds) else {
            return nil
        }
        if page.status == 429 || (page.status == 503 && page.retryAfterSeconds != nil) {
            await coordinator.recordRateLimit(for: .ipWhoIs, retryAfterSeconds: page.retryAfterSeconds)
            return nil
        }
        guard page.status == 200 else { return nil }
        return NodeDeepInspectionProbe.parseIPWhoIsEvidence(Data(page.html.utf8), expectedIP: targetIP)
    }

    private static func fetchIPv6Address(
        proxy: URL,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> String?
    {
        guard !Task.isCancelled,
              let page = try? await fetch(proxy, self.ipv6EchoURL, self.ipEchoTimeoutSeconds),
              page.status == 200,
              let ip = Self.parseEchoIP(Data(page.html.utf8)),
              Self.validIPv6(ip)
        else { return nil }
        return ip
    }

    private static func fetchIPv4Anchor(
        proxy: URL,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> Result<String, NodeIPQualityFailure>
    {
        guard !Task.isCancelled else { return .failure(.timeout) }
        do {
            let page = try await fetch(proxy, self.ipv4EchoURL, self.primaryTimeoutSeconds)
            guard page.status == 200,
                  let ip = Self.parseEchoIP(Data(page.html.utf8)),
                  Self.validIPv4(ip)
            else { return .failure(.invalidResponse) }
            return .success(ip)
        } catch {
            return .failure(self.classifyError(error))
        }
    }

    // MARK: - Parsing

    static func parseIPPure(_ data: Data) -> NodeIPQualityReport? {
        guard data.count <= 256 * 1024,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["error"] == nil,
              let candidateIP = (object["ip"] as? String)?.trimmedNonEmpty,
              let rawIP = self.canonicalIP(candidateIP)
        else { return nil }

        let residential = EgressIPIntelligence.strictBool(object["isResidential"])
        let broadcast = EgressIPIntelligence.strictBool(object["isBroadcast"])
        let score = EgressIPIntelligence.strictScore(object["fraudScore"])
        guard residential != nil || broadcast != nil || score != nil else { return nil }

        let org = (object["asOrganization"] as? String)?.trimmedNonEmpty
        let ipType: EgressIPType = switch residential {
        case true: .residential
        case false: .hosting
        case nil: EgressIPIntelligence.cloudOrg(org) ? .hosting : .unknown
        }
        let code = EgressIPIntelligence.country(object["countryCode"])
        let origin: EgressIPOrigin = switch broadcast {
        case false: code.map(EgressIPOrigin.native) ?? .unknown
        case true: .broadcast(asnCountry: nil, locationCountry: code)
        case nil: .unknown
        }
        var flags: [EgressIPRiskFlag] = []
        if ipType == .hosting { flags.append(.datacenter) }

        return NodeIPQualityReport(
            primaryIP: rawIP,
            ipv4: self.validIPv4(rawIP) ? rawIP : nil,
            ipv6: self.validIPv6(rawIP) ? rawIP : nil,
            countryCode: code,
            country: (object["country"] as? String)?.trimmedNonEmpty,
            region: (object["region"] as? String)?.trimmedNonEmpty,
            city: (object["city"] as? String)?.trimmedNonEmpty,
            asnNumber: EgressIPIntelligence.asnTag(object["asn"]),
            asnOrg: org,
            fraudScore: score,
            purityTier: NodeIPPurityTier.from(score: score),
            ipType: ipType,
            ipOrigin: origin,
            riskFlags: flags,
            source: .ipPure,
            fallbackReason: nil,
            scoreSource: score != nil ? .ipPure : nil,
            scoreAddressFamily: score != nil ? EgressIPAddressFamily.from(ip: rawIP) : nil,
            originSource: origin != .unknown ? .providerFlag : nil,
            riskFlagCoverage: .unchecked)
    }

    static func parseIPQuery(_ data: Data, expectedIP: String? = nil, fallbackReason: NodeIPQualityFailure? = nil) -> NodeIPQualityReport? {
        guard data.count <= 256 * 1024,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["error"] == nil,
              let candidateIP = (object["ip"] as? String)?.trimmedNonEmpty,
              let rawIP = self.canonicalIP(candidateIP),
              let risk = object["risk"] as? [String: Any]
        else { return nil }
        if let expectedIP {
            guard let canonicalExpected = self.canonicalIP(expectedIP), rawIP == canonicalExpected else { return nil }
        }

        let isp = object["isp"] as? [String: Any] ?? [:]
        let location = object["location"] as? [String: Any] ?? [:]
        let isDatacenter = EgressIPIntelligence.strictBool(risk["is_datacenter"])
        let isMobile = EgressIPIntelligence.strictBool(risk["is_mobile"])
        let org = (isp["org"] as? String)?.trimmedNonEmpty ?? (isp["isp"] as? String)?.trimmedNonEmpty
        let ipType: EgressIPType = if isDatacenter == true {
            .hosting
        } else if isMobile == true {
            .mobile
        } else {
            .unknown
        }
        let coverage = EgressIPIntelligence.riskFlagCoverage(in: risk)
        var flags: [EgressIPRiskFlag] = [.proxy, .vpn, .tor].filter { EgressIPIntelligence.strictBool(risk["is_" + $0.rawValue]) == true }
        if ipType == .hosting { flags.append(.datacenter) }
        let score = EgressIPIntelligence.strictScore(risk["risk_score"])

        return NodeIPQualityReport(
            primaryIP: rawIP,
            ipv4: self.validIPv4(rawIP) ? rawIP : nil,
            ipv6: self.validIPv6(rawIP) ? rawIP : nil,
            countryCode: EgressIPIntelligence.country(location["country_code"]),
            country: (location["country"] as? String)?.trimmedNonEmpty,
            region: (location["state"] as? String)?.trimmedNonEmpty,
            city: (location["city"] as? String)?.trimmedNonEmpty,
            asnNumber: EgressIPIntelligence.asnTag(isp["asn"]),
            asnOrg: org,
            fraudScore: score,
            purityTier: NodeIPPurityTier.from(score: score),
            ipType: ipType,
            ipOrigin: .unknown,
            riskFlags: flags,
            source: .ipQuery,
            fallbackReason: fallbackReason,
            scoreSource: score != nil ? .ipQuery : nil,
            scoreAddressFamily: score != nil ? EgressIPAddressFamily.from(ip: rawIP) : nil,
            originSource: nil,
            riskFlagCoverage: coverage)
    }

    static func parseIPWhoIsType(_ data: Data, expectedIP: String) -> EgressIPType? {
        guard data.count <= 256 * 1024,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              EgressIPIntelligence.strictBool(object["success"]) == true,
              let candidateIP = (object["ip"] as? String)?.trimmedNonEmpty,
              let rawIP = self.canonicalIP(candidateIP),
              let canonicalExpected = self.canonicalIP(expectedIP),
              rawIP == canonicalExpected,
              let connection = object["connection"] as? [String: Any]
        else { return nil }
        return EgressIPIntelligence.connectionType(connection["type"])
    }

    static func parseEchoIP(_ data: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let ip = (object["ip"] as? String)?.trimmedNonEmpty
        {
            return self.canonicalIP(ip)
        }
        return String(decoding: data, as: UTF8.self).trimmedNonEmpty.flatMap(self.canonicalIP)
    }

    /// Canonicalize before indexing: compressed, expanded and mixed-case IPv6 text can be the same address.
    static func canonicalIP(_ ip: String) -> String? {
        guard !ip.utf8.contains(0) else { return nil }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, ip, &ipv4) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &ipv4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
            return String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, ip, &ipv6) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &ipv6, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
            return String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return nil
    }

    static func validIPv4(_ ip: String) -> Bool {
        guard !ip.utf8.contains(0) else { return false }
        var address = in_addr()
        return inet_pton(AF_INET, ip, &address) == 1
    }

    static func validIPv6(_ ip: String) -> Bool {
        guard !ip.utf8.contains(0) else { return false }
        var address = in6_addr()
        return inet_pton(AF_INET6, ip, &address) == 1
    }

    private static func looksLikeChallenge(_ body: String) -> Bool {
        let lower = body.lowercased()
        return [
            "just a moment", "cf-mitigated", "attention required",
            "verify you are human", "access denied", "error 1020",
        ].contains(where: lower.contains)
    }

    private static func classifyError(_ error: Error) -> NodeIPQualityFailure {
        switch error {
        case URLError.timedOut: .timeout
        case URLError.cannotConnectToHost: .proxyUnavailable
        case URLError.userAuthenticationRequired: .proxyAuthRequired
        case URLError.cannotParseResponse, URLError.httpTooManyRedirects, URLError.dataLengthExceedsMaximum:
            .invalidResponse
        default: .unreachable
        }
    }

    private static func preferredFailure(primary: NodeIPQualityFailure, fallback: NodeIPQualityFailure) -> NodeIPQualityFailure {
        if primary == .rateLimited || fallback == .rateLimited { return .rateLimited }
        if primary == .challenge || fallback == .challenge { return .challenge }
        if primary == .blocked || fallback == .blocked { return .blocked }
        if primary == .timeout && fallback == .timeout { return .timeout }
        if fallback == .timeout { return .timeout }
        return primary
    }
}
