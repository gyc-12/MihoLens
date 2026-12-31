import Foundation

struct NodeTargetCheckRecord: Equatable, Sendable {
    let target: BatchAIUnlockTarget
    let result: SiteCheckResult
    let googleLocation: SiteCheckResult?
    let observedIP: String?
    let checkedAt: Date
    let elapsedMs: Int

    /// Single source of truth for resolving a target check record across filtering, sorting, deduplication, and badges.
    /// When `preferredTarget` is specified, never silently substitute another target's result.
    static func resolvedRecord(
        from checks: [BatchAIUnlockTarget: NodeTargetCheckRecord],
        preferredTarget: BatchAIUnlockTarget?) -> NodeTargetCheckRecord?
    {
        if let preferredTarget {
            return checks[preferredTarget]
        }
        return checks.values.min { lhs, rhs in
            if lhs.sortRank != rhs.sortRank { return lhs.sortRank < rhs.sortRank }
            return lhs.checkedAt > rhs.checkedAt
        }
    }

    var isGoogleCN: Bool {
        guard self.target.includesGoogleLocation else { return false }
        if let googleLocation {
            return googleLocation == .regionRestricted("CN")
        }
        return self.result == .regionRestricted("CN")
    }

    var isUnlocked: Bool {
        guard case .regionSupported = self.result else { return false }
        guard let googleLocation else { return true }
        guard case let .regionSupported(code) = googleLocation else { return false }
        return code != "CN"
    }

    var isRestricted: Bool {
        if self.isGoogleCN { return true }
        if case .regionRestricted = self.result { return true }
        return false
    }

    var isChallengeOrDenied: Bool {
        switch self.result {
        case .unconfirmed(.challenge), .unconfirmed(.verification), .unconfirmed(.accessDenied), .unconfirmed(.rateLimited):
            return true
        default:
            return false
        }
    }

    var detectedTwoLetterCountry: String? {
        if let googleLocation, case let .regionSupported(code) = googleLocation, code.count == 2 {
            return code
        }
        if case let .regionSupported(code) = self.result, code.count == 2 {
            return code
        }
        if case let .regionRestricted(code?) = self.result, code.count == 2 {
            return code
        }
        return nil
    }

    /// Lower rank sorts earlier under target-unlock sorting:
    /// 0 unlocked -> 1 unconfirmed/partial -> 2 untested (caller) -> 3 challenge/denied/rateLimited -> 4 restricted -> 5 network failure.
    var sortRank: Int {
        if self.isUnlocked { return 0 }
        if self.isGoogleCN { return 4 }
        // Joint Gemini+Google check where Gemini succeeded but Google failed/unconfirmed stays unconfirmed (rank 1), never 0.
        if self.googleLocation != nil, case .regionSupported = self.result {
            return 1
        }
        switch self.result {
        case .regionSupported, .reachable: return 0
        case .unconfirmed(.challenge), .unconfirmed(.verification), .unconfirmed(.accessDenied), .unconfirmed(.rateLimited):
            return 3
        case .unconfirmed, .indeterminate:
            return 1
        case .regionRestricted:
            return 4
        case .timeout, .unreachable, .proxyUnavailable, .proxyAuthRequired, .controllerError:
            return 5
        }
    }

    var summaryToken: String {
        switch self.result {
        case let .regionSupported(code):
            if let googleLocation {
                let g: String = switch googleLocation {
                case let .regionSupported(gc): "Google:\(gc)"
                case .regionRestricted("CN"): "Google:CN"
                default: "Google:unconfirmed"
                }
                return "supported(\(code)) + \(g)"
            }
            return "supported(\(code))"
        case let .regionRestricted(code):
            return code.map { "restricted(\($0))" } ?? "restricted"
        case let .unconfirmed(issue):
            return "unconfirmed(\(issue))"
        case .indeterminate: return "indeterminate"
        case let .reachable(ms): return "reachable(\(ms)ms)"
        case .timeout: return "timeout"
        case .unreachable: return "unreachable"
        case .proxyUnavailable: return "proxyUnavailable"
        case .proxyAuthRequired: return "proxyAuthRequired"
        case .controllerError: return "controllerError"
        }
    }
}

