import CryptoKit
import Foundation

// MARK: - Input sanitizer and fingerprint

enum AIAdvisorInputSanitizer {
    static let maxUserHintLength = 500

    static func sanitizeUserHint(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var scalars: [Unicode.Scalar] = []
        scalars.reserveCapacity(trimmed.unicodeScalars.count)
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) { continue }
            if Self.isBidiControl(scalar) { continue }
            scalars.append(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(Self.maxUserHintLength))
    }

    /// Hidden custom text is only sent/contextualized when the custom scenario is selected.
    static func effectiveUserHint(_ raw: String, scenario: AIAdvisorScenario) -> String {
        scenario == .custom ? Self.sanitizeUserHint(raw) : ""
    }

    private static func isBidiControl(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
            return true
        default:
            return false
        }
    }
}

enum AIAdvisorDataFingerprint {
    static func contextFingerprint(scenario: AIAdvisorScenario, userHint: String, redacted: Bool) -> String {
        let sanitized = AIAdvisorInputSanitizer.effectiveUserHint(userHint, scenario: scenario)
        return self.sha256Hex("context|\(scenario.rawValue)|\(redacted)|\(sanitized)")
    }

    static func compute(
        items: [BatchIPQualityNodeItem],
        targetChecks: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]],
        deepInspections: [String: NodeDeepInspectionReport],
        routeVerifications: [PostSwitchRouteVerificationKey: PostSwitchRouteVerification],
        latencies: [String: Int]) -> String
    {
        var lines: [String] = []
        for item in items.sorted(by: { $0.nodeName < $1.nodeName }) {
            lines.append("node|\(item.nodeName)|\(item.orderIndex)|\(statusToken(item.status))")
        }
        for nodeName in targetChecks.keys.sorted() {
            guard let checks = targetChecks[nodeName] else { continue }
            for target in BatchAIUnlockTarget.allCases {
                guard let record = checks[target] else { continue }
                lines.append([
                    "target",
                    nodeName,
                    target.rawValue,
                    record.summaryToken,
                    record.observedIP ?? "-",
                    timestamp(record.checkedAt),
                ].joined(separator: "|"))
            }
        }
        for nodeName in deepInspections.keys.sorted() {
            guard let report = deepInspections[nodeName] else { continue }
            var parts: [String] = [
                "inspect",
                nodeName,
                timestamp(report.inspectedAt),
                report.primaryIPv4 ?? "-",
                report.primaryIPv6 ?? "-",
                report.alternateEgressIP ?? "-",
                "\(report.hasTypeConflict)",
                "\(report.hasGeoProviderConflict)",
                report.rirBroadcastCountryMismatch.map { "\($0.rirCountry)->\($0.geoCountry)" } ?? "-",
            ]
            if let ripe = report.ripestat {
                parts.append([
                    "ripe",
                    ripe.announcedPrefix ?? "-",
                    ripe.originASNs.joined(separator: ","),
                    ripe.rirCountry ?? "-",
                    ripe.rir ?? "-",
                ].joined(separator: ":"))
            }
            if let dual = report.dualStack {
                parts.append([
                    "dual",
                    dual.ipv4 ?? "-",
                    dual.ipv4Country ?? "-",
                    dual.ipv4ASN ?? "-",
                    dual.ipv4Type.rawValue,
                    dual.ipv6 ?? "-",
                    dual.ipv6Country ?? "-",
                    dual.ipv6ASN ?? "-",
                    dual.ipv6Type.rawValue,
                    dual.verdict.rawValue,
                ].joined(separator: ":"))
            }
            if let stability = report.stability {
                var stabilityParts = [
                    "stability",
                    timestamp(stability.sampledAt),
                    stability.verdict.rawValue,
                ]
                for sample in stability.samples {
                    stabilityParts.append([
                        String(sample.sampleIndex),
                        sample.ipv4 ?? "-",
                        sample.ipv6 ?? "-",
                        sample.countryCode ?? "-",
                        sample.asnNumber ?? "-",
                    ].joined(separator: ":"))
                }
                parts.append(stabilityParts.joined(separator: ";"))
            }
            for evidence in report.providerEvidences {
                parts.append([
                    "evidence",
                    evidence.sourceName,
                    evidence.observedIP ?? "-",
                    evidence.countryCode ?? "-",
                    evidence.ipType?.rawValue ?? "-",
                    evidence.scoreText ?? "-",
                    evidence.riskFlags.map(\.rawValue).joined(separator: ","),
                    evidence.riskFlagCoverage.rawValue,
                    String(evidence.httpFailureStatus ?? -1),
                ].joined(separator: ":"))
            }
            lines.append(parts.joined(separator: "|"))
        }
        for key in routeVerifications.keys.sorted(by: {
            ($0.group, $0.nodeName, $0.domain) < ($1.group, $1.nodeName, $1.domain)
        }) {
            guard let verification = routeVerifications[key] else { continue }
            lines.append([
                "route",
                verification.group,
                verification.expectedNode,
                verification.domain,
                verification.redactedSummaryToken,
                timestamp(verification.verifiedAt),
            ].joined(separator: "|"))
        }
        for nodeName in latencies.keys.sorted() {
            guard let latency = latencies[nodeName], latency > 0 else { continue }
            lines.append("latency|\(nodeName)|\(latency)")
        }
        return self.sha256Hex(lines.joined(separator: "\n"))
    }

    private static func timestamp(_ date: Date) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), date.timeIntervalSince1970)
    }

    private static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func statusToken(_ status: BatchIPQualityStatus) -> String {
        switch status {
        case .pending:
            return "pending"
        case .checking:
            return "checking"
        case let .completed(report, _):
            let fields: [String] = [
                "completed",
                report.primaryIP,
                report.ipv4 ?? "-",
                report.ipv6 ?? "-",
                report.alternateEgressIP ?? "-",
                report.countryCode ?? "-",
                report.asnNumber ?? "-",
                report.fraudScore.map(String.init) ?? "-",
                report.purityTier.rawValue,
                report.ipType.rawValue,
                originToken(report.ipOrigin),
                report.riskFlags.map(\.rawValue).sorted().joined(separator: ","),
                report.source.rawValue,
                report.fallbackReason?.stableToken ?? "-",
                report.secondaryFailure?.stableToken ?? "-",
                report.actualScoreSource?.rawValue ?? "-",
                report.actualScoreFamily?.rawValue ?? "-",
                report.riskFlagCoverage.rawValue,
                report.primaryHTTPStatus.map(String.init) ?? "-",
                "\(report.primaryRequestAttempted)",
                "\(report.primaryCooldownSkipped)",
                "\(report.primaryCacheHit)",
            ]
            return fields.joined(separator: "|")
        case let .failed(reason, detectedIP, ipv6, _):
            return ["failed", reason.stableToken, detectedIP ?? "-", ipv6 ?? "-"].joined(separator: "|")
        }
    }

    private static func originToken(_ origin: EgressIPOrigin) -> String {
        switch origin {
        case let .native(country): "native(\(country))"
        case let .broadcast(asn, location): "broadcast(\(asn ?? "-")->\(location ?? "-"))"
        case .unknown: "unknown"
        }
    }
}

