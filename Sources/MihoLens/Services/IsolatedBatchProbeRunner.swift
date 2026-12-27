import Darwin
import Foundation
import os
import Yams

enum IsolatedBatchProbeLifecycleEvent: Equatable, Sendable {
    case startingCore
    case running(workerCount: Int)
    case nodeChecking(nodeName: String)
}

private actor IsolatedBatchNodeCursor {
    private let nodes: [String]
    private var nextIndex = 0
    private var lastProgress = ContinuousClock.now

    init(nodes: [String]) {
        self.nodes = nodes
    }

    func markCompleted() {
        self.lastProgress = .now
    }

    /// Measure inactivity, not the duration of a large batch. Sleeping releases the actor.
    func watchForStall(timeout: Duration) async throws {
        while true {
            try Task.checkCancellation()
            let deadline = self.lastProgress + timeout
            guard ContinuousClock.now < deadline else { throw BatchAIUnlockError.probeStalled }
            try await Task.sleep(until: deadline, clock: .continuous)
        }
    }

    func next() -> String? {
        guard self.nextIndex < self.nodes.count else { return nil }
        let node = self.nodes[self.nextIndex]
        self.nextIndex += 1
        return node
    }
}

/// Runs concurrent per-node probes inside an isolated temporary mihomo instance with dedicated loopback HTTP listeners.
struct IsolatedBatchProbeRunner: Sendable {
    static let maxConcurrency = 8
    static let workerGroupPrefix = "__miholens_unlock_"
    static let listenerNamePrefix = "cb-unlock-"

    let binary: String
    let home: URL
    let startupTimeout: Duration
    let inactivityTimeout: Duration
    let tempDirectoryPrefix: String

    init(
        binary: String,
        home: URL,
        startupTimeout: Duration = .seconds(25),
        inactivityTimeout: Duration = .seconds(90),
        tempDirectoryPrefix: String = "miholens-batch-probe-")
    {
        self.binary = binary
        self.home = home
        self.startupTimeout = startupTimeout
        self.inactivityTimeout = inactivityTimeout
        self.tempDirectoryPrefix = tempDirectoryPrefix
    }

    struct PreparedProbeConfig {
        let yaml: String
        let expectedProviders: Set<String>
        let selectedSelectors: [String: String]
        let workerSpecs: [(index: Int, listenerName: String, groupName: String)]
    }