enum PostSwitchRouteVerdict: Equatable, Sendable {
    case matchedSelectedNode
    case matchedWithDialError(String)
    case routedElsewhere
    case unconfirmed
}

struct PostSwitchRouteVerification: Equatable, Sendable {
    let domain: String
    let group: String
    let expectedNode: String
    let outcome: DomainRouteProbeOutcome
    let verifiedAt: Date

    var verdict: PostSwitchRouteVerdict {
        guard case let .matched(result) = self.outcome else { return .unconfirmed }
        let hitsExpected = result.finalNode == self.expectedNode
            || (result.chain.contains(self.group) && result.chain.contains(self.expectedNode))
        if let dialError = result.dialError?.trimmedNonEmpty {
            return hitsExpected ? .matchedWithDialError(dialError) : .routedElsewhere
        }
        return hitsExpected ? .matchedSelectedNode : .routedElsewhere
    }

    var matchesExpectedNode: Bool {
        self.verdict == .matchedSelectedNode
    }

    /// Redacted summary token that omits raw proxy names, chain names, and rule payloads.
    var redactedSummaryToken: String {
        switch self.outcome {
        case let .matched(result):
            let ruleType = result.canonicalRuleType ?? "UNKNOWN"
            switch self.verdict {
            case .matchedSelectedNode:
                return "matched-selected-node | ruleType=\(ruleType)"
            case .matchedWithDialError:
                return "matched-policy-dial-error | ruleType=\(ruleType)"
            case .routedElsewhere:
                return "routed-elsewhere | ruleType=\(ruleType)"
            case .unconfirmed:
                return "unconfirmed | ruleType=\(ruleType)"
            }
        case .invalidDomain: return "invalidDomain"
        case .controllerError: return "controllerError"
        case .proxyUnavailable: return "proxyUnavailable"
        case .proxyAuthRequired: return "proxyAuthRequired"
        case .timeout: return "timeout"
        }
    }
}

private struct NodeExitSignature: Equatable {
    let primaryIP: String?
    let ipv4: String?
    let ipv6: String?
    let alternateEgressIP: String?

    init(status: BatchIPQualityStatus) {
        if let report = status.report {
            self.primaryIP = BatchIPQualityProbe.canonicalIP(report.primaryIP) ?? report.primaryIP
            self.ipv4 = report.ipv4.flatMap(BatchIPQualityProbe.canonicalIP) ?? report.ipv4
            self.ipv6 = report.ipv6.flatMap(BatchIPQualityProbe.canonicalIP) ?? report.ipv6
            self.alternateEgressIP = report.alternateEgressIP.flatMap(BatchIPQualityProbe.canonicalIP) ?? report.alternateEgressIP
        } else {
            self.primaryIP = nil
            self.ipv4 = nil
            self.ipv6 = nil
            self.alternateEgressIP = nil
        }
    }

    var isResolved: Bool {
        self.primaryIP != nil
    }
}

/// A completed batch can outlive the sheet, but only within the same local core session.
struct BatchIPQualityRun: Equatable {
    let session: UUID
    let generation: Int
    let source: BatchUnlockSource
    private let providers: BatchUnlockProviderSnapshot
    private let routeNodes: Set<String>
    let scope: BatchIPQualityResultScope
    let skipTimedOut: Bool
    let skippedCount: Int
    let startedAt: Date
    private let members: [String]
    private let nodes: [String]

    @MainActor
    init(
        model: AppViewModel,
        source: BatchUnlockSource,
        selection: BatchUnlockCandidateSelection,
        skipTimedOut: Bool,
        includeIPv6: Bool)
    {
        self.session = model.controllerSessionID
        self.generation = model.proxyProviderPresentationGeneration
        self.source = source
        let dialers = Self.combinedDialers(in: model)
        self.scope = .capture(
            includeIPv6: includeIPv6,
            nodes: selection.nodes,
            groups: model.proxyGroups,
            dialers: dialers)
        self.routeNodes = Set(selection.nodes)
            .union(self.scope.selectedRoutes.values)
            .union(self.scope.dialerRoutes.values)
        self.providers = Self.snapshot(
            source: source,
            providers: model.proxyProvidersDetail,
            routeNodes: self.routeNodes)
        self.skipTimedOut = skipTimedOut
        self.skippedCount = selection.skippedTimedOutCount
        self.startedAt = Date()
        self.members = Self.members(of: source, in: model)
        self.nodes = selection.nodes
    }