// MARK: - Whitelisted outgoing DTOs

private struct AIAdvisorOutgoingPayload: Encodable {
    struct ExitDistribution: Encodable {
        let uniqueExitCount: Int
        let sharedIPGroupCount: Int
        let sharedSlash24ClusterCount: Int
        let sharedSlash64ClusterCount: Int
        let sharedASNClusterCount: Int
        let splitEgressNodeCount: Int
        let primarySuccessCount: Int
        let degradedCount: Int
        let rateLimitedCount: Int

        private enum CodingKeys: String, CodingKey {
            case uniqueExitCount = "unique_exit_count"
            case sharedIPGroupCount = "shared_ip_group_count"
            case sharedSlash24ClusterCount = "shared_slash24_cluster_count"
            case sharedSlash64ClusterCount = "shared_slash64_cluster_count"
            case sharedASNClusterCount = "shared_asn_cluster_count"
            case splitEgressNodeCount = "split_egress_node_count"
            case primarySuccessCount = "primary_success_count"
            case degradedCount = "degraded_count"
            case rateLimitedCount = "rate_limited_count"
        }
    }

    struct SharedExitGroup: Encodable {
        let exitGroup: String
        let sharedIPCount: Int
        let memberIDs: [String]

        private enum CodingKeys: String, CodingKey {
            case exitGroup = "exit_group"
            case sharedIPCount = "shared_ip_count"
            case memberIDs = "member_ids"
        }
    }

    struct BatchSummary: Encodable {
        let totalNodes: Int
        let validNodes: Int
        let failedNodes: Int
        let unfinishedNodes: Int
        let failedReasonCounts: [String: Int]
        let redacted: Bool
        let exitDistribution: ExitDistribution
        let sharedExitGroups: [SharedExitGroup]

        private enum CodingKeys: String, CodingKey {
            case totalNodes = "total_nodes"
            case validNodes = "valid_nodes"
            case failedNodes = "failed_nodes"
            case unfinishedNodes = "unfinished_nodes"
            case failedReasonCounts = "failed_reason_counts"
            case redacted
            case exitDistribution = "exit_distribution"
            case sharedExitGroups = "shared_exit_groups"
        }
    }

    struct TargetCheck: Encodable {
        let result: String
        let isUnlocked: Bool
        let isRestricted: Bool
        let isGoogleCN: Bool
        let observedIPMatchesPrimary: Bool?
        let observedEgressMatch: String
        let observedExitGroup: String?
        let elapsedMs: Int

        private enum CodingKeys: String, CodingKey {
            case result
            case isUnlocked = "is_unlocked"
            case isRestricted = "is_restricted"
            case isGoogleCN = "is_google_cn"
            case observedIPMatchesPrimary = "observed_ip_matches_primary"
            case observedEgressMatch = "observed_egress_match"
            case observedExitGroup = "observed_exit_group"
            case elapsedMs = "elapsed_ms"
        }
    }

