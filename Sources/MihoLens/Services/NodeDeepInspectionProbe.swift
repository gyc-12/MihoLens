import Darwin
import Foundation

enum NodeDeepInspectionError: Error, Equatable, Sendable {
    case proxyUnavailable
    case proxyAuthRequired
    case noEgressObserved
}

enum DualStackVerdict: String, Equatable, Sendable {
    case consistent
    case mismatch
    case insufficientEvidence
}

enum StabilityVerdict: String, Equatable, Sendable {
    case stable
    case changed
    case insufficientEvidence
}

struct ProviderEvidenceItem: Identifiable, Equatable, Sendable {
    var id: String { self.sourceName }
    let sourceName: String
    let observedIP: String?
    let countryCode: String?
    let ipType: EgressIPType?
    let scoreText: String?
    let ipOrigin: EgressIPOrigin
    let riskFlags: [EgressIPRiskFlag]
    let riskFlagCoverage: EgressRiskFlagCoverage
    let asnNumber: String?
    let asnOrg: String?
    let isSplitFromReference: Bool
    let httpFailureStatus: Int?

    var checkedRiskFlags: Bool {
        self.riskFlagCoverage != .unchecked
    }

    init(
        sourceName: String,
        observedIP: String?,
        countryCode: String?,
        ipType: EgressIPType?,
        scoreText: String?,
        ipOrigin: EgressIPOrigin = .unknown,
        riskFlags: [EgressIPRiskFlag],
        riskFlagCoverage: EgressRiskFlagCoverage = .unchecked,
        asnNumber: String?,
        asnOrg: String?,
        isSplitFromReference: Bool = false,
        httpFailureStatus: Int? = nil)
    {
        self.sourceName = sourceName
        self.observedIP = observedIP
        self.countryCode = countryCode
        self.ipType = ipType
        self.scoreText = scoreText
        self.ipOrigin = ipOrigin
        self.riskFlags = riskFlags
        self.riskFlagCoverage = riskFlagCoverage
        self.asnNumber = asnNumber
        self.asnOrg = asnOrg
        self.isSplitFromReference = isSplitFromReference
        self.httpFailureStatus = httpFailureStatus
    }
}

struct RIPEstatOwnershipInfo: Equatable, Sendable {
    let ip: String
    let announcedPrefix: String?
    let originASNs: [String]
    let holder: String?
    let rirCountry: String?
    let rir: String?
}

struct DualStackComparison: Equatable, Sendable {
    let ipv4: String?
    let ipv4Country: String?
    let ipv4ASN: String?
    let ipv4Type: EgressIPType
    let ipv6: String?
    let ipv6Country: String?
    let ipv6ASN: String?
    let ipv6Type: EgressIPType

    var hasBothStacks: Bool {
        self.ipv4 != nil && self.ipv6 != nil
    }

    var hasCountryMismatch: Bool {
        guard let c4 = self.ipv4Country, let c6 = self.ipv6Country else { return false }
        return c4 != c6
    }

    var hasASNMismatch: Bool {
        guard let a4 = self.ipv4ASN, let a6 = self.ipv6ASN else { return false }
        return a4 != a6
    }

    var hasTypeMismatch: Bool {
        guard self.ipv4Type != .unknown, self.ipv6Type != .unknown else { return false }
        return self.ipv4Type != self.ipv6Type
    }

    var hasComparableAttributes: Bool {
        let comparableCountry = self.ipv4Country != nil && self.ipv6Country != nil
        let comparableASN = self.ipv4ASN != nil && self.ipv6ASN != nil
        let comparableType = self.ipv4Type != .unknown && self.ipv6Type != .unknown
        return comparableCountry || comparableASN || comparableType
    }

    var hasAnyMismatch: Bool {
        self.hasCountryMismatch || self.hasASNMismatch || self.hasTypeMismatch
    }

    var verdict: DualStackVerdict {
        guard self.hasBothStacks, self.hasComparableAttributes else { return .insufficientEvidence }
        return self.hasAnyMismatch ? .mismatch : .consistent
    }
}

struct ExitStabilityObservation: Equatable, Sendable {
    let sampleIndex: Int
    let ipv4: String?
    let ipv6: String?
    let countryCode: String?
    let asnNumber: String?

    var hasAnyEgress: Bool {
        self.ipv4 != nil || self.ipv6 != nil
    }
}

struct ExitStabilityIPMetadata: Equatable, Sendable {
    let countryCode: String?
    let asnNumber: String?
}

struct ExitStabilityReport: Equatable, Sendable {
    let sampledAt: Date
    let samples: [ExitStabilityObservation]

    var validIPv4SampleCount: Int {
        self.samples.count(where: { $0.ipv4 != nil })
    }

    var validIPv6SampleCount: Int {
        self.samples.count(where: { $0.ipv6 != nil })
    }

    var validSampleCount: Int {
        self.samples.count(where: { $0.hasAnyEgress })
    }

    var uniqueIPv4s: [String] {
        Self.orderedUnique(self.samples.compactMap(\.ipv4))
    }

    var uniqueIPv6s: [String] {
        Self.orderedUnique(self.samples.compactMap(\.ipv6))
    }

    var uniqueCountries: [String] {
        Self.orderedUnique(self.samples.compactMap(\.countryCode))
    }

    var uniqueASNs: [String] {
        Self.orderedUnique(self.samples.compactMap(\.asnNumber))
    }

    var hasIntermittentFamilyDrop: Bool {
        let v4Dropped = self.validIPv4SampleCount > 0 && self.validIPv4SampleCount < self.samples.count
        let v6Dropped = self.validIPv6SampleCount > 0 && self.validIPv6SampleCount < self.samples.count
        return v4Dropped || v6Dropped
    }

    var verdict: StabilityVerdict {
        // A failed sample leaves a gap in the observation window; failed samples mean insufficient evidence.
        guard self.samples.count >= 2, self.validSampleCount == self.samples.count else {
            return .insufficientEvidence
        }
        if self.uniqueIPv4s.count > 1 || self.uniqueIPv6s.count > 1
            || self.uniqueCountries.count > 1 || self.uniqueASNs.count > 1
        {
            return .changed
        }
        guard self.validIPv4SampleCount >= 2 || self.validIPv6SampleCount >= 2 else {
            return .insufficientEvidence
        }
        return .stable
    }

    /// Report shape used when sampling fails or is cut short; failed samples stay visible but invalid.
    static func insufficient(sampleCount: Int, sampledAt: Date = Date()) -> ExitStabilityReport {
        let count = max(1, sampleCount)
        return ExitStabilityReport(
            sampledAt: sampledAt,
            samples: (1...count).map {
                ExitStabilityObservation(
                    sampleIndex: $0,
                    ipv4: nil,
                    ipv6: nil,
                    countryCode: nil,
                    asnNumber: nil)
            })
    }

    var isStable: Bool {
        self.verdict == .stable
    }

    private static func orderedUnique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values where seen.insert(value).inserted {
            result.append(value)
        }
        return result
    }
}

struct RIRBroadcastCountryMismatch: Equatable, Sendable {
    let rirCountry: String
    let geoCountry: String
}

struct NodeDeepInspectionReport: Equatable, Sendable {
    let nodeName: String
    let inspectedAt: Date
    let primaryIPv4: String?
    let primaryIPv6: String?
    let alternateEgressIP: String?
    let providerEvidences: [ProviderEvidenceItem]
    let hasTypeConflict: Bool
    let hasGeoProviderConflict: Bool
    let rirBroadcastCountryMismatch: RIRBroadcastCountryMismatch?
    let ripestat: RIPEstatOwnershipInfo?
    let ptrHostname: String?
    let dualStack: DualStackComparison?
    var stability: ExitStabilityReport?

