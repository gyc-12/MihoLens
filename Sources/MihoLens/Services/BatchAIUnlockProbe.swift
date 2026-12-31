import Foundation

struct BatchAIUnlockDetailedOutcome: Equatable, Sendable {
    let result: SiteCheckResult
    let googleLocation: SiteCheckResult?
    let observedIP: String?
}

enum BatchAIUnlockTarget: String, CaseIterable, Identifiable, Sendable {
    case geminiAndGoogle = "gemini_and_google"
    case googleLocation = "google_location"
    case chatGPT = "chatgpt"
    case claude = "claude"

    var id: Self { self }

    var displayName: String {
        switch self {
        case .geminiAndGoogle: "Gemini + Google"
        case .googleLocation: "Google Geo"
        case .chatGPT: "ChatGPT"
        case .claude: "Claude"
        }
    }

    var verificationDomain: String {
        switch self {
        case .geminiAndGoogle: "gemini.google.com"
        case .googleLocation: "www.youtube.com"
        case .chatGPT: "chatgpt.com"
        case .claude: "claude.ai"
        }
    }

    var symbol: String {
        switch self {
        case .geminiAndGoogle: "sparkles"
        case .googleLocation: "globe.asia.australia"
        case .chatGPT: "bubble.left.and.text.bubble.right"
        case .claude: "brain"
        }
    }

    var includesGoogleLocation: Bool {
        self == .geminiAndGoogle || self == .googleLocation
    }

    func checkDetailedOutcome(
        proxy: URL,
        fetch: @escaping @Sendable (URL, String) async throws -> GeminiPage = GeminiRegionProbe.fetchPage) async
        -> BatchAIUnlockDetailedOutcome
    {
        switch self {
        case .geminiAndGoogle:
            async let gemini = GeminiRegionProbe.check(proxy: proxy, fetch: fetch)
            async let google = GeminiRegionProbe.checkGoogleLocation(proxy: proxy, fetch: fetch)
            return await BatchAIUnlockDetailedOutcome(result: gemini, googleLocation: google, observedIP: nil)
        case .googleLocation:
            let google = await GeminiRegionProbe.checkGoogleLocation(proxy: proxy, fetch: fetch)
            return BatchAIUnlockDetailedOutcome(result: google, googleLocation: nil, observedIP: nil)
        case .chatGPT:
            let outcome = await GeminiRegionProbe.checkChatGPTWithObservation(proxy: proxy, fetch: fetch)
            return BatchAIUnlockDetailedOutcome(result: outcome.result, googleLocation: nil, observedIP: outcome.observedIP)
        case .claude:
            let outcome = await NetworkDiagnosticsProbe.checkClaudeWithObservation(proxy: proxy, fetch: fetch)
            return BatchAIUnlockDetailedOutcome(result: outcome.result, googleLocation: nil, observedIP: outcome.observedIP)
        }
    }

    func checkOutcome(
        proxy: URL,
        fetch: @escaping @Sendable (URL, String) async throws -> GeminiPage = GeminiRegionProbe.fetchPage) async
        -> (result: SiteCheckResult, googleLocation: SiteCheckResult?)
    {
        let detailed = await self.checkDetailedOutcome(proxy: proxy, fetch: fetch)
        return (detailed.result, detailed.googleLocation)
    }

    func check(
        proxy: URL,
        fetch: @escaping @Sendable (URL, String) async throws -> GeminiPage = GeminiRegionProbe.fetchPage) async -> SiteCheckResult
    {
        await self.checkDetailedOutcome(proxy: proxy, fetch: fetch).result
    }
}

enum BatchUnlockStatus: Equatable, Sendable {
    case pending
    case checking
    case completed(result: SiteCheckResult, googleLocation: SiteCheckResult? = nil, elapsedMs: Int)

    var isGoogleCN: Bool {
        guard case let .completed(result, googleLocation, _) = self else { return false }
        if let googleLocation {
            return googleLocation == .regionRestricted("CN")
        }
        return result == .regionRestricted("CN")
    }

    var isUnlocked: Bool {
        guard case let .completed(result, googleLocation, _) = self else { return false }
        guard case .regionSupported = result else { return false }
        guard let googleLocation else { return true }
        guard case let .regionSupported(code) = googleLocation else { return false }
        return code != "CN"
    }