    struct RIRMismatch: Encodable {
        let rirCountry: String
        let geoCountry: String

        private enum CodingKeys: String, CodingKey {
            case rirCountry = "rir_country"
            case geoCountry = "geo_country"
        }
    }

    struct ProviderEvidence: Encodable {
        let source: String
        let ip: String?
        let countryCode: String?
        let ipType: String?
        let score: String?
        let ipOrigin: String
        let riskFlags: [String]
        let riskFlagCoverage: String
        let isSplitFromReference: Bool
        let httpStatus: Int?

        private enum CodingKeys: String, CodingKey {
            case source
            case ip
            case countryCode = "country_code"
            case ipType = "ip_type"
            case score
            case ipOrigin = "ip_origin"
            case riskFlags = "risk_flags"
            case riskFlagCoverage = "risk_flag_coverage"
            case isSplitFromReference = "is_split_from_reference"
            case httpStatus = "http_status"
        }
    }

    struct DeepInspection: Encodable {
        let hasTypeConflict: Bool
        let hasGeoProviderConflict: Bool
        let rirBroadcastCountryMismatch: RIRMismatch?
        let rirCountry: String?
        let rir: String?
        let announcedASNs: [String]?
        let announcedPrefixLength: Int?
        let ptrPresent: Bool?
        let dualStackVerdict: String?
        let stabilityVerdict: String?
        let stabilityValidSamples: Int?
        let stabilityTotalSamples: Int?
        let routeVerification: String?
        let providerEvidences: [ProviderEvidence]?

        private enum CodingKeys: String, CodingKey {
            case hasTypeConflict = "has_type_conflict"
            case hasGeoProviderConflict = "has_geo_provider_conflict"
            case rirBroadcastCountryMismatch = "rir_broadcast_country_mismatch"
            case rirCountry = "rir_country"
            case rir
            case announcedASNs = "announced_asns"
            case announcedPrefixLength = "announced_prefix_length"
            case ptrPresent = "ptr_present"
            case dualStackVerdict = "dual_stack_verdict"
            case stabilityVerdict = "stability_verdict"
            case stabilityValidSamples = "stability_valid_samples"
            case stabilityTotalSamples = "stability_total_samples"
            case routeVerification = "route_verification"
            case providerEvidences = "provider_evidences"
        }
    }

    struct Node: Encodable {
        let id: String
        let name: String?
        let countryCode: String?
        let asn: String?
        let asnOrg: String?
        let ipFamily: String?
        let ipType: String
        let ipOrigin: String
        let score: Int?
        let scoreSource: String?
        let scoreFamily: String?
        let purityTier: String
        let effectiveRisk: String
        let primarySource: String
        let primarySourceDegraded: Bool
        let primaryFailure: String?
        let secondaryFailure: String?
        let ippureHTTPStatus: Int?
        let ippureRequestAttempted: Bool
        let ippureCacheHit: Bool
        let ippureCooldownSkipped: Bool
        let riskFlags: [String]
        let riskFlagCoverage: String
        let sharedIPCount: Int
        let exitGroup: String?
        let ipv4Prefix: String?
        let ipv6Prefix: String?
        let ipv4: String?
        let ipv6: String?
        let slash24ClusterCount: Int?
        let slash64ClusterCount: Int?
        let splitEgress: Bool
        let alternateIPv4Prefix: String?
        let alternateIPv6Prefix: String?
        let alternateExitGroup: String?
        let alternateEgressIP: String?
        let latencyMs: Int?
        let targetChecks: [String: TargetCheck]
        let deepInspection: DeepInspection?

        private enum CodingKeys: String, CodingKey {
            case id
            case name
            case countryCode = "country_code"
            case asn
            case asnOrg = "asn_org"
            case ipFamily = "ip_family"
            case ipType = "ip_type"
            case ipOrigin = "ip_origin"
            case score
            case scoreSource = "score_source"
            case scoreFamily = "score_family"
            case purityTier = "purity_tier"
            case effectiveRisk = "effective_risk"
            case primarySource = "primary_source"
            case primarySourceDegraded = "primary_source_degraded"
            case primaryFailure = "primary_failure"
            case secondaryFailure = "secondary_failure"
            case ippureHTTPStatus = "ippure_http_status"
            case ippureRequestAttempted = "ippure_request_attempted"
            case ippureCacheHit = "ippure_cache_hit"
            case ippureCooldownSkipped = "ippure_cooldown_skipped"
            case riskFlags = "risk_flags"
            case riskFlagCoverage = "risk_flag_coverage"
            case sharedIPCount = "shared_ip_count"
            case exitGroup = "exit_group"
            case ipv4Prefix = "ipv4_prefix"
            case ipv6Prefix = "ipv6_prefix"
            case ipv4
            case ipv6
            case slash24ClusterCount = "slash24_cluster_count"
            case slash64ClusterCount = "slash64_cluster_count"
            case splitEgress = "split_egress"
            case alternateIPv4Prefix = "alternate_ipv4_prefix"
            case alternateIPv6Prefix = "alternate_ipv6_prefix"
            case alternateExitGroup = "alternate_exit_group"
            case alternateEgressIP = "alternate_egress_ip"
            case latencyMs = "latency_ms"
            case targetChecks = "target_checks"
            case deepInspection = "deep_inspection"
        }
    }