    var referenceIP: String? {
        self.primaryIPv4 ?? self.primaryIPv6
    }

    var canonicalReferenceIP: String? {
        self.referenceIP.flatMap(BatchIPQualityProbe.canonicalIP) ?? self.referenceIP
    }

    var referenceGeoCountry: String? {
        guard let ref = self.canonicalReferenceIP else { return self.providerEvidences.compactMap(\.countryCode).first }
        return self.providerEvidences.first(where: {
            $0.observedIP.flatMap(BatchIPQualityProbe.canonicalIP) == ref && $0.countryCode != nil
        })?.countryCode
            ?? self.providerEvidences.compactMap(\.countryCode).first
    }

    func hasTargetEgressDifference(with targetChecks: [BatchAIUnlockTarget: NodeTargetCheckRecord]) -> Bool {
        guard let ref = self.canonicalReferenceIP else { return false }
        return targetChecks.values.contains { record in
            guard let observed = record.observedIP, let canonical = BatchIPQualityProbe.canonicalIP(observed) else { return false }
            return canonical != ref
        }
    }

    func hasTargetCountryConflict(with targetChecks: [BatchAIUnlockTarget: NodeTargetCheckRecord]) -> Bool {
        var countries = Set<String>()
        if let geo = self.referenceGeoCountry { countries.insert(geo) }
        let ref = self.canonicalReferenceIP
        for record in targetChecks.values {
            // A target site seeing a different egress IP is a split-egress signal, not a same-egress country conflict.
            if let observed = record.observedIP,
               let canonical = BatchIPQualityProbe.canonicalIP(observed),
               let ref,
               canonical != ref
            {
                continue
            }
            if let serviceCountry = record.detectedTwoLetterCountry {
                countries.insert(serviceCountry)
            }
        }
        return countries.count > 1
    }

    static func redactIP(_ ip: String) -> String {
        guard let canonical = BatchIPQualityProbe.canonicalIP(ip) else {
            return "[redacted]"
        }
        if BatchIPQualityProbe.validIPv4(canonical) {
            let octets = canonical.split(separator: ".")
            if octets.count == 4 {
                return "\(octets[0]).\(octets[1]).\(octets[2]).x"
            }
        } else if BatchIPQualityProbe.validIPv6(canonical),
                  let prefix = IPCIDRMatcher.ipv6Prefix(canonical, bits: 48)
        {
            return prefix.replacingOccurrences(of: "/48", with: ":xxxx")
        }
        return "[redacted]"
    }

    /// Limits announced prefix disclosure to at most /24 for IPv4 and /48 for IPv6.
    static func redactPrefix(_ rawCIDR: String) -> String {
        let parts = rawCIDR.trimmed.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              let prefixLen = Int(parts[1]),
              let canonical = BatchIPQualityProbe.canonicalIP(String(parts[0]).trimmed)
        else { return "[redacted-prefix]" }

        if BatchIPQualityProbe.validIPv4(canonical), (0...32).contains(prefixLen) {
            if prefixLen > 24, let capped = IPCIDRMatcher.ipv4Prefix24(canonical) {
                return "\(capped) (capped)"
            }
            return "\(canonical)/\(prefixLen)"
        }
        if BatchIPQualityProbe.validIPv6(canonical), (0...128).contains(prefixLen) {
            if prefixLen > 48, let capped = IPCIDRMatcher.ipv6Prefix(canonical, bits: 48) {
                return "\(capped) (capped)"
            }
            return "\(canonical)/\(prefixLen)"
        }
        return "[redacted-prefix]"
    }

    /// Builds a strict allowlist-redacted summary that never exposes node names, raw PTRs,
    /// full IPs, host-specific prefixes (/32 or /128), proxy chain names, or rule payloads.
    func redactedSummary(
        targetChecks: [BatchAIUnlockTarget: NodeTargetCheckRecord] = [:],
        routeVerification: PostSwitchRouteVerification? = nil) -> String
    {
        var lines: [String] = []
        lines.append("MihoLens Redacted Node Inspection")
        lines.append("Inspected: \(self.inspectedAt.formatted(date: .numeric, time: .shortened))")
        if let v4 = self.primaryIPv4 {
            let prefix = IPCIDRMatcher.ipv4Prefix24(v4).map { " (\($0))" } ?? ""
            lines.append("IPv4: \(Self.redactIP(v4))\(prefix)")
        }
        if let v6 = self.primaryIPv6 {
            let prefix = IPCIDRMatcher.ipv6Prefix(v6, bits: 48).map { " (\($0))" } ?? ""
            lines.append("IPv6: \(Self.redactIP(v6))\(prefix)")
        }
        if let alt = self.alternateEgressIP {
            lines.append("Alternate Egress (IPPure): \(Self.redactIP(alt))")
        }
        if !self.providerEvidences.isEmpty {
            lines.append("Provider Evidence:")
            for item in self.providerEvidences {
                var parts: [String] = []
                if let ip = item.observedIP { parts.append("ip=\(Self.redactIP(ip))") }
                if let country = item.countryCode { parts.append(country) }
                if let asn = item.asnNumber { parts.append(asn) }
                if let type = item.ipType, type != .unknown { parts.append(type.rawValue) }
                if let score = item.scoreText { parts.append("score=\(score)") }
                switch item.ipOrigin {
                case let .native(country): parts.append("origin=native(\(country))")
                case let .broadcast(asnCountry, location):
                    let detail = [asnCountry, location].compactMap { $0 }.joined(separator: "->")
                    parts.append(detail.isEmpty ? "origin=broadcast" : "origin=broadcast(\(detail))")
                case .unknown: break
                }
                switch item.riskFlagCoverage {
                case .complete:
                    let flagsText = item.riskFlags.isEmpty ? "no-flags" : item.riskFlags.map(\.rawValue).joined(separator: ",")
                    parts.append("flags=\(flagsText)")
                case .partial:
                    let flagsText = item.riskFlags.isEmpty ? "partial-none" : item.riskFlags.map(\.rawValue).joined(separator: ",")
                    parts.append("flags(partial)=\(flagsText)")
                case .unchecked:
                    parts.append("flags=unchecked")
                }
                if item.isSplitFromReference { parts.append("split-egress") }
                if let status = item.httpFailureStatus { parts.append("http=\(status)") }
                lines.append("  - \(item.sourceName): \(parts.joined(separator: " | "))")
            }
            if self.hasTypeConflict { lines.append("  ! Type conflict detected across same-IP sources") }
            if self.hasGeoProviderConflict { lines.append("  ! Geo provider country conflict detected across same-IP sources") }
            if let mismatch = self.rirBroadcastCountryMismatch {
                lines.append("  ! RIR registration country differs from geo (RIR:\(mismatch.rirCountry) -> \(mismatch.geoCountry))")
            }
        }
        if let ripe = self.ripestat {
            var ripeParts: [String] = []
            if let prefix = ripe.announcedPrefix { ripeParts.append("prefix=\(Self.redactPrefix(prefix))") }
            if !ripe.originASNs.isEmpty { ripeParts.append("origin=\(ripe.originASNs.joined(separator: ","))") }
            if let rirCountry = ripe.rirCountry {
                let rirTag = ripe.rir.map { "\($0):" } ?? ""
                ripeParts.append("RIR=\(rirTag)\(rirCountry)")
            }
            if !ripeParts.isEmpty {
                lines.append("RIPEstat: \(ripeParts.joined(separator: " | "))")
            }
        }
        lines.append("rDNS (PTR): \(self.ptrHostname != nil ? "present (redacted)" : "none")")
        if let dual = self.dualStack, dual.hasBothStacks {
            lines.append("Dual-Stack: \(dual.verdict.rawValue) (v4=\(dual.ipv4Country ?? "-")/\(dual.ipv4ASN ?? "-"), v6=\(dual.ipv6Country ?? "-")/\(dual.ipv6ASN ?? "-"))")
        }
        if let stability = self.stability {
            lines.append("Stability (\(stability.validSampleCount)/\(stability.samples.count) valid): \(stability.verdict.rawValue) (v4=\(stability.uniqueIPv4s.count), v6=\(stability.uniqueIPv6s.count), countries=\(stability.uniqueCountries.joined(separator: ",")))")
        }
        if !targetChecks.isEmpty {
            lines.append("Target Checks:")
            for target in BatchAIUnlockTarget.allCases {
                guard let record = targetChecks[target] else { continue }
                let observed = record.observedIP.map { " [egress=\(Self.redactIP($0))]" } ?? ""
                lines.append("  - \(target.displayName): \(record.summaryToken)\(observed)")
            }
            if self.hasTargetEgressDifference(with: targetChecks) {
                lines.append("  ! Target site observed a different egress IP")
            }
        }
        if let route = routeVerification {
            lines.append("Post-Switch Route (\(route.domain)): \(route.redactedSummaryToken)")
        }
        return lines.joined(separator: "\n")
    }
}