    var isRestricted: Bool {
        guard case let .completed(result, googleLocation, _) = self else { return false }
        if googleLocation == .regionRestricted("CN") {
            return true
        }
        if case .regionRestricted = result {
            return true
        }
        return false
    }

    var isFailureOrIndeterminate: Bool {
        guard case .completed = self else { return false }
        return !self.isUnlocked && !self.isRestricted
    }

    var isFinished: Bool {
        if case .completed = self { return true }
        return false
    }

    var sortTier: Int {
        switch self {
        case let .completed(result, googleLocation, _):
            if googleLocation == .regionRestricted("CN") {
                return 4
            }
            switch result {
            case .regionSupported: return self.isUnlocked ? 0 : 2
            case .reachable: return 0
            case .indeterminate, .unconfirmed: return 2
            case .regionRestricted("CN"): return 4
            case .regionRestricted: return 3
            case .timeout, .unreachable, .proxyUnavailable, .proxyAuthRequired, .controllerError: return 5
            }
        case .checking: return 1
        case .pending: return 6
        }
    }

    var elapsedMs: Int? {
        if case let .completed(_, _, ms) = self { return ms }
        return nil
    }
}

struct BatchUnlockNodeItem: Identifiable, Equatable, Sendable {
    let id: String
    let nodeName: String
    let orderIndex: Int
    var status: BatchUnlockStatus

    init(nodeName: String, orderIndex: Int, status: BatchUnlockStatus = .pending) {
        self.id = nodeName
        self.nodeName = nodeName
        self.orderIndex = orderIndex
        self.status = status
    }
}

enum BatchUnlockSource: Hashable, Sendable {
    case group(String)
    case provider(String)

    var name: String {
        switch self {
        case let .group(name), let .provider(name): name
        }
    }

    var groupName: String? {
        if case let .group(name) = self { return name }
        return nil
    }

    var providerName: String? {
        if case let .provider(name) = self { return name }
        return nil
    }
}

enum BatchUnlockFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case unlocked
    case googleCN
    case restricted
    case failed

    var id: Self { self }

    func matches(_ status: BatchUnlockStatus, target: BatchAIUnlockTarget = .geminiAndGoogle) -> Bool {
        switch self {
        case .all: true
        case .unlocked: status.isUnlocked
        case .googleCN: status.isGoogleCN
        case .restricted:
            target == .geminiAndGoogle ? (status.isRestricted && !status.isGoogleCN) : status.isRestricted
        case .failed: status.isFailureOrIndeterminate
        }
    }
}

struct BatchUnlockCandidateSelection: Equatable, Sendable {
    let nodes: [String]
    let skippedTimedOutCount: Int
    let skippedBuiltInCount: Int
}

enum BatchUnlockCandidateBuilder {
    static let builtInTargets: Set<String> = [
        "DIRECT",
        "REJECT",
        "REJECT-DROP",
        "PASS",
        "COMPATIBLE",
    ]

    static func candidates(
        from allNodes: [String],
        timedOutNodes: Set<String>,
        skipTimedOut: Bool) -> BatchUnlockCandidateSelection
    {
        var seen = Set<String>()
        var result: [String] = []
        var skippedTimedOut = 0
        var skippedBuiltIn = 0

        for raw in allNodes {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            if self.builtInTargets.contains(trimmed.uppercased()) {
                skippedBuiltIn += 1
                continue
            }
            if skipTimedOut, timedOutNodes.contains(trimmed) {
                skippedTimedOut += 1
                continue
            }
            result.append(trimmed)
        }

        return BatchUnlockCandidateSelection(
            nodes: result,
            skippedTimedOutCount: skippedTimedOut,
            skippedBuiltInCount: skippedBuiltIn)
    }

    static func sortedItems(_ items: [BatchUnlockNodeItem], latencies: [String: Int] = [:]) -> [BatchUnlockNodeItem] {
        let useRealLatency = !latencies.isEmpty
        return items.sorted { lhs, rhs in
            if lhs.status.sortTier != rhs.status.sortTier {
                return lhs.status.sortTier < rhs.status.sortTier
            }
            if lhs.status.isUnlocked, rhs.status.isUnlocked {
                if useRealLatency {
                    let lDelay = latencies[lhs.nodeName].flatMap { $0 > 0 ? $0 : nil } ?? Int.max
                    let rDelay = latencies[rhs.nodeName].flatMap { $0 > 0 ? $0 : nil } ?? Int.max
                    if lDelay != rDelay { return lDelay < rDelay }
                } else {
                    let lms = lhs.status.elapsedMs ?? Int.max
                    let rms = rhs.status.elapsedMs ?? Int.max
                    if lms != rms { return lms < rms }
                }
            }
            return lhs.orderIndex < rhs.orderIndex
        }
    }