    struct FailedNode: Encodable {
        let id: String
        let name: String?
        let reason: String
        let detectedIP: String?
        let detectedIPPrefix: String?
        let ipv6: String?
        let ipv6Prefix: String?
        let latencyMs: Int?
        let targetChecks: [String: TargetCheck]
        let deepInspection: DeepInspection?

        private enum CodingKeys: String, CodingKey {
            case id
            case name
            case reason
            case detectedIP = "detected_ip"
            case detectedIPPrefix = "detected_ip_prefix"
            case ipv6
            case ipv6Prefix = "ipv6_prefix"
            case latencyMs = "latency_ms"
            case targetChecks = "target_checks"
            case deepInspection = "deep_inspection"
        }
    }

    let schema: String
    let scenario: String
    let userHint: String?
    let redacted: Bool
    let batchSummary: BatchSummary
    let nodes: [Node]
    let failedNodes: [FailedNode]

    private enum CodingKeys: String, CodingKey {
        case schema
        case scenario
        case userHint = "user_hint"
        case redacted
        case batchSummary = "batch_summary"
        case nodes
        case failedNodes = "failed_nodes"
    }
}

// MARK: - Payload builder

enum AIAdvisorPayloadBuilder {
    static let schemaVersion = "miholens.ai-node-advisor.v2"

    private struct NodeEntry {
        let item: BatchIPQualityNodeItem
        let report: NodeIPQualityReport
        let code: String
        let canonicalPrimaryIP: String

        var nodeName: String { self.item.nodeName }
        var orderIndex: Int { self.item.orderIndex }
    }