    static func buildProbeConfig(
        configData: Data,
        home: URL,
        tempDirectory: URL,
        selectedNodes: [String: String],
        workerCount: Int,
        secret: String,
        providerName: String? = nil,
        forceIPv6: Bool = false) throws -> PreparedProbeConfig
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
        if forceIPv6 {
            config["ipv6"] = self.trueNode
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
        var selectedSelectors: [String: String] = [:]
        var sanitizedGroups: [Node] = []
        if let groups = config["proxy-groups"]?.array() {
            sanitizedGroups = groups.map { original in
                var group = original
                if let name = group["name"]?.string {
                    existingGroupNames.append(name)
                    if let selected = selectedNodes[name], !selected.isEmpty,
                       group["type"]?.string?.lowercased() == "select"
                    {
                        // The selected member can also come from use / include-all, not only a static proxies array.
                        selectedSelectors[name] = selected
                        group["default-selected"] = Node(selected, Tag(.str), .singleQuoted)
                        // Keep the existing static-member ordering for older cores.
                        if var proxies = group["proxies"]?.array(),
                           let idx = proxies.firstIndex(where: { $0.string == selected }), idx > 0 {
                            let chosen = proxies.remove(at: idx)
                            proxies.insert(chosen, at: 0)
                            group["proxies"] = Node(proxies, .implicit, .block)
                        }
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
            selectedSelectors: selectedSelectors,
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

    func run<Outcome: Sendable>(
        configData: Data,
        nodes: [String],
        selectedNodes: [String: String] = [:],
        providerName: String? = nil,
        concurrency: Int,
        forceIPv6: Bool = false,
        probeNode: @escaping @Sendable (_ nodeName: String, _ proxyURL: URL) async throws -> Outcome,
        onSwitchError: @escaping @Sendable (_ nodeName: String, _ error: Error) -> Outcome,
        onLifecycle: @escaping @Sendable (IsolatedBatchProbeLifecycleEvent) async -> Void,
        onNodeCompleted: @escaping @Sendable (_ nodeName: String, _ outcome: Outcome, _ elapsedMs: Int) async -> Void) async throws
    {
        guard !nodes.isEmpty else { throw BatchAIUnlockError.noTestableNodes }
        guard FileManager.default.isExecutableFile(atPath: self.binary) else {
            throw BatchAIUnlockError.coreBinaryUnavailable
        }

        await onLifecycle(.startingCore)

        let workerCount = min(max(1, min(Self.maxConcurrency, concurrency)), nodes.count)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(self.tempDirectoryPrefix)\(UUID().uuidString)", isDirectory: true)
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
            providerName: providerName,
            forceIPv6: forceIPv6)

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

        // A fresh process has no saved selection state. Verify and restore real selector choices
        // in the isolated controller before permitting any per-node probe.
        let observedGroups: [String: ProxyGroup] = if selectedNodes.isEmpty {
            [:]
        } else {
            try await Self.restoreSelectedSelectors(prepared.selectedSelectors, client: client)
        }
        let routeExpectations = Dictionary(nodes.map {
            ($0, Self.expectedRoute(from: $0, selections: selectedNodes, observed: observedGroups))
        }, uniquingKeysWith: { first, _ in first })
        try Task.checkCancellation()
        await onLifecycle(.running(workerCount: workers.count))

        let cursor = IsolatedBatchNodeCursor(nodes: nodes)
        try await withThrowingTaskGroup(of: Void.self) { group in
            // Unlike waitForAll(), next() propagates the watchdog failure immediately
            // so the group cancels in-flight requests before unwinding the core's defer.
            group.addTask {
                defer { stopTemporaryCore() }
                try await cursor.watchForStall(timeout: self.inactivityTimeout)
            }
            defer { group.cancelAll() }
            for worker in workers {
                group.addTask {
                    while let node = await cursor.next() {
                        try Task.checkCancellation()
                        await onLifecycle(.nodeChecking(nodeName: node))
                        let startedAt = ContinuousClock.now
                        let outcome: Outcome
                        do {
                            try await client.requestNoResponse(.switchProxy(name: worker.groupName, target: node))
                            try Task.checkCancellation()
                            let expectedRoute = routeExpectations[node] ?? [:]
                            // Do not report another route's result when an automatic dependency differs
                            // or a referenced selection cannot be kept on the captured path.
                            try await Self.verifyRoute(expectedRoute, client: client)
                            let measured = try await probeNode(node, worker.proxyURL)
                            try await Self.verifyRoute(expectedRoute, client: client)
                            outcome = measured
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            outcome = onSwitchError(node, error)
                        }
                        try Task.checkCancellation()
                        let elapsed = ContinuousClock.now - startedAt
                        let elapsedMs = max(1, Int(elapsed.components.seconds * 1000)
                            + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
                        await cursor.markCompleted()
                        await onNodeCompleted(node, outcome, elapsedMs)
                    }
                }
            }
            for _ in workers { try await group.next() }
            try Task.checkCancellation()
        }
    }

    static func expectedRoute(from node: String, selections: [String: String],
                              observed: [String: ProxyGroup]) -> [String: String] {
        var pending = [node]
        var seen = Set<String>()
        var expected: [String: String] = [:]
        while let name = pending.popLast() {
            guard seen.insert(name).inserted else { continue }
            if let current = selections[name] {
                expected[name] = current
                pending.append(current)
            }
            if let dialer = observed[name]?.dialerProxy { pending.append(dialer) }
        }
        return expected
    }

    private static func verifyRoute(_ expected: [String: String], client: any MihomoAPITransporting) async throws {
        guard !expected.isEmpty else { return }
        let actual: ProxyGroupsResponse = try await client.request(.proxies)
        try Task.checkCancellation()
        guard self.matchesSelections(expected, in: actual.proxies) else { throw BatchAIUnlockError.routeSelectionMismatch }
    }

    private static func matchesSelections(_ expected: [String: String], in groups: [String: ProxyGroup]) -> Bool {
        expected.allSatisfy { groups[$0.key]?.now == $0.value && groups[$0.key]?.all.contains($0.value) == true }
    }

    static func restoreSelectedSelectors(_ expected: [String: String],
                                         client: any MihomoAPITransporting) async throws -> [String: ProxyGroup] {
        do {
            let before: ProxyGroupsResponse = try await client.request(.proxies)
            if expected.isEmpty { return before.proxies }
            for (group, target) in expected.sorted(by: { $0.key < $1.key }) {
                try Task.checkCancellation()
                guard let proxy = before.proxies[group], ["selector", "select"].contains(proxy.type?.lowercased() ?? ""),
                      proxy.all.contains(target) else { throw BatchAIUnlockError.routeSelectionMismatch }
                if proxy.now != target {
                    try await client.requestNoResponse(.switchProxy(name: group, target: target))
                }
            }
            let after: ProxyGroupsResponse = try await client.request(.proxies)
            guard self.matchesSelections(expected, in: after.proxies) else { throw BatchAIUnlockError.routeSelectionMismatch }
            return after.proxies
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw BatchAIUnlockError.routeSelectionMismatch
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
                    providersReady = loaded.union(failed).isSuperset(of: prepared.expectedProviders)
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