    static func unlockedNodeNames(from items: [BatchUnlockNodeItem]) -> [String] {
        self.sortedItems(items)
            .filter { $0.status.isUnlocked }
            .map(\.nodeName)
    }

    static func retryNodes(from items: [BatchUnlockNodeItem], candidates: [String]) -> [String] {
        let retry = Set(items.filter { $0.status.isFailureOrIndeterminate }.map(\.nodeName))
        return candidates.filter(retry.contains)
    }
}

/// A provider may replace the server behind a name without changing the group membership.
struct BatchUnlockProviderSnapshot: Equatable {
    let source: BatchUnlockSource
    let versions: [String: String?]

    init(source: BatchUnlockSource, providers: [String: ProviderDetail]) {
        self.source = source
        switch source {
        case let .provider(name):
            self.versions = providers.filter { $0.key == name }.mapValues(\.updatedAt)
        case .group:
            // A group can include nested groups and dynamically selected provider nodes.
            self.versions = providers.mapValues(\.updatedAt)
        }
    }

    init(source: BatchUnlockSource, relatedProviders: [String: ProviderDetail]) {
        self.source = source
        self.versions = relatedProviders.mapValues(\.updatedAt)
    }

    func matches(_ providers: [String: ProviderDetail]) -> Bool {
        if let name = self.source.providerName, providers[name] == nil { return false }
        return self == Self(source: self.source, providers: providers)
    }
}

struct BatchUnlockDestination: Identifiable {
    let id: String
    let current: String?
    let eligible: Set<String>

    static func choices(groups: [ProxyGroup], source: BatchUnlockSource?, providers: [String: ProviderDetail],
                        items: [BatchUnlockNodeItem]) -> [Self] {
        let unlocked = Set(items.filter { $0.status.isUnlocked }.map(\.nodeName))
        return self.choices(groups: groups, source: source, providers: providers, eligibleNodeNames: unlocked)
    }

    static func choices(groups: [ProxyGroup], source: BatchUnlockSource?, providers: [String: ProviderDetail],
                        eligibleNodeNames: Set<String>) -> [Self] {
        var eligible = eligibleNodeNames
        guard !eligible.isEmpty, let source else { return [] }
        switch source {
        case let .provider(name):
            eligible.formIntersection(providers[name]?.proxies?.map(\.name) ?? [])
        case let .group(name):
            eligible.formIntersection(groups.first { $0.name == name }?.all ?? [])
        }
        var seen = Set<String>()
        for detail in providers.values {
            for node in detail.proxies ?? [] where eligible.contains(node.name) {
                if !seen.insert(node.name).inserted { eligible.remove(node.name) }
            }
        }
        return groups.compactMap { group in
            guard let type = group.type?.lowercased(), ["selector", "select"].contains(type) else { return nil }
            let groupEligible = eligible.intersection(group.all)
            guard !groupEligible.isEmpty else { return nil }
            return Self(id: group.name, current: group.now, eligible: groupEligible)
        }
    }
}

enum BatchAIUnlockEvent: Equatable, Sendable {
    case startingCore
    case running(workerCount: Int)
    case nodeChecking(nodeName: String)
    case nodeCompleted(nodeName: String, result: SiteCheckResult, googleLocation: SiteCheckResult? = nil, elapsedMs: Int)
}

enum BatchAIUnlockDetailedEvent: Equatable, Sendable {
    case startingCore
    case running(workerCount: Int)
    case nodeChecking(nodeName: String)
    case nodeCompleted(nodeName: String, outcome: BatchAIUnlockDetailedOutcome, elapsedMs: Int)
}

enum BatchAIUnlockError: Error, Equatable, Sendable {
    case remoteTargetUnsupported
    case coreBinaryUnavailable
    case configUnavailable
    case noTestableNodes
    case probeStartupFailed(String)
    case routeSelectionMismatch
    case probeStalled
}

