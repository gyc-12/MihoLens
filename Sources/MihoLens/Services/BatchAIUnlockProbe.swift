import Darwin
import Foundation
import os
import Yams

enum BatchAIUnlockTarget: String, CaseIterable, Identifiable, Sendable {
    case geminiAndGoogle = "gemini_and_google"
    case googleLocation = "google_location"
    case chatGPT = "chatgpt"
    case claude = "claude"

    var id: Self { self }

    var titleKey: String {
        switch self {
        case .geminiAndGoogle: "ui.batch_unlock.target.gemini_and_google"
        case .googleLocation: "ui.batch_unlock.target.google_location"
        case .chatGPT: "ui.batch_unlock.target.chatgpt"
        case .claude: "ui.batch_unlock.target.claude"
        }
    }

    var displayName: String {
        switch self {
        case .geminiAndGoogle: "Gemini + Google"
        case .googleLocation: "Google Geo"
        case .chatGPT: "ChatGPT"
        case .claude: "Claude"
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

    func checkOutcome(
        proxy: URL,
        fetch: @escaping @Sendable (URL, String) async throws -> GeminiPage = GeminiRegionProbe.fetchPage) async
        -> (result: SiteCheckResult, googleLocation: SiteCheckResult?)
    {
        switch self {
        case .geminiAndGoogle:
            async let gemini = GeminiRegionProbe.check(proxy: proxy, fetch: fetch)
            async let google = GeminiRegionProbe.checkGoogleLocation(proxy: proxy, fetch: fetch)
            return await (gemini, google)
        case .googleLocation:
            return await (GeminiRegionProbe.checkGoogleLocation(proxy: proxy, fetch: fetch), nil)
        case .chatGPT:
            return await (GeminiRegionProbe.checkChatGPT(proxy: proxy, fetch: fetch), nil)
        case .claude:
            return await (NetworkDiagnosticsProbe.checkClaude(proxy: proxy, fetch: fetch), nil)
        }
    }

    func check(
        proxy: URL,
        fetch: @escaping @Sendable (URL, String) async throws -> GeminiPage = GeminiRegionProbe.fetchPage) async -> SiteCheckResult
    {
        await self.checkOutcome(proxy: proxy, fetch: fetch).result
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

    static func sortedItems(_ items: [BatchUnlockNodeItem]) -> [BatchUnlockNodeItem] {
        items.sorted { lhs, rhs in
            if lhs.status.sortTier != rhs.status.sortTier {
                return lhs.status.sortTier < rhs.status.sortTier
            }
            if lhs.status.isUnlocked, rhs.status.isUnlocked,
               let lms = lhs.status.elapsedMs, let rms = rhs.status.elapsedMs, lms != rms
            {
                return lms < rms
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
        var unlocked = Set(items.filter { $0.status.isUnlocked }.map(\.nodeName))
        guard !unlocked.isEmpty, let source else { return [] }
        switch source {
        case let .provider(name):
            unlocked.formIntersection(providers[name]?.proxies?.map(\.name) ?? [])
        case let .group(name):
            unlocked.formIntersection(groups.first { $0.name == name }?.all ?? [])
        }
        var seen = Set<String>()
        for detail in providers.values {
            for node in detail.proxies ?? [] where unlocked.contains(node.name) {
                if !seen.insert(node.name).inserted { unlocked.remove(node.name) }
            }
        }
        return groups.compactMap { group in
            guard let type = group.type?.lowercased(), ["selector", "select"].contains(type) else { return nil }
            let eligible = unlocked.intersection(group.all)
            guard !eligible.isEmpty else { return nil }
            return Self(id: group.name, current: group.now, eligible: eligible)
        }
    }
}

enum BatchAIUnlockEvent: Equatable, Sendable {
    case startingCore
    case running(workerCount: Int)
    case nodeChecking(nodeName: String)
    case nodeCompleted(nodeName: String, result: SiteCheckResult, googleLocation: SiteCheckResult? = nil, elapsedMs: Int)
}

enum BatchAIUnlockError: Error, Equatable, Sendable {
    case remoteTargetUnsupported
    case coreBinaryUnavailable
    case configUnavailable
    case noTestableNodes
    case probeStartupFailed(String)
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

private actor BatchNodeCursor {
    private let nodes: [String]
    private var nextIndex = 0
    private var lastProgress = ContinuousClock.now

    func markCompleted() { self.lastProgress = .now }

    /// Measure inactivity, not the duration of a large batch. Sleeping releases the actor.
    func watchForStall(timeout: Duration) async throws {
        while true {
            try Task.checkCancellation()
            let deadline = self.lastProgress + timeout
            guard ContinuousClock.now < deadline else { throw BatchAIUnlockError.probeStalled }
            try await Task.sleep(until: deadline, clock: .continuous)
        }
    }

    init(nodes: [String]) {
        self.nodes = nodes
    }

    func next() -> String? {
        guard self.nextIndex < self.nodes.count else { return nil }
        let node = self.nodes[self.nextIndex]
        self.nextIndex += 1
        return node
    }
}

/// Runs concurrent per-node AI unlock checks in an isolated temporary mihomo instance using dedicated loopback listeners.
struct BatchAIUnlockProbe: Sendable {
    static let defaultConcurrency = 5
    static let maxConcurrency = 8
    static let workerGroupPrefix = "__miholens_unlock_"
    static let listenerNamePrefix = "cb-unlock-"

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

    struct PreparedProbeConfig {
        let yaml: String
        let expectedProviders: Set<String>
        let workerSpecs: [(index: Int, listenerName: String, groupName: String)]
    }

    static func buildProbeConfig(
        configData: Data,
        home: URL,
        tempDirectory: URL,
        selectedNodes: [String: String],
        workerCount: Int,
        secret: String,
        providerName: String? = nil) throws -> PreparedProbeConfig
    {
        let service = NativeProxyProviderService()
        let root = try service.expandedConfig(configData)
        var definitions = try service.providerFields(root)

        var config: Node = [
            "external-controller": "127.0.0.1:0",
            "secret": Node(secret),
            "log-level": "info",
            "mode": "rule",
        ]
        for key in ["proxies", "proxy-groups", "hosts", "ipv6", "tls"] {
            if let value = root[key] {
                config[key] = value
            }
        }

        for index in definitions.indices {
            var value = definitions[index].1
            let type = value["type"]?.string
            if type == "http" || type == "file" {
                let target = tempDirectory.appendingPathComponent("provider-\(index).yaml")
                if let original = ProxyProviderProbe.cacheURL(of: value, home: home)?.resolvingSymlinksInPath(),
                   (try? original.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                   FileManager.default.isReadableFile(atPath: original.path)
                {
                    try FileManager.default.copyItem(at: original, to: target)
                    value["path"] = Node(target.lastPathComponent)
                } else if type == "http" {
                    value["path"] = Node(target.lastPathComponent)
                }
                value["interval"] = 0
            }
            value["health-check"] = ["enable": self.falseNode]
            definitions[index].1 = value
        }

        if !definitions.isEmpty {
            config["proxy-providers"] = Node(definitions.map { (Node($0.0, Tag(.str), .singleQuoted), $0.1) })
        }

        var existingGroupNames: [String] = []
        var sanitizedGroups: [Node] = []
        if let groups = config["proxy-groups"]?.array() {
            sanitizedGroups = groups.map { original in
                var group = original
                if let name = group["name"]?.string {
                    existingGroupNames.append(name)
                    if let selected = selectedNodes[name],
                       group["type"]?.string == "select",
                       var proxies = group["proxies"]?.array(),
                       let idx = proxies.firstIndex(where: { $0.string == selected }),
                       idx > 0
                    {
                        let chosen = proxies.remove(at: idx)
                        proxies.insert(chosen, at: 0)
                        group["proxies"] = Node(proxies, .implicit, .block)
                    }
                }
                group["url"] = "http://127.0.0.1:1/"
                group["interval"] = 86400
                return group
            }
        }

        let scopedProvider: String? = if let providerName, definitions.contains(where: { $0.0 == providerName }) {
            providerName
        } else {
            nil
        }

        let clampedWorkers = max(1, min(self.maxConcurrency, workerCount))
        var workerSpecs: [(index: Int, listenerName: String, groupName: String)] = []
        var listeners: [Node] = []

        var baseWorkerProxies = existingGroupNames.map { Node($0) }
        baseWorkerProxies.append(Node("DIRECT"))

        for idx in 0..<clampedWorkers {
            let groupName = "\(self.workerGroupPrefix)\(idx)"
            let listenerName = "\(self.listenerNamePrefix)\(idx)"
            workerSpecs.append((idx, listenerName, groupName))

            let workerGroup: Node
            if let scopedProvider {
                workerGroup = [
                    "name": Node(groupName),
                    "type": "select",
                    "use": Node([Node(scopedProvider)], .implicit, .block),
                    "proxies": Node([Node("DIRECT")], .implicit, .block),
                ]
            } else {
                workerGroup = [
                    "name": Node(groupName),
                    "type": "select",
                    "include-all": self.trueNode,
                    "proxies": Node(baseWorkerProxies, .implicit, .block),
                ]
            }
            sanitizedGroups.append(workerGroup)

            let listener: Node = [
                "name": Node(listenerName),
                "type": "http",
                "port": Node("0", Tag(.int)),
                "listen": "127.0.0.1",
                "proxy": Node(groupName),
            ]
            listeners.append(listener)
        }

        config["proxy-groups"] = Node(sanitizedGroups, .implicit, .block)
        config["listeners"] = Node(listeners, .implicit, .block)
        config["rules"] = Node([Node("MATCH,DIRECT")], .implicit, .block)

        let yaml = try service.renderConfig(config)
        let expectedProviders: Set<String> = if let scopedProvider {
            [scopedProvider]
        } else {
            Set(definitions.map(\.0))
        }
        return PreparedProbeConfig(
            yaml: yaml,
            expectedProviders: expectedProviders,
            workerSpecs: workerSpecs)
    }

    static func parseControllerPort(from logText: String) -> UInt16? {
        guard let range = logText.range(of: "RESTful API listening at: 127.0.0.1:") else { return nil }
        let digits = logText[range.upperBound...].prefix(while: \.isNumber)
        guard let port = UInt16(digits), port > 0 else { return nil }
        return port
    }

    static func parseListenerPort(named listenerName: String, from logText: String) -> UInt16? {
        let marker = "HTTP[\(listenerName)] proxy listening at: 127.0.0.1:"
        guard let range = logText.range(of: marker) else { return nil }
        let digits = logText[range.upperBound...].prefix(while: \.isNumber)
        guard let port = UInt16(digits), port > 0 else { return nil }
        return port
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
        guard !nodes.isEmpty else { throw BatchAIUnlockError.noTestableNodes }
        guard FileManager.default.isExecutableFile(atPath: self.binary) else {
            throw BatchAIUnlockError.coreBinaryUnavailable
        }

        await onEvent(.startingCore)

        let workerCount = min(max(1, min(Self.maxConcurrency, concurrency)), nodes.count)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("miholens-batch-unlock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }

        let secret = UUID().uuidString
        let prepared = try Self.buildProbeConfig(
            configData: configData,
            home: self.home,
            tempDirectory: directory,
            selectedNodes: selectedNodes,
            workerCount: workerCount,
            secret: secret,
            providerName: providerName)

        let configFile = directory.appendingPathComponent("config.yaml")
        let logFile = directory.appendingPathComponent("probe.log")
        try Data(prepared.yaml.utf8).write(to: configFile)
        guard FileManager.default.createFile(
            atPath: logFile.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600])
        else {
            throw BatchAIUnlockError.probeStartupFailed("Unable to create probe log file.")
        }

        let handle = try FileHandle(forWritingTo: logFile)
        defer { try? handle.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: self.binary)
        process.currentDirectoryURL = directory
        process.arguments = ["-d", directory.path, "-f", configFile.path]
        process.environment = ProcessInfo.processInfo.environment.filter { key, _ in
            !key.hasPrefix("CLASH_") && !key.lowercased().hasSuffix("_proxy")
        }
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        let stopped = OSAllocatedUnfairLock(initialState: false)
        @Sendable func stopTemporaryCore() {
            let shouldStop = stopped.withLock { didStop in
                guard !didStop else { return false }
                didStop = true
                return true
            }
            if shouldStop, process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
        defer { stopTemporaryCore() }

        let (client, workers) = try await self.waitUntilReady(
            process: process,
            logFile: logFile,
            secret: secret,
            prepared: prepared)

        try Task.checkCancellation()
        await onEvent(.running(workerCount: workers.count))

        let cursor = BatchNodeCursor(nodes: nodes)
        try await withThrowingTaskGroup(of: Void.self) { group in
            // Unlike waitForAll(), next() propagates the watchdog failure immediately
            // so the group cancels in-flight requests before unwinding the core's defer.
            group.addTask {
                // Release our own temporary child even if a blocked worker is slow to cancel.
                defer { stopTemporaryCore() }
                try await cursor.watchForStall(timeout: self.inactivityTimeout)
            }
            defer { group.cancelAll() }
            for worker in workers {
                group.addTask {
                    while let node = await cursor.next() {
                        try Task.checkCancellation()
                        await onEvent(.nodeChecking(nodeName: node))
                        let startedAt = ContinuousClock.now
                        let outcome: (result: SiteCheckResult, googleLocation: SiteCheckResult?)
                        do {
                            try await client.requestNoResponse(.switchProxy(name: worker.groupName, target: node))
                            try Task.checkCancellation()
                            outcome = await target.checkOutcome(proxy: worker.proxyURL, fetch: fetch)
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            outcome = (.unreachable, target == .geminiAndGoogle ? .unreachable : nil)
                        }
                        try Task.checkCancellation()
                        let elapsed = ContinuousClock.now - startedAt
                        let elapsedMs = max(1, Int(elapsed.components.seconds * 1000)
                            + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
                        await cursor.markCompleted()
                        await onEvent(.nodeCompleted(
                            nodeName: node,
                            result: outcome.result,
                            googleLocation: outcome.googleLocation,
                            elapsedMs: elapsedMs))
                    }
                }
            }
            for _ in workers { try await group.next() }
            try Task.checkCancellation()
        }
    }

    private func waitUntilReady(
        process: Process,
        logFile: URL,
        secret: String,
        prepared: PreparedProbeConfig) async throws -> (MihomoAPIService, [BatchUnlockWorkerSlot])
    {
        let clock = ContinuousClock()
        let deadline = clock.now + self.startupTimeout
        var client: MihomoAPIService?
        var resolvedSlots: [Int: BatchUnlockWorkerSlot] = [:]

        while clock.now < deadline, process.isRunning {
            try Task.checkCancellation()
            let text = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""

            if client == nil, let ctrlPort = Self.parseControllerPort(from: text) {
                client = MihomoAPIService(controller: "127.0.0.1:\(ctrlPort)", secret: secret)
            }

            for spec in prepared.workerSpecs where resolvedSlots[spec.index] == nil {
                if let port = Self.parseListenerPort(named: spec.listenerName, from: text) {
                    resolvedSlots[spec.index] = BatchUnlockWorkerSlot(
                        index: spec.index,
                        listenerName: spec.listenerName,
                        groupName: spec.groupName,
                        port: port)
                }
            }

            if let client, resolvedSlots.count == prepared.workerSpecs.count {
                let providersReady: Bool
                if prepared.expectedProviders.isEmpty {
                    providersReady = true
                } else if let summary: ProviderSummary = try? await client.request(.proxyProviders) {
                    let failed = prepared.expectedProviders.filter {
                        text.contains("initial proxy provider \($0) error:")
                    }
                    let loaded = prepared.expectedProviders.filter {
                        !(summary.providers[$0]?.proxies ?? []).isEmpty
                    }
                    providersReady = loaded.count + failed.count >= prepared.expectedProviders.count
                } else {
                    providersReady = false
                }

                if providersReady, let _: ProxyGroupsResponse = try? await client.request(.proxies) {
                    let ordered = prepared.workerSpecs.compactMap { resolvedSlots[$0.index] }
                    return (client, ordered)
                }
            }

            try await Task.sleep(for: .milliseconds(120))
        }

        let tail = ((try? String(contentsOf: logFile, encoding: .utf8)) ?? "")
            .split(separator: "\n")
            .suffix(6)
            .joined(separator: " | ")
        throw BatchAIUnlockError.probeStartupFailed(tail.isEmpty ? "Probe core exited before listeners became ready." : tail)
    }

    private static var falseNode: Node { Node("false", Tag(.bool)) }
    private static var trueNode: Node { Node("true", Tag(.bool)) }
}