    @MainActor
    static func combinedDialers(in model: AppViewModel) -> [String: String] {
        var dialers = model.proxyStore.proxyDialerProxies
        for detail in model.proxyProvidersDetail.values {
            for node in detail.proxies ?? [] {
                if let dialer = node.dialerProxy, dialers[node.name] == nil {
                    dialers[node.name] = dialer
                }
            }
        }
        return dialers
    }

    @MainActor
    private static func members(of source: BatchUnlockSource, in model: AppViewModel) -> [String] {
        switch source {
        case let .group(name): model.proxyGroups.first { $0.name == name }?.all ?? []
        case let .provider(name): model.proxyProvidersDetail[name]?.proxies?.map(\.name) ?? []
        }
    }

    private static func snapshot(
        source: BatchUnlockSource,
        providers: [String: ProviderDetail],
        routeNodes: Set<String>) -> BatchUnlockProviderSnapshot
    {
        let related = providers.filter { name, detail in
            if source.providerName == name { return true }
            return detail.proxies?.contains { routeNodes.contains($0.name) } ?? true
        }
        return BatchUnlockProviderSnapshot(source: source, relatedProviders: related)
    }

    func matchesProviders(_ current: [String: ProviderDetail]) -> Bool {
        if let name = self.source.providerName, current[name] == nil { return false }
        return self.providers == Self.snapshot(source: self.source, providers: current, routeNodes: self.routeNodes)
    }

    @MainActor
    func belongsToSession(in model: AppViewModel) -> Bool {
        !model.isRemoteTarget && self.session == model.controllerSessionID
            && self.generation == model.proxyProviderPresentationGeneration
    }

    @MainActor
    func isCurrent(in model: AppViewModel) -> Bool {
        self.belongsToSession(in: model)
            && self.matchesProviders(model.proxyProvidersDetail)
            && self.members == Self.members(of: self.source, in: model)
            && self.scope == .capture(
                includeIPv6: self.scope.includeIPv6,
                nodes: self.nodes,
                groups: model.proxyGroups,
                dialers: Self.combinedDialers(in: model))
    }

    func isComplete(_ items: [BatchIPQualityNodeItem]) -> Bool {
        !items.isEmpty && items.allSatisfy { $0.status.isFinished }
            && items.map(\.nodeName) == self.nodes
    }
}

struct BatchIPQualityHistory {
    static let maxSources = 10
    static let maxRetainedAIPayloadBytes = 8 * 1024 * 1024