struct BatchUnlockWorkerSlot: Equatable, Sendable {
    let index: Int
    let listenerName: String
    let groupName: String
    let port: UInt16

    var proxyURL: URL {
        URL(string: "http://127.0.0.1:\(self.port)")!
    }
}

/// Runs concurrent per-node AI unlock checks in an isolated temporary mihomo instance using dedicated loopback listeners.
struct BatchAIUnlockProbe: Sendable {
    static let defaultConcurrency = 5
    static let maxConcurrency = IsolatedBatchProbeRunner.maxConcurrency
    static let workerGroupPrefix = IsolatedBatchProbeRunner.workerGroupPrefix
    static let listenerNamePrefix = IsolatedBatchProbeRunner.listenerNamePrefix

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

    typealias PreparedProbeConfig = IsolatedBatchProbeRunner.PreparedProbeConfig

    static func buildProbeConfig(
        configData: Data,
        home: URL,
        tempDirectory: URL,
        selectedNodes: [String: String],
        workerCount: Int,
        secret: String,
        providerName: String? = nil) throws -> PreparedProbeConfig
    {
        try IsolatedBatchProbeRunner.buildProbeConfig(
            configData: configData,
            home: home,
            tempDirectory: tempDirectory,
            selectedNodes: selectedNodes,
            workerCount: workerCount,
            secret: secret,
            providerName: providerName,
            forceIPv6: false)
    }

    static func parseControllerPort(from logText: String) -> UInt16? {
        IsolatedBatchProbeRunner.parseControllerPort(from: logText)
    }

    static func parseListenerPort(named listenerName: String, from logText: String) -> UInt16? {
        IsolatedBatchProbeRunner.parseListenerPort(named: listenerName, from: logText)
    }

    func run(
        configData: Data,
        nodes: [String],
        target: BatchAIUnlockTarget,
        selectedNodes: [String: String] = [:],
        providerName: String? = nil,
        concurrency: Int = defaultConcurrency,
        fetch: @escaping @Sendable (URL, String) async throws -> GeminiPage = GeminiRegionProbe.fetchPage,
        onEvent: @escaping @Sendable (BatchAIUnlockEvent) async -> Void) async throws
    {
        try await self.runDetailed(
            configData: configData,
            nodes: nodes,
            target: target,
            selectedNodes: selectedNodes,
            providerName: providerName,
            concurrency: concurrency,
            fetch: fetch)
        { event in
            switch event {
            case .startingCore:
                await onEvent(.startingCore)
            case let .running(workerCount):
                await onEvent(.running(workerCount: workerCount))
            case let .nodeChecking(nodeName):
                await onEvent(.nodeChecking(nodeName: nodeName))
            case let .nodeCompleted(nodeName, outcome, elapsedMs):
                await onEvent(.nodeCompleted(
                    nodeName: nodeName,
                    result: outcome.result,
                    googleLocation: outcome.googleLocation,
                    elapsedMs: elapsedMs))
            }
        }
    }

    func runDetailed(
        configData: Data,
        nodes: [String],
        target: BatchAIUnlockTarget,
        selectedNodes: [String: String] = [:],
        providerName: String? = nil,
        concurrency: Int = defaultConcurrency,
        fetch: @escaping @Sendable (URL, String) async throws -> GeminiPage = GeminiRegionProbe.fetchPage,
        onEvent: @escaping @Sendable (BatchAIUnlockDetailedEvent) async -> Void) async throws
    {
        let runner = IsolatedBatchProbeRunner(
            binary: self.binary,
            home: self.home,
            startupTimeout: self.startupTimeout,
            inactivityTimeout: self.inactivityTimeout,
            tempDirectoryPrefix: "miholens-batch-unlock-")

        try await runner.run(
            configData: configData,
            nodes: nodes,
            selectedNodes: selectedNodes,
            providerName: providerName,
            concurrency: concurrency,
            forceIPv6: false,
            probeNode: { _, proxyURL in
                await target.checkDetailedOutcome(proxy: proxyURL, fetch: fetch)
            },
            onSwitchError: { _, _ in
                BatchAIUnlockDetailedOutcome(
                    result: .unreachable,
                    googleLocation: target == .geminiAndGoogle ? .unreachable : nil,
                    observedIP: nil)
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
}