    static func build(
        items: [BatchIPQualityNodeItem],
        distribution: BatchIPQualityExitDistribution,
        sharedIPCounts: [String: Int],
        latencies: [String: Int],
        targetChecksByNode: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]],
        deepInspectionsByNode: [String: NodeDeepInspectionReport],
        routeVerificationsByNode: [PostSwitchRouteVerificationKey: PostSwitchRouteVerification],
        scenario: AIAdvisorScenario,
        userHint: String,
        redactSensitiveData: Bool) throws -> AIAdvisorPayload
    {
        let sanitizedHint = AIAdvisorInputSanitizer.effectiveUserHint(userHint, scenario: scenario)
        let orderedItems = items.sorted { lhs, rhs in
            if lhs.orderIndex != rhs.orderIndex { return lhs.orderIndex < rhs.orderIndex }
            return lhs.nodeName < rhs.nodeName
        }
        let validItems = orderedItems.filter { $0.status.isSucceeded && $0.status.report != nil }
        let failedItems = orderedItems.filter { $0.status.isFailure }
        let unfinishedCount = orderedItems.count - validItems.count - failedItems.count

        var failedReasonCounts: [String: Int] = [:]
        for item in failedItems {
            if case let .failed(reason, _, _, _) = item.status {
                failedReasonCounts[reason.stableToken, default: 0] += 1
            }
        }

        let redactionMap = AIAdvisorRedactionMap(nodeNames: validItems.map(\.nodeName))
        var codesByNodeName: [String: String] = [:]
        for item in validItems {
            if let code = redactionMap.code(for: item.nodeName) {
                codesByNodeName[item.nodeName] = code
            }
        }

        var exitGroupByIP: [String: String] = [:]
        var nextExitIndex = 1
        func exitLabel(for rawIP: String?) -> String? {
            guard let rawIP, let canonical = BatchIPQualityProbe.canonicalIP(rawIP) else { return nil }
            if let existing = exitGroupByIP[canonical] { return existing }
            let label = String(format: "EXIT-%02d", nextExitIndex)
            nextExitIndex += 1
            exitGroupByIP[canonical] = label
            return label
        }
        for item in orderedItems {
            switch item.status {
            case let .completed(report, _):
                _ = exitLabel(for: report.primaryIP)
                _ = exitLabel(for: report.alternateEgressIP)
            case let .failed(_, detectedIP, ipv6, _):
                _ = exitLabel(for: detectedIP)
                _ = exitLabel(for: ipv6)
            case .pending, .checking:
                break
            }
            guard let checks = targetChecksByNode[item.nodeName] else { continue }
            for target in BatchAIUnlockTarget.allCases {
                if let record = checks[target] {
                    _ = exitLabel(for: record.observedIP)
                }
            }
        }

        let entries: [NodeEntry] = validItems.compactMap { item in
            guard let report = item.status.report, let code = codesByNodeName[item.nodeName] else { return nil }
            let canonicalPrimary = BatchIPQualityProbe.canonicalIP(report.primaryIP) ?? report.primaryIP
            return NodeEntry(item: item, report: report, code: code, canonicalPrimaryIP: canonicalPrimary)
        }

        // Every valid node is sent with its own id and full evidence; no aggregation or truncation.
        var sharedExitGroups: [AIAdvisorOutgoingPayload.SharedExitGroup] = []
        var codesByExitIP: [String: [String]] = [:]
        for entry in entries {
            codesByExitIP[entry.canonicalPrimaryIP, default: []].append(entry.code)
        }
        let sharedExitIPs = codesByExitIP
            .filter { $0.value.count > 1 }
            .sorted { lhs, rhs in
                let lLabel = exitGroupByIP[lhs.key] ?? "\u{10FFFF}"
                let rLabel = exitGroupByIP[rhs.key] ?? "\u{10FFFF}"
                return lLabel < rLabel
            }
        for (ip, members) in sharedExitIPs {
            sharedExitGroups.append(AIAdvisorOutgoingPayload.SharedExitGroup(
                exitGroup: exitGroupByIP[ip] ?? "EXIT-??",
                sharedIPCount: members.count,
                memberIDs: members))
        }

        var rankingAllowedCodes = Set<String>()
        var nodeDTOs: [AIAdvisorOutgoingPayload.Node] = []

        for entry in entries {
            let item = entry.item
            let report = entry.report
            let nodeName = item.nodeName
            rankingAllowedCodes.insert(entry.code)
            let primaryCanonical = entry.canonicalPrimaryIP
            let exitGroup = exitGroupByIP[primaryCanonical]
            let sharedIPCount = sharedIPCounts[primaryCanonical] ?? 1
            let primaryFamily = EgressIPAddressFamily.from(ip: report.primaryIP)

            let ipv4Prefix: String?
            let ipv6Prefix: String?
            let ipv4Full: String?
            let ipv6Full: String?
            if redactSensitiveData {
                ipv4Prefix = report.ipv4Prefix24 ?? (primaryFamily == .ipv4 ? IPCIDRMatcher.ipv4Prefix24(report.primaryIP) : nil)
                let ipv6Value = report.ipv6 ?? (BatchIPQualityProbe.validIPv6(report.primaryIP) ? report.primaryIP : nil)
                ipv6Prefix = ipv6Value.flatMap { IPCIDRMatcher.ipv6Prefix($0, bits: 48) }
                ipv4Full = nil
                ipv6Full = nil
            } else {
                ipv4Prefix = nil
                ipv6Prefix = nil
                ipv4Full = report.ipv4 ?? (BatchIPQualityProbe.validIPv4(report.primaryIP) ? report.primaryIP : nil)
                ipv6Full = report.ipv6 ?? (BatchIPQualityProbe.validIPv6(report.primaryIP) ? report.primaryIP : nil)
            }

            let slash24Prefix = report.ipv4Prefix24 ?? (primaryFamily == .ipv4 ? IPCIDRMatcher.ipv4Prefix24(report.primaryIP) : nil)
            let slash64Prefix = report.ipv6Prefix64

            var alternateIPv4Prefix: String?
            var alternateIPv6Prefix: String?
            var alternateExitGroup: String?
            var alternateEgressIP: String?
            if let alternate = report.alternateEgressIP {
                let canonicalAlternate = BatchIPQualityProbe.canonicalIP(alternate) ?? alternate
                alternateExitGroup = exitGroupByIP[canonicalAlternate]
                if redactSensitiveData {
                    if BatchIPQualityProbe.validIPv4(canonicalAlternate) {
                        alternateIPv4Prefix = IPCIDRMatcher.ipv4Prefix24(canonicalAlternate)
                    } else if BatchIPQualityProbe.validIPv6(canonicalAlternate) {
                        alternateIPv6Prefix = IPCIDRMatcher.ipv6Prefix(canonicalAlternate, bits: 48)
                    }
                } else {
                    alternateEgressIP = alternate
                }
            }

            let targetObjects = Self.targetCheckDTOs(
                checks: targetChecksByNode[nodeName] ?? [:],
                primaryCanonicalIP: primaryCanonical,
                exitGroupByIP: exitGroupByIP)

            let nodeRouteVerification = routeVerificationsByNode
                .filter { $0.key.nodeName == nodeName }
                .map(\.value)
                .max { $0.verifiedAt < $1.verifiedAt }
            let deepInspectionDTO = Self.deepInspectionDTO(
                deepInspectionsByNode[nodeName],
                routeVerification: nodeRouteVerification,
                redacted: redactSensitiveData)

            let dto = AIAdvisorOutgoingPayload.Node(
                id: entry.code,
                name: redactSensitiveData ? nil : nodeName,
                countryCode: report.countryCode,
                asn: report.asnNumber,
                asnOrg: redactSensitiveData ? nil : report.asnOrg,
                ipFamily: primaryFamily?.displayName,
                ipType: report.ipType.rawValue,
                ipOrigin: Self.originToken(report.ipOrigin),
                score: report.fraudScore,
                scoreSource: report.actualScoreSource?.displayName,
                scoreFamily: report.actualScoreFamily?.displayName,
                purityTier: report.purityTier.rawValue,
                effectiveRisk: report.effectiveRiskLevel.rawValue,
                primarySource: report.source.displayName,
                primarySourceDegraded: report.isDegraded,
                primaryFailure: report.fallbackReason?.stableToken,
                secondaryFailure: report.secondaryFailure?.stableToken,
                ippureHTTPStatus: report.primaryHTTPStatus,
                ippureRequestAttempted: report.primaryRequestAttempted,
                ippureCacheHit: report.primaryCacheHit,
                ippureCooldownSkipped: report.primaryCooldownSkipped,
                riskFlags: report.riskFlags.map(\.rawValue),
                riskFlagCoverage: report.riskFlagCoverage.rawValue,
                sharedIPCount: sharedIPCount,
                exitGroup: exitGroup,
                ipv4Prefix: ipv4Prefix,
                ipv6Prefix: ipv6Prefix,
                ipv4: ipv4Full,
                ipv6: ipv6Full,
                slash24ClusterCount: slash24Prefix.map { distribution.ipv4Slash24Counts[$0] ?? 1 },
                slash64ClusterCount: slash64Prefix.map { distribution.ipv6Slash64Counts[$0] ?? 1 },
                splitEgress: report.alternateEgressIP != nil,
                alternateIPv4Prefix: alternateIPv4Prefix,
                alternateIPv6Prefix: alternateIPv6Prefix,
                alternateExitGroup: alternateExitGroup,
                alternateEgressIP: alternateEgressIP,
                latencyMs: latencies[nodeName],
                targetChecks: targetObjects,
                deepInspection: deepInspectionDTO)
            nodeDTOs.append(dto)
        }

        var failedNodeDTOs: [AIAdvisorOutgoingPayload.FailedNode] = []
        for (index, item) in failedItems.enumerated() {
            guard case let .failed(reason, detectedIP, ipv6, _) = item.status else { continue }
            let id = String(format: "F%02d", index + 1)
            let detectedFull: String?
            let detectedPrefix: String?
            let ipv6Full: String?
            let ipv6Prefix: String?
            if redactSensitiveData {
                detectedFull = nil
                detectedPrefix = detectedIP.flatMap(Self.redactedIPPrefix)
                ipv6Full = nil
                ipv6Prefix = ipv6.flatMap(Self.redactedIPPrefix)
            } else {
                detectedFull = detectedIP
                detectedPrefix = nil
                ipv6Full = ipv6
                ipv6Prefix = nil
            }
            let checks = targetChecksByNode[item.nodeName] ?? [:]
            let primaryCanonical = (detectedIP ?? ipv6).flatMap(BatchIPQualityProbe.canonicalIP) ?? detectedIP ?? "-"
            let nodeRouteVerification = routeVerificationsByNode
                .filter { $0.key.nodeName == item.nodeName }
                .map(\.value)
                .max { $0.verifiedAt < $1.verifiedAt }
            failedNodeDTOs.append(AIAdvisorOutgoingPayload.FailedNode(
                id: id,
                name: redactSensitiveData ? nil : item.nodeName,
                reason: reason.stableToken,
                detectedIP: detectedFull,
                detectedIPPrefix: detectedPrefix,
                ipv6: ipv6Full,
                ipv6Prefix: ipv6Prefix,
                latencyMs: latencies[item.nodeName],
                targetChecks: Self.targetCheckDTOs(
                    checks: checks,
                    primaryCanonicalIP: primaryCanonical,
                    exitGroupByIP: exitGroupByIP),
                deepInspection: Self.deepInspectionDTO(
                    deepInspectionsByNode[item.nodeName],
                    routeVerification: nodeRouteVerification,
                    redacted: redactSensitiveData)))
        }

        let summaryDTO = AIAdvisorOutgoingPayload.BatchSummary(
            totalNodes: orderedItems.count,
            validNodes: entries.count,
            failedNodes: failedItems.count,
            unfinishedNodes: max(0, unfinishedCount),
            failedReasonCounts: failedReasonCounts,
            redacted: redactSensitiveData,
            exitDistribution: AIAdvisorOutgoingPayload.ExitDistribution(
                uniqueExitCount: distribution.uniqueExitCount,
                sharedIPGroupCount: distribution.sharedIPGroupCount,
                sharedSlash24ClusterCount: distribution.sharedSlash24ClusterCount,
                sharedSlash64ClusterCount: distribution.sharedSlash64ClusterCount,
                sharedASNClusterCount: distribution.sharedASNClusterCount,
                splitEgressNodeCount: distribution.splitEgressNodeCount,
                primarySuccessCount: distribution.primarySuccessCount,
                degradedCount: distribution.degradedCount,
                rateLimitedCount: distribution.rateLimitedCount),
            sharedExitGroups: sharedExitGroups)

        let outgoing = AIAdvisorOutgoingPayload(
            schema: Self.schemaVersion,
            scenario: scenario.rawValue,
            userHint: sanitizedHint.isEmpty ? nil : sanitizedHint,
            redacted: redactSensitiveData,
            batchSummary: summaryDTO,
            nodes: nodeDTOs,
            failedNodes: failedNodeDTOs)

        let encoder = JSONEncoder()
        // Compact JSON keeps large batches small enough for model context windows.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data: Data
        do {
            data = try encoder.encode(outgoing)
        } catch {
            throw AIAdvisorError.payloadEncodingFailed
        }
        guard let jsonText = String(data: data, encoding: .utf8) else {
            throw AIAdvisorError.payloadEncodingFailed
        }

        let systemPrompt = AIAdvisorPrompt.systemPrompt(scenario: scenario)
        let userPrompt = AIAdvisorPrompt.userPrompt(jsonText: jsonText)
        let dataFingerprint = AIAdvisorDataFingerprint.compute(
            items: items,
            targetChecks: targetChecksByNode,
            deepInspections: deepInspectionsByNode,
            routeVerifications: routeVerificationsByNode,
            latencies: latencies)
        let contextFingerprint = AIAdvisorDataFingerprint.contextFingerprint(
            scenario: scenario,
            userHint: sanitizedHint,
            redacted: redactSensitiveData)

        return AIAdvisorPayload(
            jsonText: jsonText,
            redactionMap: redactionMap,
            rankingAllowedCodes: rankingAllowedCodes,
            validNodeCount: entries.count,
            failedNodeCount: failedItems.count,
            redacted: redactSensitiveData,
            scenario: scenario,
            userHint: sanitizedHint,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            dataFingerprint: dataFingerprint,
            analysisContextFingerprint: contextFingerprint)
    }

    static func samplePayload(redacted: Bool) throws -> AIAdvisorPayload {
        let pure = BatchIPQualityProbe.parseIPPure(Data(
            #"{"ip":"203.0.113.10","asn":64512,"asOrganization":"Example Broadband","countryCode":"JP","fraudScore":12,"isResidential":true,"isBroadcast":false}"#.utf8))
        let query = BatchIPQualityProbe.parseIPQuery(Data(
            #"{"ip":"198.51.100.20","isp":{"asn":"AS64513","org":"Example Cloud"},"location":{"country_code":"US"},"risk":{"is_mobile":false,"is_vpn":false,"is_tor":false,"is_proxy":false,"is_datacenter":true,"risk_score":0}}"#.utf8),
            fallbackReason: .blocked)
        var items: [BatchIPQualityNodeItem] = []
        if var pure {
            pure.primaryHTTPStatus = 200
            pure.primaryRequestAttempted = true
            items.append(BatchIPQualityNodeItem(
                nodeName: "示例节点 A",
                orderIndex: 0,
                status: .completed(report: pure, elapsedMs: 1200)))
        }
        if var query {
            query.primaryHTTPStatus = 403
            query.primaryRequestAttempted = true
            items.append(BatchIPQualityNodeItem(
                nodeName: "Example Node B",
                orderIndex: 1,
                status: .completed(report: query, elapsedMs: 980)))
        }
        let distribution = BatchIPQualityExitDistribution.summarize(from: items)
        return try Self.build(
            items: items,
            distribution: distribution,
            sharedIPCounts: BatchIPQualityCandidateBuilder.sharedIPCounts(from: items),
            latencies: ["示例节点 A": 120, "Example Node B": 88],
            targetChecksByNode: [:],
            deepInspectionsByNode: [:],
            routeVerificationsByNode: [:],
            scenario: .aiPrimary,
            userHint: "",
            redactSensitiveData: redacted)
    }

    private static func redactedIPPrefix(_ raw: String) -> String? {
        guard let canonical = BatchIPQualityProbe.canonicalIP(raw) else { return nil }
        if BatchIPQualityProbe.validIPv4(canonical) {
            return IPCIDRMatcher.ipv4Prefix24(canonical)
        }
        if BatchIPQualityProbe.validIPv6(canonical) {
            return IPCIDRMatcher.ipv6Prefix(canonical, bits: 48)
        }
        return nil
    }

    private static func prefixLength(from raw: String?) -> Int? {
        guard let raw = raw?.trimmedNonEmpty else { return nil }
        if let slash = raw.firstIndex(of: "/") {
            return Int(raw[raw.index(after: slash)...].trimmed)
        }
        if BatchIPQualityProbe.validIPv4(raw) { return 32 }
        if BatchIPQualityProbe.validIPv6(raw) { return 128 }
        return nil
    }

    private static func originToken(_ origin: EgressIPOrigin) -> String {
        switch origin {
        case let .native(country):
            return "native(\(country))"
        case let .broadcast(asnCountry, locationCountry):
            let parts = [asnCountry, locationCountry].compactMap { $0 }
            return parts.isEmpty ? "broadcast" : "broadcast(\(parts.joined(separator: "->")))"
        case .unknown:
            return "unknown"
        }
    }

    private static func targetCheckDTOs(
        checks: [BatchAIUnlockTarget: NodeTargetCheckRecord],
        primaryCanonicalIP: String,
        exitGroupByIP: [String: String]) -> [String: AIAdvisorOutgoingPayload.TargetCheck]
    {
        var result: [String: AIAdvisorOutgoingPayload.TargetCheck] = [:]
        for target in BatchAIUnlockTarget.allCases {
            guard let record = checks[target] else { continue }
            let matches: Bool?
            let matchToken: String
            var exitGroup: String?
            if let observed = record.observedIP, let canonicalObserved = BatchIPQualityProbe.canonicalIP(observed) {
                let isMatch = canonicalObserved == primaryCanonicalIP
                matches = isMatch
                matchToken = isMatch ? "match" : "mismatch"
                exitGroup = exitGroupByIP[canonicalObserved]
            } else {
                matches = nil
                matchToken = "unknown"
            }
            result[target.rawValue] = AIAdvisorOutgoingPayload.TargetCheck(
                result: record.summaryToken,
                isUnlocked: record.isUnlocked,
                isRestricted: record.isRestricted,
                isGoogleCN: record.isGoogleCN,
                observedIPMatchesPrimary: matches,
                observedEgressMatch: matchToken,
                observedExitGroup: exitGroup,
                elapsedMs: record.elapsedMs)
        }
        return result
    }

    private static func deepInspectionDTO(
        _ inspection: NodeDeepInspectionReport?,
        routeVerification: PostSwitchRouteVerification?,
        redacted: Bool) -> AIAdvisorOutgoingPayload.DeepInspection?
    {
        guard let inspection else {
            guard let route = routeVerification else { return nil }
            return AIAdvisorOutgoingPayload.DeepInspection(
                hasTypeConflict: false,
                hasGeoProviderConflict: false,
                rirBroadcastCountryMismatch: nil,
                rirCountry: nil,
                rir: nil,
                announcedASNs: nil,
                announcedPrefixLength: nil,
                ptrPresent: nil,
                dualStackVerdict: nil,
                stabilityVerdict: nil,
                stabilityValidSamples: nil,
                stabilityTotalSamples: nil,
                routeVerification: route.redactedSummaryToken,
                providerEvidences: nil)
        }
        let evidences: [AIAdvisorOutgoingPayload.ProviderEvidence]? = inspection.providerEvidences.isEmpty
            ? nil
            : inspection.providerEvidences.map { evidence in
                var ipValue: String?
                if let observedIP = evidence.observedIP {
                    if redacted {
                        if let canonical = BatchIPQualityProbe.canonicalIP(observedIP) {
                            if BatchIPQualityProbe.validIPv4(canonical) {
                                ipValue = IPCIDRMatcher.ipv4Prefix24(canonical)
                            } else if BatchIPQualityProbe.validIPv6(canonical) {
                                ipValue = IPCIDRMatcher.ipv6Prefix(canonical, bits: 48)
                            }
                        }
                    } else {
                        ipValue = BatchIPQualityProbe.canonicalIP(observedIP) ?? observedIP
                    }
                }
                return AIAdvisorOutgoingPayload.ProviderEvidence(
                    source: evidence.sourceName,
                    ip: ipValue,
                    countryCode: evidence.countryCode,
                    ipType: evidence.ipType?.rawValue,
                    score: evidence.scoreText,
                    ipOrigin: Self.originToken(evidence.ipOrigin),
                    riskFlags: evidence.riskFlags.map(\.rawValue),
                    riskFlagCoverage: evidence.riskFlagCoverage.rawValue,
                    isSplitFromReference: evidence.isSplitFromReference,
                    httpStatus: evidence.httpFailureStatus)
            }
        let announcedASNs = inspection.ripestat?.originASNs.filter { !$0.isEmpty }
        return AIAdvisorOutgoingPayload.DeepInspection(
            hasTypeConflict: inspection.hasTypeConflict,
            hasGeoProviderConflict: inspection.hasGeoProviderConflict,
            rirBroadcastCountryMismatch: inspection.rirBroadcastCountryMismatch.map {
                AIAdvisorOutgoingPayload.RIRMismatch(rirCountry: $0.rirCountry, geoCountry: $0.geoCountry)
            },
            rirCountry: inspection.ripestat?.rirCountry,
            rir: inspection.ripestat?.rir,
            announcedASNs: (announcedASNs?.isEmpty ?? true) ? nil : announcedASNs,
            announcedPrefixLength: Self.prefixLength(from: inspection.ripestat?.announcedPrefix),
            ptrPresent: inspection.ptrHostname != nil,
            dualStackVerdict: inspection.dualStack?.verdict.rawValue,
            stabilityVerdict: inspection.stability?.verdict.rawValue,
            stabilityValidSamples: inspection.stability?.validSampleCount,
            stabilityTotalSamples: inspection.stability?.samples.count,
            routeVerification: routeVerification?.redactedSummaryToken,
            providerEvidences: evidences)
    }
}