    struct Result {
        let run: BatchIPQualityRun
        var items: [BatchIPQualityNodeItem]
        var targetChecksByNode: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]] = [:]
        var deepInspectionsByNode: [String: NodeDeepInspectionReport] = [:]
        var routeVerificationsByNode: [PostSwitchRouteVerificationKey: PostSwitchRouteVerification] = [:]
        var aiReport: AIAdvisorReport? = nil
        var aiReportLatencySnapshot: [String: Int] = [:]

        var currentFingerprint: String {
            AIAdvisorDataFingerprint.compute(
                items: self.items,
                targetChecks: self.targetChecksByNode,
                deepInspections: self.deepInspectionsByNode,
                routeVerifications: self.routeVerificationsByNode,
                latencies: self.aiReportLatencySnapshot)
        }

        var aiReportIsStale: Bool {
            guard let aiReport else { return false }
            return aiReport.dataFingerprint != self.currentFingerprint
        }
    }

    private var results: [BatchUnlockSource: Result] = [:]
    private var sourceOrder: [BatchUnlockSource] = []
    private(set) var lastSource: BatchUnlockSource?

    /// Saves a completed run. When updating an existing run (retry failed),
    /// invalidates attached target/inspection/route records for any node whose exit changed or failed,
    /// then merges the fresh records supplied by the completed run.
    mutating func save(
        _ items: [BatchIPQualityNodeItem],
        targetChecksByNode: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]] = [:],
        deepInspectionsByNode: [String: NodeDeepInspectionReport] = [:],
        for run: BatchIPQualityRun)
    {
        guard run.isComplete(items) else { return }
        let source = run.source
        if let existing = self.results[source], existing.run == run {
            var updated = existing
            let previousByName = Dictionary(uniqueKeysWithValues: existing.items.map { ($0.nodeName, NodeExitSignature(status: $0.status)) })
            for item in items {
                let oldSig = previousByName[item.nodeName]
                let newSig = NodeExitSignature(status: item.status)
                if !newSig.isResolved || oldSig != newSig {
                    updated.targetChecksByNode.removeValue(forKey: item.nodeName)
                    updated.deepInspectionsByNode.removeValue(forKey: item.nodeName)
                    updated.routeVerificationsByNode = updated.routeVerificationsByNode.filter { $0.key.nodeName != item.nodeName }
                }
            }
            for (nodeName, checks) in targetChecksByNode where !checks.isEmpty {
                updated.targetChecksByNode[nodeName] = checks
            }
            for (nodeName, inspection) in deepInspectionsByNode {
                updated.deepInspectionsByNode[nodeName] = inspection
            }
            updated.items = items
            // A retry reruns full workers and changes evidence; any previous AI report is now invalid.
            updated.aiReport = nil
            updated.aiReportLatencySnapshot = [:]
            self.results[source] = updated
        } else {
            self.results[source] = Result(
                run: run,
                items: items,
                targetChecksByNode: targetChecksByNode,
                deepInspectionsByNode: deepInspectionsByNode)
            self.sourceOrder.removeAll { $0 == source }
            self.sourceOrder.append(source)
            while self.sourceOrder.count > Self.maxSources {
                let evicted = self.sourceOrder.removeFirst()
                self.results.removeValue(forKey: evicted)
            }
        }
        self.lastSource = source
    }

    mutating func saveTargetCheck(
        _ record: NodeTargetCheckRecord,
        for nodeName: String,
        in run: BatchIPQualityRun)
    {
        guard var existing = self.results[run.source], existing.run == run else { return }
        var perNode = existing.targetChecksByNode[nodeName] ?? [:]
        perNode[record.target] = record
        existing.targetChecksByNode[nodeName] = perNode
        self.results[run.source] = existing
    }

    mutating func saveDeepInspection(
        _ report: NodeDeepInspectionReport,
        for nodeName: String,
        in run: BatchIPQualityRun)
    {
        guard var existing = self.results[run.source], existing.run == run else { return }
        var finalReport = report
        // Only preserve prior stability samples when the observed IPv4/IPv6/alternate egress still matches.
        if finalReport.stability == nil,
           let previous = existing.deepInspectionsByNode[nodeName],
           let previousStability = previous.stability,
           previous.primaryIPv4 == finalReport.primaryIPv4,
           previous.primaryIPv6 == finalReport.primaryIPv6,
           previous.alternateEgressIP == finalReport.alternateEgressIP
        {
            finalReport.stability = previousStability
        }
        existing.deepInspectionsByNode[nodeName] = finalReport
        self.results[run.source] = existing
    }

    mutating func saveStability(
        _ stability: ExitStabilityReport,
        for nodeName: String,
        in run: BatchIPQualityRun)
    {
        guard var existing = self.results[run.source], existing.run == run else { return }
        if var inspection = existing.deepInspectionsByNode[nodeName] {
            inspection.stability = stability
            existing.deepInspectionsByNode[nodeName] = inspection
            self.results[run.source] = existing
        }
    }

    mutating func saveRouteVerification(
        _ verification: PostSwitchRouteVerification,
        for nodeName: String,
        in run: BatchIPQualityRun)
    {
        guard var existing = self.results[run.source], existing.run == run else { return }
        let key = PostSwitchRouteVerificationKey(
            group: verification.group,
            nodeName: nodeName,
            domain: verification.domain)
        existing.routeVerificationsByNode[key] = verification
        self.results[run.source] = existing
    }

    /// Stores the report with the fingerprint frozen at request-build time; never restamps it.
    @discardableResult
    mutating func saveAIReport(
        _ report: AIAdvisorReport,
        for run: BatchIPQualityRun,
        latencies: [String: Int]) -> AIAdvisorReport?
    {
        guard var existing = self.results[run.source], existing.run == run else { return nil }
        existing.aiReport = report
        existing.aiReportLatencySnapshot = latencies
        self.results[run.source] = existing
        self.trimAIReportPayloadsIfNeeded()
        return report
    }

    mutating func clearAIReports() {
        for source in Array(self.results.keys) {
            self.results[source]?.aiReport = nil
            self.results[source]?.aiReportLatencySnapshot = [:]
        }
    }

    private mutating func trimAIReportPayloadsIfNeeded() {
        func retainedBytes() -> Int {
            self.results.values.reduce(0) { $0 + ($1.aiReport?.retainedPayloadBytes ?? 0) }
        }
        guard retainedBytes() > Self.maxRetainedAIPayloadBytes else { return }
        for source in self.sourceOrder {
            guard retainedBytes() > Self.maxRetainedAIPayloadBytes else { return }
            self.results[source]?.aiReport?.requestPayloadJSON = nil
        }
    }

    /// Display is scoped to the profile/session. Actions also need run.isCurrent and a live check.
    @MainActor
    func lastCompleted(for source: BatchUnlockSource, in model: AppViewModel) -> Result? {
        guard let result = self.results[source], result.run.belongsToSession(in: model) else { return nil }
        return result
    }
}

