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
    let ipv4: String?
    let ipv6: String?
    let countryCode: String?
    let country: String?
    let region: String?
    let city: String?
    let asnNumber: String?
    let asnOrg: String?
    let fraudScore: Int?
    let purityTier: NodeIPPurityTier
    let ipType: EgressIPType
    let ipOrigin: EgressIPOrigin
    let riskFlags: [EgressIPRiskFlag]
    let source: NodeIPQualitySource
    var fallbackReason: NodeIPQualityFailure?
    var cacheLookup: NodeIPQualityCacheLookup? = nil
    var secondaryFailure: NodeIPQualityFailure? = nil
    var scoreSource: NodeIPQualitySource? = nil
    var alternateEgressIP: String? = nil

    var actualScoreSource: NodeIPQualitySource? {
        self.fraudScore == nil ? nil : self.scoreSource ?? self.source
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
        Self(
            primaryIP: self.primaryIP,
            ipv4: ipv4,
            ipv6: ipv6,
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
            fallbackReason: self.fallbackReason,
            cacheLookup: self.cacheLookup,
            secondaryFailure: self.secondaryFailure,
            scoreSource: self.scoreSource,
            alternateEgressIP: self.alternateEgressIP)
    }

    func withAlternateEgressIP(_ alternateIP: String?) -> Self {
        var report = self
        report.alternateEgressIP = alternateIP
        return report
    }

    func withEnrichedIPType(_ type: EgressIPType) -> Self {
        guard self.ipType == .unknown, type != .unknown else { return self }
        var combinedFlags = self.riskFlags
        if type == .hosting, !combinedFlags.contains(.datacenter) {
            combinedFlags.append(.datacenter)
        }
        return Self(
            primaryIP: self.primaryIP,
            ipv4: self.ipv4,
            ipv6: self.ipv6,
            countryCode: self.countryCode,
            country: self.country,
            region: self.region,
            city: self.city,
            asnNumber: self.asnNumber,
            asnOrg: self.asnOrg,
            fraudScore: self.fraudScore,
            purityTier: self.purityTier,
            ipType: type,
            ipOrigin: self.ipOrigin,
            riskFlags: combinedFlags,
            source: self.source,
            fallbackReason: self.fallbackReason,
            cacheLookup: self.cacheLookup,
            secondaryFailure: self.secondaryFailure,
            scoreSource: self.scoreSource,
            alternateEgressIP: self.alternateEgressIP)
    }

    func merged(withFallback fallback: Self) -> Self {
        var combinedFlags = self.riskFlags
        for flag in fallback.riskFlags where !combinedFlags.contains(flag) {
            combinedFlags.append(flag)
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
            purityTier: self.fraudScore != nil ? self.purityTier : fallback.purityTier,
            ipType: self.ipType != .unknown ? self.ipType : fallback.ipType,
            ipOrigin: self.ipOrigin != .unknown ? self.ipOrigin : fallback.ipOrigin,
            riskFlags: combinedFlags,
            source: self.source,
            fallbackReason: nil,
            scoreSource: self.actualScoreSource ?? fallback.actualScoreSource)
    }

    func withCacheLookup(_ lookup: NodeIPQualityCacheLookup, primaryFailure: NodeIPQualityFailure?,
                         secondaryFailure: NodeIPQualityFailure? = nil) -> Self {
        var report = self
        report.fallbackReason = primaryFailure
        report.cacheLookup = lookup
        report.secondaryFailure = secondaryFailure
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
            scoreSource: self.scoreSource)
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
    case residential
    case native
    case elevatedRisk
    case hasIPv6
    case failed

    var id: Self { self }

    func matches(_ status: BatchIPQualityStatus) -> Bool {
        switch self {
        case .all:
            return true
        case .lowRisk:
            return status.report?.purityTier.isLowRisk == true
        case .residential:
            return status.report?.ipType == .residential
        case .native:
            return status.report?.isNative == true
        case .elevatedRisk:
            return status.report?.purityTier.isElevatedOrHighRisk == true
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
}

enum BatchIPQualityCandidateBuilder {
    static func sortedItems(_ items: [BatchIPQualityNodeItem]) -> [BatchIPQualityNodeItem] {
        items.sorted { lhs, rhs in
            if lhs.status.sortTier != rhs.status.sortTier {
                return lhs.status.sortTier < rhs.status.sortTier
            }
            if let lReport = lhs.status.report, let rReport = rhs.status.report {
                if let lScore = lReport.fraudScore, let rScore = rReport.fraudScore, lScore != rScore {
                    return lScore < rScore
                }
                let lRes = lReport.ipType == .residential
                let rRes = rReport.ipType == .residential
                if lRes != rRes {
                    return lRes && !rRes
                }
                if lReport.isNative != rReport.isNative {
                    return lReport.isNative && !rReport.isNative
                }
                if let lms = lhs.status.elapsedMs, let rms = rhs.status.elapsedMs, lms != rms {
                    return lms < rms
                }
            }
            return lhs.orderIndex < rhs.orderIndex
        }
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

    static func lowRiskNodeNames(from items: [BatchIPQualityNodeItem]) -> [String] {
        self.sortedItems(items)
            .filter { $0.status.report?.purityTier.isLowRisk == true }
            .map(\.nodeName)
    }

    static func retryNodes(from items: [BatchIPQualityNodeItem], candidates: [String]) -> [String] {
        let retry = Set(items.filter { $0.status.isFailure }.map(\.nodeName))
        return candidates.filter(retry.contains)
    }

    static func matchesSearch(_ item: BatchIPQualityNodeItem, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if item.nodeName.localizedCaseInsensitiveContains(trimmed) { return true }
        if let report = item.status.report {
            let fields: [String?] = [
                report.primaryIP,
                report.ipv4,
                report.ipv6,
                report.alternateEgressIP,
                report.countryCode,
                report.country,
                report.region,
                report.city,
                report.asnNumber,
                report.asnOrg,
                report.source.displayName,
            ]
            if fields.compactMap({ $0 }).contains(where: { $0.localizedCaseInsensitiveContains(trimmed) }) {
                return true
            }
        } else if case let .failed(_, detectedIP, ipv6, _) = item.status {
            if [detectedIP, ipv6].compactMap({ $0 }).contains(where: { $0.localizedCaseInsensitiveContains(trimmed) }) {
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

    func matchesRuntimeSelections(_ actual: [String: ProxyGroup]) -> Bool {
        self.selectedRoutes.allSatisfy { actual[$0.key]?.now == $0.value }
    }
}

enum BatchIPQualityEvent: Equatable, Sendable {
    case startingCore
    case running(workerCount: Int)
    case nodeChecking(nodeName: String)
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
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage = defaultFetch,
        onEvent: @escaping @Sendable (BatchIPQualityEvent) async -> Void) async throws
    {
        let runner = IsolatedBatchProbeRunner(
            binary: self.binary,
            home: self.home,
            startupTimeout: self.startupTimeout,
            inactivityTimeout: self.inactivityTimeout,
            tempDirectoryPrefix: "miholens-batch-ipquality-")
        let cache = BatchIPQualityCache()

        try await runner.run(
            configData: configData,
            nodes: nodes,
            selectedNodes: selectedNodes,
            providerName: providerName,
            concurrency: concurrency,
            forceIPv6: includeIPv6,
            probeNode: { _, proxyURL in
                await Self.checkNode(
                    proxy: proxyURL,
                    includeIPv6: includeIPv6,
                    cache: cache,
                    fetch: fetch)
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
    }

    static func checkNode(
        proxy: URL,
        includeIPv6: Bool,
        cache: BatchIPQualityCache = BatchIPQualityCache(),
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage = defaultFetch) async -> BatchIPQualityOutcome
    {
        async let ipv4AnchorTask = Self.fetchIPv4Anchor(proxy: proxy, fetch: fetch)
        async let primaryTask = Self.probePrimaryIPPure(proxy: proxy, fetch: fetch)
        async let ipv6Task: String? = includeIPv6
            ? Self.fetchIPv6Address(proxy: proxy, fetch: fetch)
            : nil

        let primaryResult = await primaryTask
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

            // Residential/whitelist proxies may route api.ipify.org through the residential landing IP
            // while routing my.ippure.com through a fallback/WARP egress. Detect IPv4 divergence and
            // evaluate the real landing IP instead of attributing the fallback egress score to this node.
            if let anchorIPv4, Self.validIPv4(pureReport.primaryIP), pureReport.primaryIP != anchorIPv4 {
                let splitOutcome = await Self.resolveForTargetIP(
                    anchorIPv4,
                    alternateEgressIP: pureReport.primaryIP,
                    primaryFailure: nil,
                    proxy: proxy,
                    cache: cache,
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
                    proxy: proxy,
                    cache: cache,
                    fetch: fetch)
                let detectedIPv6 = await ipv6Task
                return Self.attachDualStack(to: targetOutcome, anchorIPv4: anchorIPv4, detectedIPv6: detectedIPv6)
            }

            let fallbackResult = await Self.probeFallbackIPQuery(
                proxy: proxy,
                targetIP: nil,
                fallbackReason: primaryFailure,
                fetch: fetch)
            switch fallbackResult {
            case let .success(queryReport):
                let resolved = await Self.finalizeIPQueryReport(
                    queryReport,
                    primaryFailure: primaryFailure,
                    alternateEgressIP: nil,
                    proxy: proxy,
                    cache: cache,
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
        proxy: URL,
        cache: BatchIPQualityCache,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> BatchIPQualityOutcome
    {
        if let cached = await cache.cachedReport(for: targetIP) {
            return .succeeded(cached
                .withCacheLookup(.ipv4Echo, primaryFailure: primaryFailure)
                .withAlternateEgressIP(alternateEgressIP))
        }

        let queryResult = await Self.probeFallbackIPQuery(
            proxy: proxy,
            targetIP: targetIP,
            fallbackReason: primaryFailure,
            fetch: fetch)

        switch queryResult {
        case let .success(queryReport):
            let resolved = await Self.finalizeIPQueryReport(
                queryReport,
                primaryFailure: primaryFailure,
                alternateEgressIP: alternateEgressIP,
                proxy: proxy,
                cache: cache,
                fetch: fetch)
            return .succeeded(resolved)

        case let .failure(fallbackFailure):
            if fallbackFailure.isProxyFatal {
                return .failed(reason: fallbackFailure, detectedIP: targetIP, ipv6: nil)
            }
            if let cached = await cache.cachedReport(for: targetIP) {
                return .succeeded(cached
                    .withCacheLookup(.ipv4Echo, primaryFailure: primaryFailure, secondaryFailure: fallbackFailure)
                    .withAlternateEgressIP(alternateEgressIP))
            }
            let reason = primaryFailure.map { Self.preferredFailure(primary: $0, fallback: fallbackFailure) } ?? fallbackFailure
            return .failed(reason: reason, detectedIP: targetIP, ipv6: nil)
        }
    }

    private static func finalizeIPQueryReport(
        _ queryReport: NodeIPQualityReport,
        primaryFailure: NodeIPQualityFailure?,
        alternateEgressIP: String?,
        proxy: URL,
        cache: BatchIPQualityCache,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> NodeIPQualityReport
    {
        if let cached = await cache.cachedReport(for: queryReport.primaryIP) {
            if cached.source == .ipPure {
                let merged = cached.merged(withFallback: queryReport)
                await cache.store(merged)
                return merged
                    .withCacheLookup(.ipQuery, primaryFailure: primaryFailure)
                    .withAlternateEgressIP(alternateEgressIP)
            }
            if queryReport.ipType == .unknown, cached.ipType != .unknown {
                let enriched = queryReport.withEnrichedIPType(cached.ipType)
                await cache.store(enriched)
                return enriched.withAlternateEgressIP(alternateEgressIP)
            }
        }

        var resolved = queryReport
        if resolved.ipType == .unknown,
           let enrichedType = await Self.fetchIPWhoIsType(for: resolved.primaryIP, proxy: proxy, fetch: fetch)
        {
            resolved = resolved.withEnrichedIPType(enrichedType)
        }
        await cache.store(resolved)
        return resolved.withAlternateEgressIP(alternateEgressIP)
    }

    // MARK: - Single Source Probes

    private static func probePrimaryIPPure(
        proxy: URL,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> Result<NodeIPQualityReport, NodeIPQualityFailure>
    {
        do {
            let page = try await fetch(proxy, self.ipPureURL, self.primaryTimeoutSeconds)
            if page.status == 429 { return .failure(.rateLimited) }
            if page.status == 403 { return .failure(.blocked) }
            guard page.status == 200 else {
                return .failure(self.looksLikeChallenge(page.html) ? .blocked : .invalidResponse)
            }
            if let report = Self.parseIPPure(Data(page.html.utf8)) {
                return .success(report)
            }
            return .failure(self.looksLikeChallenge(page.html) ? .blocked : .invalidResponse)
        } catch {
            return .failure(self.classifyError(error))
        }
    }

    private static func probeFallbackIPQuery(
        proxy: URL,
        targetIP: String?,
        fallbackReason: NodeIPQualityFailure?,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> Result<NodeIPQualityReport, NodeIPQualityFailure>
    {
        let targetURL = targetIP.map(Self.ipQueryURL(for:)) ?? self.ipQuerySelfURL
        do {
            let page = try await fetch(proxy, targetURL, self.primaryTimeoutSeconds)
            if page.status == 429 { return .failure(.rateLimited) }
            if page.status == 403 { return .failure(.blocked) }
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

    private static func fetchIPWhoIsType(
        for targetIP: String,
        proxy: URL,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> EgressIPType?
    {
        guard !Task.isCancelled,
              let page = try? await fetch(proxy, Self.ipWhoIsURL(for: targetIP), self.ipEchoTimeoutSeconds),
              page.status == 200
        else { return nil }
        return Self.parseIPWhoIsType(Data(page.html.utf8), expectedIP: targetIP)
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

    private static let isoCountries = Set(Locale.Region.isoRegions.map(\.identifier))

    static func parseIPPure(_ data: Data) -> NodeIPQualityReport? {
        guard data.count <= 256 * 1024,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["error"] == nil,
              let candidateIP = (object["ip"] as? String)?.trimmedNonEmpty,
              let rawIP = self.canonicalIP(candidateIP)
        else { return nil }

        let residential = self.jsonBool(object["isResidential"])
        let broadcast = self.jsonBool(object["isBroadcast"])
        let score = self.jsonScore(object["fraudScore"])
        guard residential != nil || broadcast != nil || score != nil else { return nil }

        let org = (object["asOrganization"] as? String)?.trimmedNonEmpty
        let ipType: EgressIPType = switch residential {
        case true: .residential
        case false: .hosting
        case nil: self.looksLikeCloudOrg(org) ? .hosting : .unknown
        }
        let code = self.countryCode(object["countryCode"])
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
            asnNumber: self.asnTag(object["asn"]),
            asnOrg: org,
            fraudScore: score,
            purityTier: NodeIPPurityTier.from(score: score),
            ipType: ipType,
            ipOrigin: origin,
            riskFlags: flags,
            source: .ipPure,
            fallbackReason: nil)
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
        let isDatacenter = self.jsonBool(risk["is_datacenter"])
        let org = (isp["org"] as? String)?.trimmedNonEmpty ?? (isp["isp"] as? String)?.trimmedNonEmpty
        // IPQuery reports a hosting match, not a positive residential classification.
        let ipType: EgressIPType = isDatacenter == true ? .hosting : .unknown
        var flags: [EgressIPRiskFlag] = [.proxy, .vpn, .tor].filter { self.jsonBool(risk["is_" + $0.rawValue]) == true }
        if ipType == .hosting { flags.append(.datacenter) }
        let score = self.jsonScore(risk["risk_score"])

        return NodeIPQualityReport(
            primaryIP: rawIP,
            ipv4: self.validIPv4(rawIP) ? rawIP : nil,
            ipv6: self.validIPv6(rawIP) ? rawIP : nil,
            countryCode: self.countryCode(location["country_code"]),
            country: (location["country"] as? String)?.trimmedNonEmpty,
            region: (location["state"] as? String)?.trimmedNonEmpty,
            city: (location["city"] as? String)?.trimmedNonEmpty,
            asnNumber: self.asnTag(isp["asn"]),
            asnOrg: org,
            fraudScore: score,
            purityTier: NodeIPPurityTier.from(score: score),
            ipType: ipType,
            ipOrigin: .unknown,
            riskFlags: flags,
            source: .ipQuery,
            fallbackReason: fallbackReason)
    }

    static func parseIPWhoIsType(_ data: Data, expectedIP: String) -> EgressIPType? {
        guard data.count <= 256 * 1024,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              self.jsonBool(object["success"]) == true,
              let candidateIP = (object["ip"] as? String)?.trimmedNonEmpty,
              let rawIP = self.canonicalIP(candidateIP),
              let canonicalExpected = self.canonicalIP(expectedIP),
              rawIP == canonicalExpected,
              let connection = object["connection"] as? [String: Any],
              let rawType = (connection["type"] as? String)?.trimmed.lowercased()
        else { return nil }

        switch rawType {
        case "isp", "residential":
            return .residential
        case "hosting", "datacenter", "data center":
            return .hosting
        case "business", "commercial":
            return .business
        case "education", "educational":
            return .education
        default:
            return nil
        }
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
        var address = in_addr()
        return inet_pton(AF_INET, ip, &address) == 1
    }

    static func validIPv6(_ ip: String) -> Bool {
        var address = in6_addr()
        return inet_pton(AF_INET6, ip, &address) == 1
    }

    private static func jsonBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber else { return nil }
        guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func jsonScore(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let doubleValue = number.doubleValue
        guard doubleValue.isFinite, (0.0...100.0).contains(doubleValue) else { return nil }
        return Int(doubleValue.rounded())
    }

    private static func countryCode(_ value: Any?) -> String? {
        guard let code = (value as? String)?.trimmed.uppercased(),
              code.utf8.count == 2,
              self.isoCountries.contains(code)
        else { return nil }
        return code
    }

    private static func asnTag(_ raw: Any?) -> String? {
        let value: String?
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            value = number.stringValue
        } else {
            value = (raw as? String)?.trimmed
        }
        let digits = value?.uppercased().replacingOccurrences(of: #"^AS"#, with: "", options: .regularExpression)
        return digits.flatMap(UInt32.init).map { "AS\($0)" }
    }

    private static func looksLikeCloudOrg(_ name: String?) -> Bool {
        guard let name else { return false }
        return [
            "amazon technologies", "amazon data services", "amazon.com, inc",
            "google cloud", "digitalocean", "hetzner", "linode", "ovh", "vultr", "cloudflare",
        ].contains { name.localizedCaseInsensitiveContains($0) }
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
        if primary == .blocked || fallback == .blocked { return .blocked }
        if primary == .timeout && fallback == .timeout { return .timeout }
        if fallback == .timeout { return .timeout }
        return primary
    }
}