/// On-demand keyless deep inspection and exit stability sampling for a single node inside an isolated temporary core.
struct NodeDeepInspectionProbe: Sendable {
    static let sourceApp = "MihoLens"
    static let requestTimeoutSeconds = 8
    static let stabilitySampleCount = 3
    static let stabilityIntervalMilliseconds = 450

    static func ripeNetworkInfoURL(for ip: String) -> String {
        "https://stat.ripe.net/data/network-info/data.json?resource=\(ip)&sourceapp=\(self.sourceApp)"
    }

    static func ripePrefixOverviewURL(for resource: String) -> String {
        "https://stat.ripe.net/data/prefix-overview/data.json?resource=\(resource)&sourceapp=\(self.sourceApp)"
    }

    static func ripeRIRCountryURL(for ip: String) -> String {
        "https://stat.ripe.net/data/rir-stats-country/data.json?resource=\(ip)&sourceapp=\(self.sourceApp)"
    }

    static func dnsGooglePTRURL(for arpaName: String) -> String {
        "https://dns.google/resolve?name=\(arpaName)&type=PTR"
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

    func inspect(
        configData: Data,
        nodeName: String,
        selectedNodes: [String: String] = [:],
        providerName: String? = nil,
        includeIPv6: Bool = true,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage = BatchIPQualityProbe.defaultFetch) async throws -> NodeDeepInspectionReport
    {
        let runner = IsolatedBatchProbeRunner(
            binary: self.binary,
            home: self.home,
            startupTimeout: self.startupTimeout,
            inactivityTimeout: self.inactivityTimeout,
            tempDirectoryPrefix: "miholens-node-inspect-")

        actor Capture {
            var report: NodeDeepInspectionReport?
            var failure: Error?
            func set(_ report: NodeDeepInspectionReport) { self.report = report }
            func fail(_ error: Error) { self.failure = error }
        }
        let capture = Capture()

        try await runner.run(
            configData: configData,
            nodes: [nodeName],
            selectedNodes: selectedNodes,
            providerName: providerName,
            concurrency: 1,
            forceIPv6: includeIPv6,
            probeNode: { node, proxyURL in
                await Self.inspectOverProxy(nodeName: node, proxy: proxyURL, includeIPv6: includeIPv6, fetch: fetch)
            },
            onSwitchError: { _, error in
                Result<NodeDeepInspectionReport, Error>.failure(error)
            },
            onLifecycle: { _ in },
            onNodeCompleted: { _, outcome, _ in
                switch outcome {
                case let .success(report): await capture.set(report)
                case let .failure(error): await capture.fail(error)
                }
            })

        if let failure = await capture.failure {
            throw failure
        }
        guard let report = await capture.report else {
            throw NodeDeepInspectionError.noEgressObserved
        }
        return report
    }

    func sampleStability(
        configData: Data,
        nodeName: String,
        selectedNodes: [String: String] = [:],
        providerName: String? = nil,
        includeIPv6: Bool = true,
        samples: Int = stabilitySampleCount,
        intervalMilliseconds: Int = stabilityIntervalMilliseconds,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage = BatchIPQualityProbe.defaultFetch) async throws -> ExitStabilityReport
    {
        let runner = IsolatedBatchProbeRunner(
            binary: self.binary,
            home: self.home,
            startupTimeout: self.startupTimeout,
            inactivityTimeout: self.inactivityTimeout,
            tempDirectoryPrefix: "miholens-node-stability-")

        actor Capture {
            var report: ExitStabilityReport?
            var failure: Error?
            func set(_ report: ExitStabilityReport) { self.report = report }
            func fail(_ error: Error) { self.failure = error }
        }
        let capture = Capture()

        try await runner.run(
            configData: configData,
            nodes: [nodeName],
            selectedNodes: selectedNodes,
            providerName: providerName,
            concurrency: 1,
            forceIPv6: includeIPv6,
            probeNode: { _, proxyURL in
                await Self.sampleStabilityOverProxy(
                    proxy: proxyURL,
                    includeIPv6: includeIPv6,
                    samples: max(2, samples),
                    intervalMilliseconds: intervalMilliseconds,
                    fetch: fetch)
            },
            onSwitchError: { _, error in
                Result<ExitStabilityReport, Error>.failure(error)
            },
            onLifecycle: { _ in },
            onNodeCompleted: { _, outcome, _ in
                switch outcome {
                case let .success(report): await capture.set(report)
                case let .failure(error): await capture.fail(error)
                }
            })

        if let failure = await capture.failure {
            throw failure
        }
        guard let report = await capture.report else {
            throw NodeDeepInspectionError.noEgressObserved
        }
        return report
    }

    static func inspectOverProxy(
        nodeName: String,
        proxy: URL,
        includeIPv6: Bool,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage = BatchIPQualityProbe.defaultFetch) async -> Result<NodeDeepInspectionReport, Error>
    {
        async let v4AnchorTask = Self.fetchEchoResult(proxy: proxy, url: BatchIPQualityProbe.ipv4EchoURL, expectIPv6: false, fetch: fetch)
        async let v6AnchorTask: Result<String?, NodeDeepInspectionError> = includeIPv6
            ? Self.fetchEchoResult(proxy: proxy, url: BatchIPQualityProbe.ipv6EchoURL, expectIPv6: true, fetch: fetch)
            : .success(nil)
        async let purePageTask = Self.fetchChecked(proxy: proxy, url: BatchIPQualityProbe.ipPureURL, fetch: fetch)

        let v4AnchorResult = await v4AnchorTask
        let v6AnchorResult = await v6AnchorTask
        let purePageResult = await purePageTask

        if case let .failure(err) = v4AnchorResult, err == .proxyUnavailable || err == .proxyAuthRequired {
            return .failure(err)
        }
        if case let .failure(err) = purePageResult, err == .proxyUnavailable || err == .proxyAuthRequired {
            return .failure(err)
        }

        let v4Anchor: String? = if case let .success(ip) = v4AnchorResult { ip } else { nil }
        let v6Anchor: String? = if case let .success(ip) = v6AnchorResult { ip } else { nil }
        let purePage: GeminiPage? = if case let .success(page) = purePageResult { page } else { nil }

        let pureReport = purePage.flatMap { page in
            page.status == 200 ? BatchIPQualityProbe.parseIPPure(Data(page.html.utf8)) : nil
        }

        let resolvedIPv4: String? = v4Anchor ?? (pureReport.flatMap { BatchIPQualityProbe.validIPv4($0.primaryIP) ? $0.primaryIP : nil })
        let resolvedIPv6: String? = v6Anchor ?? (pureReport.flatMap { BatchIPQualityProbe.validIPv6($0.primaryIP) ? $0.primaryIP : nil })
        let primaryTarget = resolvedIPv4 ?? resolvedIPv6

        guard let primaryTarget else {
            return .failure(NodeDeepInspectionError.noEgressObserved)
        }

        let alternateIP: String? = if let v4Anchor, let pureIP = pureReport?.primaryIP,
                                      BatchIPQualityProbe.validIPv4(pureIP), pureIP != v4Anchor
        {
            pureIP
        } else {
            nil
        }

        async let queryV4PageTask: GeminiPage? = resolvedIPv4 != nil
            ? Self.fetchQuiet(proxy: proxy, url: BatchIPQualityProbe.ipQueryURL(for: resolvedIPv4!), fetch: fetch)
            : nil
        async let queryV6PageTask: GeminiPage? = resolvedIPv6 != nil
            ? Self.fetchQuiet(proxy: proxy, url: BatchIPQualityProbe.ipQueryURL(for: resolvedIPv6!), fetch: fetch)
            : nil
        async let whoIsPageTask: GeminiPage? = Self.fetchQuiet(proxy: proxy, url: BatchIPQualityProbe.ipWhoIsURL(for: primaryTarget), fetch: fetch)
        async let ripeTask: RIPEstatOwnershipInfo? = Self.fetchRIPEstat(ip: primaryTarget, proxy: proxy, fetch: fetch)
        async let ptrTask: String? = Self.reversePTRDomain(for: primaryTarget) != nil
            ? Self.fetchPTR(arpaName: Self.reversePTRDomain(for: primaryTarget)!, proxy: proxy, fetch: fetch)
            : nil

        let queryV4Page = await queryV4PageTask
        let queryV6Page = await queryV6PageTask
        let whoIsPage = await whoIsPageTask
        let ripeInfo = await ripeTask
        let ptrHost = await ptrTask

        let queryV4Report = queryV4Page.flatMap { page in
            page.status == 200 ? BatchIPQualityProbe.parseIPQuery(Data(page.html.utf8), expectedIP: resolvedIPv4) : nil
        }
        let queryV6Report = queryV6Page.flatMap { page in
            page.status == 200 ? BatchIPQualityProbe.parseIPQuery(Data(page.html.utf8), expectedIP: resolvedIPv6) : nil
        }
        let whoIsEvidence = whoIsPage.flatMap { page -> ProviderEvidenceItem? in
            guard page.status == 200 else { return nil }
            return Self.parseIPWhoIsEvidence(Data(page.html.utf8), expectedIP: primaryTarget)
        }

        var evidences: [ProviderEvidenceItem] = []
        if let pureReport {
            evidences.append(ProviderEvidenceItem(
                sourceName: "IPPure",
                observedIP: pureReport.primaryIP,
                countryCode: pureReport.countryCode,
                ipType: pureReport.ipType,
                scoreText: pureReport.fraudScore.map { "\($0)/100" },
                ipOrigin: pureReport.ipOrigin,
                riskFlags: pureReport.riskFlags,
                riskFlagCoverage: pureReport.riskFlagCoverage,
                asnNumber: pureReport.asnNumber,
                asnOrg: pureReport.asnOrg,
                isSplitFromReference: alternateIP != nil))
        } else if let purePage {
            evidences.append(ProviderEvidenceItem(
                sourceName: "IPPure",
                observedIP: nil,
                countryCode: nil,
                ipType: nil,
                scoreText: nil,
                ipOrigin: .unknown,
                riskFlags: [],
                riskFlagCoverage: .unchecked,
                asnNumber: nil,
                asnOrg: nil,
                httpFailureStatus: purePage.status))
        }

        if let queryReport = queryV4Report ?? queryV6Report {
            evidences.append(ProviderEvidenceItem(
                sourceName: "IPQuery",
                observedIP: queryReport.primaryIP,
                countryCode: queryReport.countryCode,
                ipType: queryReport.ipType,
                scoreText: queryReport.fraudScore.map { "\($0)/100" },
                ipOrigin: .unknown,
                riskFlags: queryReport.riskFlags,
                riskFlagCoverage: queryReport.riskFlagCoverage,
                asnNumber: queryReport.asnNumber,
                asnOrg: queryReport.asnOrg))
        }

        if let whoIsEvidence {
            evidences.append(whoIsEvidence)
        }

        // Only compare providers that evaluated the SAME normalized IP so split-egress or IPv4-vs-IPv6
        // differences are never mislabeled as provider conflicts.
        let typeConflict = Self.detectTypeConflict(evidences: evidences, forIP: primaryTarget)
        let geoConflict = Self.detectGeoProviderConflict(evidences: evidences, forIP: primaryTarget)
        let rirMismatch = Self.detectRIRBroadcastMismatch(
            evidences: evidences,
            forIP: primaryTarget,
            rirCountry: ripeInfo?.rirCountry)

        let dualStack: DualStackComparison?
        if resolvedIPv4 != nil || resolvedIPv6 != nil {
            let v4Pure = (pureReport != nil && pureReport?.primaryIP == resolvedIPv4) ? pureReport : nil
            let v6Pure = (pureReport != nil && pureReport?.primaryIP == resolvedIPv6) ? pureReport : nil
            let v4WhoIs = whoIsEvidence?.observedIP == resolvedIPv4 ? whoIsEvidence : nil
            let v6WhoIs = whoIsEvidence?.observedIP == resolvedIPv6 ? whoIsEvidence : nil
            dualStack = DualStackComparison(
                ipv4: resolvedIPv4,
                ipv4Country: v4Pure?.countryCode ?? queryV4Report?.countryCode ?? v4WhoIs?.countryCode,
                ipv4ASN: v4Pure?.asnNumber ?? queryV4Report?.asnNumber ?? v4WhoIs?.asnNumber,
                ipv4Type: Self.preferredType(v4Pure?.ipType, queryV4Report?.ipType, v4WhoIs?.ipType),
                ipv6: resolvedIPv6,
                ipv6Country: v6Pure?.countryCode ?? queryV6Report?.countryCode ?? v6WhoIs?.countryCode,
                ipv6ASN: v6Pure?.asnNumber ?? queryV6Report?.asnNumber ?? v6WhoIs?.asnNumber,
                ipv6Type: Self.preferredType(v6Pure?.ipType, queryV6Report?.ipType, v6WhoIs?.ipType))
        } else {
            dualStack = nil
        }

        return .success(NodeDeepInspectionReport(
            nodeName: nodeName,
            inspectedAt: Date(),
            primaryIPv4: resolvedIPv4,
            primaryIPv6: resolvedIPv6,
            alternateEgressIP: alternateIP,
            providerEvidences: evidences,
            hasTypeConflict: typeConflict,
            hasGeoProviderConflict: geoConflict,
            rirBroadcastCountryMismatch: rirMismatch,
            ripestat: ripeInfo,
            ptrHostname: ptrHost,
            dualStack: dualStack,
            stability: nil))
    }

    /// Ownership verification reused by the batch pipeline after the exit profile resolves an IP.
    static func inspectOwnership(
        nodeName: String,
        profile: NodeIPQualityReport,
        proxy: URL,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage = BatchIPQualityProbe.defaultFetch) async -> NodeDeepInspectionReport?
    {
        guard let canonicalPrimary = BatchIPQualityProbe.canonicalIP(profile.primaryIP) else { return nil }
        let resolvedIPv4: String? = profile.ipv4.flatMap(BatchIPQualityProbe.canonicalIP)
            ?? (BatchIPQualityProbe.validIPv4(canonicalPrimary) ? canonicalPrimary : nil)
        let resolvedIPv6: String? = profile.ipv6.flatMap(BatchIPQualityProbe.canonicalIP)
            ?? (BatchIPQualityProbe.validIPv6(canonicalPrimary) ? canonicalPrimary : nil)
        let primaryTarget = resolvedIPv4 ?? resolvedIPv6 ?? canonicalPrimary
        let alternateIP = profile.alternateEgressIP
        let profileIsV4 = resolvedIPv4 == canonicalPrimary
        let profileIsV6 = resolvedIPv6 == canonicalPrimary

        async let v4QueryTask = Self.ipQueryEvidence(
            ip: resolvedIPv4,
            profile: profile,
            profileCanonicalIP: canonicalPrimary,
            proxy: proxy,
            coordinator: coordinator,
            fetch: fetch)
        async let v6QueryTask = Self.ipQueryEvidence(
            ip: resolvedIPv6,
            profile: profile,
            profileCanonicalIP: canonicalPrimary,
            proxy: proxy,
            coordinator: coordinator,
            fetch: fetch)
        async let whoIsTask = Self.ipWhoIsEvidence(
            ip: primaryTarget,
            proxy: proxy,
            coordinator: coordinator,
            fetch: fetch)
        async let ripeTask = Self.ripeEvidence(
            ip: primaryTarget,
            proxy: proxy,
            coordinator: coordinator,
            fetch: fetch)
        async let ptrTask = Self.ptrEvidence(
            ip: primaryTarget,
            proxy: proxy,
            coordinator: coordinator,
            fetch: fetch)

        let v4QueryReport = await v4QueryTask
        let v6QueryReport = await v6QueryTask
        let whoIsEvidence = await whoIsTask
        let ripeInfo = await ripeTask
        let ptrHost = await ptrTask

        var evidences: [ProviderEvidenceItem] = []
        if profile.source == .ipPure {
            evidences.append(Self.evidenceItem(
                from: profile,
                sourceName: "IPPure",
                isSplitFromReference: alternateIP != nil))
        } else {
            if let status = profile.primaryHTTPStatus, status != 200 {
                evidences.append(ProviderEvidenceItem(
                    sourceName: "IPPure",
                    observedIP: nil,
                    countryCode: nil,
                    ipType: nil,
                    scoreText: nil,
                    ipOrigin: .unknown,
                    riskFlags: [],
                    riskFlagCoverage: .unchecked,
                    asnNumber: nil,
                    asnOrg: nil,
                    httpFailureStatus: status))
            }
            evidences.append(Self.evidenceItem(
                from: profile,
                sourceName: "IPQuery",
                isSplitFromReference: false))
        }
        if let queryReport = v4QueryReport ?? v6QueryReport {
            let isProfileEvidence = profile.source == .ipQuery
                && BatchIPQualityProbe.canonicalIP(queryReport.primaryIP) == canonicalPrimary
            if !isProfileEvidence {
                evidences.append(Self.evidenceItem(
                    from: queryReport,
                    sourceName: "IPQuery",
                    isSplitFromReference: false))
            }
        }
        if let whoIsEvidence {
            evidences.append(whoIsEvidence)
        }

        let typeConflict = Self.detectTypeConflict(evidences: evidences, forIP: primaryTarget)
        let geoConflict = Self.detectGeoProviderConflict(evidences: evidences, forIP: primaryTarget)
        let rirMismatch = Self.detectRIRBroadcastMismatch(
            evidences: evidences,
            forIP: primaryTarget,
            rirCountry: ripeInfo?.rirCountry)

        let dualStack: DualStackComparison?
        if resolvedIPv4 != nil || resolvedIPv6 != nil {
            let v4Pure = profile.source == .ipPure && profileIsV4 ? profile : nil
            let v6Pure = profile.source == .ipPure && profileIsV6 ? profile : nil
            let v4WhoIs = whoIsEvidence?.observedIP.flatMap(BatchIPQualityProbe.canonicalIP) == resolvedIPv4
                ? whoIsEvidence : nil
            let v6WhoIs = whoIsEvidence?.observedIP.flatMap(BatchIPQualityProbe.canonicalIP) == resolvedIPv6
                ? whoIsEvidence : nil
            dualStack = DualStackComparison(
                ipv4: resolvedIPv4,
                ipv4Country: v4Pure?.countryCode ?? v4QueryReport?.countryCode ?? v4WhoIs?.countryCode,
                ipv4ASN: v4Pure?.asnNumber ?? v4QueryReport?.asnNumber ?? v4WhoIs?.asnNumber,
                ipv4Type: Self.preferredType(v4Pure?.ipType, v4QueryReport?.ipType, v4WhoIs?.ipType),
                ipv6: resolvedIPv6,
                ipv6Country: v6Pure?.countryCode ?? v6QueryReport?.countryCode ?? v6WhoIs?.countryCode,
                ipv6ASN: v6Pure?.asnNumber ?? v6QueryReport?.asnNumber ?? v6WhoIs?.asnNumber,
                ipv6Type: Self.preferredType(v6Pure?.ipType, v6QueryReport?.ipType, v6WhoIs?.ipType))
        } else {
            dualStack = nil
        }

        return NodeDeepInspectionReport(
            nodeName: nodeName,
            inspectedAt: Date(),
            primaryIPv4: resolvedIPv4,
            primaryIPv6: resolvedIPv6,
            alternateEgressIP: alternateIP,
            providerEvidences: evidences,
            hasTypeConflict: typeConflict,
            hasGeoProviderConflict: geoConflict,
            rirBroadcastCountryMismatch: rirMismatch,
            ripestat: ripeInfo,
            ptrHostname: ptrHost,
            dualStack: dualStack,
            stability: nil)
    }

    private static func evidenceItem(
        from report: NodeIPQualityReport,
        sourceName: String,
        isSplitFromReference: Bool) -> ProviderEvidenceItem
    {
        ProviderEvidenceItem(
            sourceName: sourceName,
            observedIP: report.primaryIP,
            countryCode: report.countryCode,
            ipType: report.ipType,
            scoreText: report.fraudScore.map { "\($0)/100" },
            ipOrigin: report.ipOrigin,
            riskFlags: report.riskFlags,
            riskFlagCoverage: report.riskFlagCoverage,
            asnNumber: report.asnNumber,
            asnOrg: report.asnOrg,
            isSplitFromReference: isSplitFromReference)
    }

    private static func ipQueryEvidence(
        ip: String?,
        profile: NodeIPQualityReport,
        profileCanonicalIP: String,
        proxy: URL,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage) async -> NodeIPQualityReport?
    {
        guard let ip, let canonical = BatchIPQualityProbe.canonicalIP(ip) else { return nil }
        if profile.source == .ipQuery, profileCanonicalIP == canonical {
            return profile
        }
        if let cached = await coordinator.cachedIPQueryEvidence(for: canonical) {
            return cached
        }
        let result = await coordinator.coalesceIPQuery(for: canonical, cache: nil) {
            let result = await BatchIPQualityProbe.probeFallbackIPQuery(
                proxy: proxy,
                targetIP: canonical,
                fallbackReason: nil,
                coordinator: coordinator,
                fetch: fetch)
            // Store before releasing in-flight waiters so late arrivals reuse the cached evidence.
            if case let .success(report) = result {
                await coordinator.storeIPQueryEvidence(report)
            }
            return result
        }
        guard case let .success(report) = result else { return nil }
        return report
    }

    private static func ipWhoIsEvidence(
        ip: String,
        proxy: URL,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage) async -> ProviderEvidenceItem?
    {
        if let cached = await coordinator.cachedIPWhoIsEvidence(for: ip) {
            return cached
        }
        return await coordinator.coalesceIPWhoIsEvidence(for: ip) {
            let evidence = await BatchIPQualityProbe.fetchIPWhoIsEvidence(
                for: ip,
                proxy: proxy,
                coordinator: coordinator,
                fetch: fetch)
            if let evidence {
                await coordinator.storeIPWhoIsEvidence(evidence, for: ip)
            }
            return evidence
        }
    }

    private static func ripeEvidence(
        ip: String,
        proxy: URL,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage) async -> RIPEstatOwnershipInfo?
    {
        if let cached = await coordinator.cachedRIPEstat(for: ip) {
            return cached
        }
        return await coordinator.coalesceRIPEstat(for: ip) {
            let info = await Self.fetchRIPEstatRateLimited(
                ip: ip,
                proxy: proxy,
                coordinator: coordinator,
                fetch: fetch)
            if let info {
                await coordinator.storeRIPEstat(info, for: ip)
            }
            return info
        }
    }

    private static func ptrEvidence(
        ip: String,
        proxy: URL,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage) async -> String?
    {
        if let cached = await coordinator.cachedPTR(for: ip) {
            return cached
        }
        guard let arpaName = Self.reversePTRDomain(for: ip) else { return nil }
        return await coordinator.coalescePTR(for: ip) {
            let hostname = await Self.fetchPTRRateLimited(
                arpaName: arpaName,
                proxy: proxy,
                coordinator: coordinator,
                fetch: fetch)
            if let hostname {
                await coordinator.storePTR(hostname, for: ip)
            }
            return hostname
        }
    }

    private static func fetchPageRateLimited(
        proxy: URL,
        url: String,
        source: BatchIPQualityRateLimitSource,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage) async -> GeminiPage?
    {
        guard !Task.isCancelled else { return nil }
        if await coordinator.isCoolingDown(source) { return nil }
        guard let page = try? await fetch(proxy, url, self.requestTimeoutSeconds) else { return nil }
        if page.status == 429 || (page.status == 503 && page.retryAfterSeconds != nil) {
            await coordinator.recordRateLimit(for: source, retryAfterSeconds: page.retryAfterSeconds)
            return nil
        }
        return page
    }

    private static func fetchRIPEstatRateLimited(
        ip: String,
        proxy: URL,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage) async -> RIPEstatOwnershipInfo?
    {
        guard let canonicalIP = BatchIPQualityProbe.canonicalIP(ip) else { return nil }
        async let netPageTask = Self.fetchPageRateLimited(
            proxy: proxy,
            url: Self.ripeNetworkInfoURL(for: canonicalIP),
            source: .ripeStat,
            coordinator: coordinator,
            fetch: fetch)
        async let rirPageTask = Self.fetchPageRateLimited(
            proxy: proxy,
            url: Self.ripeRIRCountryURL(for: canonicalIP),
            source: .ripeStat,
            coordinator: coordinator,
            fetch: fetch)

        let netPage = await netPageTask
        let rirPage = await rirPageTask
        let netInfo = netPage.flatMap { page in
            page.status == 200 ? Self.parseRIPENetworkInfo(Data(page.html.utf8)) : nil
        }
        let rirInfo = rirPage.flatMap { page in
            page.status == 200 ? Self.parseRIPERIRCountry(Data(page.html.utf8)) : nil
        }
        let validatedPrefix = netInfo?.prefix.flatMap { Self.isValidCIDROrIP($0) ? $0 : nil }
        let overviewTarget = validatedPrefix ?? canonicalIP
        let overviewPage = await Self.fetchPageRateLimited(
            proxy: proxy,
            url: Self.ripePrefixOverviewURL(for: overviewTarget),
            source: .ripeStat,
            coordinator: coordinator,
            fetch: fetch)
        let overview = overviewPage.flatMap { page in
            page.status == 200 ? Self.parseRIPEPrefixOverview(Data(page.html.utf8)) : nil
        }
        let prefix = overview?.prefix.flatMap({ Self.isValidCIDROrIP($0) ? $0 : nil }) ?? validatedPrefix
        var asns = overview?.asns ?? []
        for asn in netInfo?.asns ?? [] where !asns.contains(asn) {
            asns.append(asn)
        }
        let holder = overview?.holder
        let rirCountry = rirInfo?.country
        let rir = rirInfo?.rir
        guard prefix != nil || !asns.isEmpty || rirCountry != nil else { return nil }
        return RIPEstatOwnershipInfo(
            ip: canonicalIP,
            announcedPrefix: prefix,
            originASNs: asns,
            holder: holder,
            rirCountry: rirCountry,
            rir: rir)
    }

    private static func fetchPTRRateLimited(
        arpaName: String,
        proxy: URL,
        coordinator: BatchIPQualityFetchCoordinator,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage) async -> String?
    {
        guard let page = await Self.fetchPageRateLimited(
            proxy: proxy,
            url: Self.dnsGooglePTRURL(for: arpaName),
            source: .dnsGoogle,
            coordinator: coordinator,
            fetch: fetch),
            page.status == 200
        else { return nil }
        return Self.parseDNSGooglePTR(Data(page.html.utf8))
    }

    static func sampleStabilityOverProxy(
        proxy: URL,
        includeIPv6: Bool,
        samples: Int = stabilitySampleCount,
        intervalMilliseconds: Int = stabilityIntervalMilliseconds,
        knownMetadata: [String: ExitStabilityIPMetadata] = [:],
        fetchIPQueryMetadata: Bool = true,
        failOnProxyError: Bool = true,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage = BatchIPQualityProbe.defaultFetch) async -> Result<ExitStabilityReport, Error>
    {
        let sampleCount = max(1, samples)
        var observations: [ExitStabilityObservation] = []
        var metaByIP: [String: (country: String?, asn: String?)] = [:]
        for (ip, metadata) in knownMetadata {
            guard let canonical = BatchIPQualityProbe.canonicalIP(ip) else { continue }
            metaByIP[canonical] = (metadata.countryCode, metadata.asnNumber)
        }

        for index in 1...sampleCount {
            if Task.isCancelled { return .failure(CancellationError()) }
            async let v4Task = Self.fetchEchoResult(proxy: proxy, url: BatchIPQualityProbe.ipv4EchoURL, expectIPv6: false, fetch: fetch)
            async let v6Task: Result<String?, NodeDeepInspectionError> = includeIPv6
                ? Self.fetchEchoResult(proxy: proxy, url: BatchIPQualityProbe.ipv6EchoURL, expectIPv6: true, fetch: fetch)
                : .success(nil)
            let v4Result = await v4Task
            let v6Result = await v6Task
            if Task.isCancelled { return .failure(CancellationError()) }
            if failOnProxyError {
                if case let .failure(err) = v4Result, err == .proxyUnavailable || err == .proxyAuthRequired {
                    return .failure(err)
                }
                if case let .failure(err) = v6Result, err == .proxyUnavailable || err == .proxyAuthRequired {
                    return .failure(err)
                }
            }
            let v4: String? = if case let .success(ip) = v4Result { ip } else { nil }
            let v6: String? = if case let .success(ip) = v6Result { ip } else { nil }
            let keyIP = v4 ?? v6
            let canonicalKey = keyIP.flatMap(BatchIPQualityProbe.canonicalIP) ?? keyIP
            var country: String?
            var asn: String?
            if let canonicalKey {
                if let cached = metaByIP[canonicalKey] {
                    country = cached.country
                    asn = cached.asn
                } else if fetchIPQueryMetadata,
                          let page = await Self.fetchQuiet(proxy: proxy, url: BatchIPQualityProbe.ipQueryURL(for: canonicalKey), fetch: fetch),
                          page.status == 200,
                          let parsed = BatchIPQualityProbe.parseIPQuery(Data(page.html.utf8), expectedIP: canonicalKey)
                {
                    country = parsed.countryCode
                    asn = parsed.asnNumber
                    metaByIP[canonicalKey] = (country, asn)
                }
            }
            observations.append(ExitStabilityObservation(
                sampleIndex: index,
                ipv4: v4,
                ipv6: v6,
                countryCode: country,
                asnNumber: asn))
            if index < sampleCount, intervalMilliseconds > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(intervalMilliseconds))
                } catch {
                    return .failure(CancellationError())
                }
            }
        }
        return .success(ExitStabilityReport(sampledAt: Date(), samples: observations))
    }

    /// Metadata already resolved by the exit profile, reused by batch stability sampling to avoid extra IPQuery lookups.
    static func stabilityMetadata(from profile: NodeIPQualityReport) -> [String: ExitStabilityIPMetadata] {
        guard let canonical = BatchIPQualityProbe.canonicalIP(profile.primaryIP) else { return [:] }
        return [
            canonical: ExitStabilityIPMetadata(
                countryCode: profile.countryCode,
                asnNumber: profile.asnNumber),
        ]
    }

    /// Fills missing country/ASN on stability samples from ownership evidence (including IPv6 metadata)
    /// without issuing additional network requests.
    static func enrichStability(
        _ stability: ExitStabilityReport,
        using inspection: NodeDeepInspectionReport) -> ExitStabilityReport
    {
        var metadata: [String: ExitStabilityIPMetadata] = [:]
        func merge(ip: String?, country: String?, asn: String?) {
            guard let ip, let canonical = BatchIPQualityProbe.canonicalIP(ip) else { return }
            let existing = metadata[canonical]
            let merged = ExitStabilityIPMetadata(
                countryCode: existing?.countryCode ?? country,
                asnNumber: existing?.asnNumber ?? asn)
            if merged.countryCode != nil || merged.asnNumber != nil {
                metadata[canonical] = merged
            }
        }
        if let dual = inspection.dualStack {
            merge(ip: dual.ipv4, country: dual.ipv4Country, asn: dual.ipv4ASN)
            merge(ip: dual.ipv6, country: dual.ipv6Country, asn: dual.ipv6ASN)
        }
        for evidence in inspection.providerEvidences {
            merge(ip: evidence.observedIP, country: evidence.countryCode, asn: evidence.asnNumber)
        }
        let samples = stability.samples.map { sample -> ExitStabilityObservation in
            let v4 = sample.ipv4.flatMap { BatchIPQualityProbe.canonicalIP($0) }
            let v6 = sample.ipv6.flatMap { BatchIPQualityProbe.canonicalIP($0) }
            let meta = v4.flatMap { metadata[$0] } ?? v6.flatMap { metadata[$0] }
            return ExitStabilityObservation(
                sampleIndex: sample.sampleIndex,
                ipv4: sample.ipv4,
                ipv6: sample.ipv6,
                countryCode: sample.countryCode ?? meta?.countryCode,
                asnNumber: sample.asnNumber ?? meta?.asnNumber)
        }
        return ExitStabilityReport(sampledAt: stability.sampledAt, samples: samples)
    }

    // MARK: - RIPEstat, ipwho.is & PTR Parsers

    static func isValidCIDROrIP(_ raw: String) -> Bool {
        let trimmed = raw.trimmed
        guard !trimmed.isEmpty, !trimmed.utf8.contains(0) else { return false }
        if BatchIPQualityProbe.canonicalIP(trimmed) != nil { return true }
        let parts = trimmed.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              let prefixLen = Int(parts[1]),
              let canonical = BatchIPQualityProbe.canonicalIP(String(parts[0]).trimmed)
        else { return false }
        if BatchIPQualityProbe.validIPv4(canonical) { return (0...32).contains(prefixLen) }
        if BatchIPQualityProbe.validIPv6(canonical) { return (0...128).contains(prefixLen) }
        return false
    }

    static func fetchRIPEstat(
        ip: String,
        proxy: URL,
        fetch: @escaping @Sendable (URL, String, Int) async throws -> GeminiPage) async -> RIPEstatOwnershipInfo?
    {
        guard let canonicalIP = BatchIPQualityProbe.canonicalIP(ip) else { return nil }
        async let netPageTask = Self.fetchQuiet(proxy: proxy, url: Self.ripeNetworkInfoURL(for: canonicalIP), fetch: fetch)
        async let rirPageTask = Self.fetchQuiet(proxy: proxy, url: Self.ripeRIRCountryURL(for: canonicalIP), fetch: fetch)

        let netPage = await netPageTask
        let rirPage = await rirPageTask

        let netInfo = netPage.flatMap { page in
            page.status == 200 ? Self.parseRIPENetworkInfo(Data(page.html.utf8)) : nil
        }
        let rirInfo = rirPage.flatMap { page in
            page.status == 200 ? Self.parseRIPERIRCountry(Data(page.html.utf8)) : nil
        }

        let validatedPrefix = netInfo?.prefix.flatMap { Self.isValidCIDROrIP($0) ? $0 : nil }
        let overviewTarget = validatedPrefix ?? canonicalIP
        let overviewPage = await Self.fetchQuiet(proxy: proxy, url: Self.ripePrefixOverviewURL(for: overviewTarget), fetch: fetch)
        let overview = overviewPage.flatMap { page in
            page.status == 200 ? Self.parseRIPEPrefixOverview(Data(page.html.utf8)) : nil
        }

        let prefix = overview?.prefix.flatMap({ Self.isValidCIDROrIP($0) ? $0 : nil }) ?? validatedPrefix
        var asns = overview?.asns ?? []
        for asn in netInfo?.asns ?? [] where !asns.contains(asn) {
            asns.append(asn)
        }
        let holder = overview?.holder
        let rirCountry = rirInfo?.country
        let rir = rirInfo?.rir

        guard prefix != nil || !asns.isEmpty || rirCountry != nil else { return nil }
        return RIPEstatOwnershipInfo(
            ip: canonicalIP,
            announcedPrefix: prefix,
            originASNs: asns,
            holder: holder,
            rirCountry: rirCountry,
            rir: rir)
    }

    static func parseRIPENetworkInfo(_ data: Data) -> (prefix: String?, asns: [String])? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any]
        else { return nil }
        let prefix = (payload["prefix"] as? String)?.trimmedNonEmpty
        let rawASNs = payload["asns"] as? [Any] ?? []
        var asns: [String] = []
        for raw in rawASNs {
            if let tag = EgressIPIntelligence.asnTag(raw), !asns.contains(tag) {
                asns.append(tag)
            }
        }
        guard prefix != nil || !asns.isEmpty else { return nil }
        return (prefix, asns)
    }

    static func parseRIPEPrefixOverview(_ data: Data) -> (prefix: String?, asns: [String], holder: String?)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any]
        else { return nil }
        let prefix = (payload["resource"] as? String)?.trimmedNonEmpty
        let rawASNs = payload["asns"] as? [[String: Any]] ?? []
        var asns: [String] = []
        var holder: String?
        for entry in rawASNs {
            if let tag = EgressIPIntelligence.asnTag(entry["asn"]), !asns.contains(tag) {
                asns.append(tag)
            }
            if holder == nil {
                holder = (entry["holder"] as? String)?.trimmedNonEmpty
            }
        }
        guard prefix != nil || !asns.isEmpty || holder != nil else { return nil }
        return (prefix, asns, holder)
    }

    static func parseRIPERIRCountry(_ data: Data) -> (country: String?, rir: String?)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any]
        else { return nil }
        let records = payload["located_resources"] as? [[String: Any]] ?? []
        for record in records {
            if let country = EgressIPIntelligence.country(record["location"]) {
                let rir = (payload["rir"] as? String)?.trimmedNonEmpty?.uppercased()
                    ?? (record["rir"] as? String)?.trimmedNonEmpty?.uppercased()
                return (country, rir)
            }
        }
        return nil
    }

    static func parseIPWhoIsEvidence(_ data: Data, expectedIP: String) -> ProviderEvidenceItem? {
        guard data.count <= 256 * 1024,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              EgressIPIntelligence.strictBool(object["success"]) == true,
              let candidateIP = (object["ip"] as? String)?.trimmedNonEmpty,
              let rawIP = BatchIPQualityProbe.canonicalIP(candidateIP),
              let canonicalExpected = BatchIPQualityProbe.canonicalIP(expectedIP),
              rawIP == canonicalExpected
        else { return nil }
        let connection = object["connection"] as? [String: Any] ?? [:]
        let ipType = EgressIPIntelligence.connectionType(connection["type"]) ?? .unknown
        let asn = EgressIPIntelligence.asnTag(connection["asn"])
        let org = (connection["org"] as? String)?.trimmedNonEmpty ?? (connection["isp"] as? String)?.trimmedNonEmpty
        let country = EgressIPIntelligence.country(object["country_code"])
        return ProviderEvidenceItem(
            sourceName: "ipwho.is",
            observedIP: rawIP,
            countryCode: country,
            ipType: ipType,
            scoreText: nil,
            ipOrigin: .unknown,
            riskFlags: ipType == .hosting ? [.datacenter] : [],
            riskFlagCoverage: .unchecked,
            asnNumber: asn,
            asnOrg: org)
    }

    static func reversePTRDomain(for ip: String) -> String? {
        guard !ip.utf8.contains(0) else { return nil }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, ip, &ipv4) == 1 {
            let bytes = withUnsafeBytes(of: &ipv4.s_addr) { Array($0) }
            guard bytes.count == 4 else { return nil }
            return "\(bytes[3]).\(bytes[2]).\(bytes[1]).\(bytes[0]).in-addr.arpa"
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, ip, &ipv6) == 1 {
            let bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
            guard bytes.count == 16 else { return nil }
            var nibbles: [String] = []
            for byte in bytes.reversed() {
                nibbles.append(String(byte & 0x0F, radix: 16))
                nibbles.append(String((byte >> 4) & 0x0F, radix: 16))
            }
            return nibbles.joined(separator: ".") + ".ip6.arpa"
        }
        return nil
    }

    static func parseDNSGooglePTR(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["Status"] as? Int) == 0,
              let answers = root["Answer"] as? [[String: Any]]
        else { return nil }
        for answer in answers where (answer["type"] as? Int) == 12 {
            if let raw = (answer["data"] as? String)?.trimmedNonEmpty {
                return raw.hasSuffix(".") ? String(raw.dropLast()) : raw
            }
        }
        return nil
    }

    // MARK: - Conflict & Helpers

    static func detectTypeConflict(evidences: [ProviderEvidenceItem], forIP targetIP: String? = nil) -> Bool {
        let canonicalTarget = targetIP.flatMap(BatchIPQualityProbe.canonicalIP)
        let scoped = evidences.filter { item in
            guard let canonicalTarget else { return true }
            return item.observedIP.flatMap(BatchIPQualityProbe.canonicalIP) == canonicalTarget
        }
        let relevant = scoped.compactMap(\.ipType).filter { $0 != .unknown }
        guard relevant.count >= 2 else { return false }
        let hasHosting = relevant.contains(.hosting)
        let hasConsumer = relevant.contains(.residential) || relevant.contains(.mobile)
        if hasHosting && hasConsumer { return true }
        let hasBusiness = relevant.contains(.business)
        if hasBusiness && relevant.contains(.residential) { return true }
        return false
    }

    static func detectGeoProviderConflict(evidences: [ProviderEvidenceItem], forIP targetIP: String? = nil) -> Bool {
        let canonicalTarget = targetIP.flatMap(BatchIPQualityProbe.canonicalIP)
        let scoped = evidences.filter { item in
            guard let canonicalTarget else { return true }
            return item.observedIP.flatMap(BatchIPQualityProbe.canonicalIP) == canonicalTarget
        }
        let geoCountries = Set(scoped.compactMap(\.countryCode))
        return geoCountries.count > 1
    }

    static func detectRIRBroadcastMismatch(
        evidences: [ProviderEvidenceItem],
        forIP targetIP: String? = nil,
        rirCountry: String?) -> RIRBroadcastCountryMismatch?
    {
        let canonicalTarget = targetIP.flatMap(BatchIPQualityProbe.canonicalIP)
        let scoped = evidences.filter { item in
            guard let canonicalTarget else { return true }
            return item.observedIP.flatMap(BatchIPQualityProbe.canonicalIP) == canonicalTarget
        }
        let geoCountries = Set(scoped.compactMap(\.countryCode))
        guard geoCountries.count == 1, let geo = geoCountries.first, let rirCountry, rirCountry != geo else {
            return nil
        }
        return RIRBroadcastCountryMismatch(rirCountry: rirCountry, geoCountry: geo)
    }

    private static func preferredType(_ first: EgressIPType?, _ second: EgressIPType?, _ third: EgressIPType?) -> EgressIPType {
        for candidate in [first, second, third] {
            if let candidate, candidate != .unknown { return candidate }
        }
        return .unknown
    }

    private static func fetchEchoResult(
        proxy: URL,
        url: String,
        expectIPv6: Bool,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> Result<String?, NodeDeepInspectionError>
    {
        switch await Self.fetchChecked(proxy: proxy, url: url, fetch: fetch) {
        case let .failure(err):
            return .failure(err)
        case let .success(page):
            guard page.status == 200,
                  let ip = BatchIPQualityProbe.parseEchoIP(Data(page.html.utf8))
            else { return .success(nil) }
            let valid = expectIPv6 ? BatchIPQualityProbe.validIPv6(ip) : BatchIPQualityProbe.validIPv4(ip)
            return .success(valid ? ip : nil)
        }
    }

    private static func fetchChecked(
        proxy: URL,
        url: String,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> Result<GeminiPage, NodeDeepInspectionError>
    {
        guard !Task.isCancelled else { return .failure(.noEgressObserved) }
        do {
            let page = try await fetch(proxy, url, self.requestTimeoutSeconds)
            return .success(page)
        } catch URLError.cannotConnectToHost {
            return .failure(.proxyUnavailable)
        } catch URLError.userAuthenticationRequired {
            return .failure(.proxyAuthRequired)
        } catch {
            return .failure(.noEgressObserved)
        }
    }

    private static func fetchPTR(
        arpaName: String,
        proxy: URL,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> String?
    {
        guard let page = await Self.fetchQuiet(proxy: proxy, url: Self.dnsGooglePTRURL(for: arpaName), fetch: fetch),
              page.status == 200
        else { return nil }
        return Self.parseDNSGooglePTR(Data(page.html.utf8))
    }

    private static func fetchQuiet(
        proxy: URL,
        url: String,
        fetch: @Sendable (URL, String, Int) async throws -> GeminiPage) async -> GeminiPage?
    {
        guard !Task.isCancelled else { return nil }
        return try? await fetch(proxy, url, self.requestTimeoutSeconds)
    }
}