/// Track only unfinished rows, including the subset marked pending for a retry.
struct BatchIPQualityProgress {
    private(set) var items: [BatchIPQualityNodeItem]
    private var pending: [String: Int]
    private(set) var completedNodeNames: Set<String> = []

    init(_ items: [BatchIPQualityNodeItem] = []) {
        self.items = items
        self.pending = [:]
        for (index, item) in items.enumerated() {
            if item.status.isFinished {
                self.completedNodeNames.insert(item.nodeName)
            } else {
                self.pending[item.nodeName] = index
            }
        }
    }

    var completedCount: Int {
        self.completedNodeNames.count
    }

    var isAllCompleted: Bool {
        !self.items.isEmpty && self.pending.isEmpty && self.completedNodeNames.count == self.items.count
    }

    mutating func checking(_ name: String) {
        guard let index = self.pending[name] else { return }
        self.items[index].status = .checking
    }

    /// Applies the exit profile early so matrix cells can fill before unlock/ownership subtasks finish.
    mutating func applyProfile(_ name: String, outcome: BatchIPQualityOutcome, elapsedMs: Int) {
        guard let index = self.pending[name] else { return }
        switch outcome {
        case let .succeeded(report):
            self.items[index].status = .completed(report: report, elapsedMs: elapsedMs)
        case let .failed(reason, detectedIP, ipv6):
            self.items[index].status = .failed(reason: reason, detectedIP: detectedIP, ipv6: ipv6, elapsedMs: elapsedMs)
        }
    }

    mutating func resetForRetry(_ names: Set<String>) {
        for index in self.items.indices where names.contains(self.items[index].nodeName) {
            self.items[index].status = .pending
            self.pending[self.items[index].nodeName] = index
            self.completedNodeNames.remove(self.items[index].nodeName)
        }
    }

    @MainActor
    mutating func complete(
        _ name: String,
        outcome: BatchIPQualityOutcome,
        elapsedMs: Int,
        targetChecksByNode: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]] = [:],
        deepInspectionsByNode: [String: NodeDeepInspectionReport] = [:],
        run: BatchIPQualityRun,
        in model: AppViewModel)
    {
        guard let index = self.pending.removeValue(forKey: name) else { return }
        switch outcome {
        case let .succeeded(report):
            self.items[index].status = .completed(report: report, elapsedMs: elapsedMs)
        case let .failed(reason, detectedIP, ipv6):
            self.items[index].status = .failed(reason: reason, detectedIP: detectedIP, ipv6: ipv6, elapsedMs: elapsedMs)
        }
        self.completedNodeNames.insert(name)
        // The user can dismiss the sheet as soon as the final row appears, before worker cleanup.
        if self.pending.isEmpty, run.belongsToSession(in: model) {
            model.ipQualityHistory.save(
                self.items,
                targetChecksByNode: targetChecksByNode,
                deepInspectionsByNode: deepInspectionsByNode,
                for: run)
        }
    }

    mutating func cancel() {
        for index in self.pending.values where self.items[index].status == .checking {
            self.items[index].status = .pending
        }
        self.pending = [:]
    }
}
