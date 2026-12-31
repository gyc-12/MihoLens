import AppKit

struct ProxySelectionSummary: Equatable {
    let inlineText: String
    let fullChainText: String
}

@MainActor
extension AppViewModel {
    func switchMode(to target: CoreMode) async {
        guard !self.isProxyProviderSaving else { return }
        if !isModeSwitchEnabled || modeSwitchInFlight || target == currentMode {
            return
        }
        if !isRemoteTarget {
            let session = connectionsStore.sessionID
            guard await saveLocalCoreSettings(["mode": .string(target.rawValue)], label: "mode") else {
                if let message = settingsErrorMessage {
                    statusItemBanner = StatusItemBanner(symbolName: "exclamationmark.triangle.fill",
                        title: tr("log.action_name.switch_mode", target.rawValue), primaryDetail: message, secondaryDetail: nil)
                }
                return
            }
            if autoCloseConnectionsOnSwitch, connectionsStore.sessionID == session {
                try? await clientOrThrow().requestNoResponse(.closeAllConnections)
            }
            return
        }
        let controllerSession = self.controllerSessionID
        modeSwitchInFlight = true
        defer {
            if self.controllerSessionID == controllerSession { modeSwitchInFlight = false }
        }

        let previous = currentMode
        let session = self.connectionsStore.sessionID
        currentMode = target
        persistEditableSettingsSnapshot()

        do {
            let client = try self.clientOrThrow()
            try await client.requestNoResponse(.patchConfigs(body: ["mode": .string(target.rawValue)]))
            if self.autoCloseConnectionsOnSwitch, self.connectionsStore.sessionID == session {
                try? await client.requestNoResponse(.closeAllConnections)
            }
        } catch {
            guard self.connectionsStore.sessionID == session else { return }
            currentMode = previous
            persistEditableSettingsSnapshot()
            appendLog(
                level: "error",
                message: tr(
                    "log.action.failed",
                    tr("log.action_name.switch_mode", target.rawValue),
                    error.localizedDescription))
        }
    }

    func toggleSystemProxy(_ enabled: Bool) async {
        guard !self.isProxySyncing, !self.isConfiguringConnectionTarget, !self.isCoreActionProcessing else { return }
        var shouldRefreshStatusAfterSync = false
        do {
            isProxySyncing = true
            self.systemProxyEnableIntentInFlight = enabled
            self.clearSystemProxyOpenFailureHint()
            defer {
                isProxySyncing = false
                self.systemProxyEnableIntentInFlight = false
            }

            if enabled {
                let target = try await resolveSystemProxyTargetFromRuntimeConfig()
                guard self.isRemoteTarget || self.processManager.isRunning else { return }
                try await enableManagedSystemProxy(host: target.host, ports: target.ports)
                try await self.applyCurrentSystemProxyExceptionsIfNeeded()
                guard self.managedProxyTarget != nil else { return }
                systemProxyActiveDisplay = self.buildSystemProxyDisplayString(host: target.host, ports: target.ports)
            } else {
                if let target = self.managedProxyTarget {
                    try await self.clearManagedSystemProxy(target)
                }
                self.isSystemProxyEnabled = false
                self.forgetSystemProxyRecovery()
                systemProxyActiveDisplay = nil
            }

            guard self.isSystemProxyEnabled == enabled else { return }
            self.clearSystemProxyOpenFailureHint()
            self.systemProxyHelperFailureReason = nil
            self.systemProxyHelperFailureMessage = nil
            if enabled {
                await self.refreshSystemProxyHelperRuntimeSnapshot()
                appendLog(level: "info", message: tr("log.system_proxy.toggled", tr("log.system_proxy.enabled")))
            } else {
                self.resetSystemProxyObservedState()
            }
        } catch is CancellationError {
            return
        } catch {
            let errorMessage = systemProxyErrorMessage(error)
            appendLog(level: "error", message: tr("log.system_proxy.toggle_failed", errorMessage))
            if enabled {
                self.updateSystemProxyOpenFailureHint(for: error)
            } else {
                self.systemProxyOpenFailureHint = tr("log.system_proxy.cleanup_failed", errorMessage)
            }
            await self.refreshSystemProxyHelperStatus()
            if enabled || self.isSystemProxyEnabled {
                shouldRefreshStatusAfterSync = true
            } else {
                self.resetSystemProxyObservedState()
            }
        }
        if shouldRefreshStatusAfterSync {
            await refreshSystemProxyStatus()
        }
    }

    func copyProxyCommand() {
        self.copyLocalProxyCommand()
    }

    func copyLocalProxyCommand() {
        self.copyProxyCommand(host: "127.0.0.1")
    }

    func copyManagedEndpointProxyCommand() {
        self.copyProxyCommand(host: self.managedEndpointProxyCommandHost())
    }

    func localProxyCommandTargetDisplay() -> String {
        let ports = currentSystemProxyPortsFromState()
        return self.buildSystemProxyDisplayString(host: "127.0.0.1", ports: ports) ?? "127.0.0.1"
    }

    func localProxyCommandHostDisplay() -> String {
        "127.0.0.1"
    }

    func managedEndpointProxyCommandTargetDisplay() -> String {
        let ports = currentSystemProxyPortsFromState()
        let host = self.managedEndpointProxyCommandHost()
        return self.buildSystemProxyDisplayString(host: host, ports: ports) ?? host
    }

    func managedEndpointProxyCommandHostDisplay() -> String {
        self.managedEndpointProxyCommandHost()
    }

    nonisolated static func terminalProxyCommand(host: String, ports: SystemProxyPorts) -> String? {
        guard let host = host.trimmedNonEmpty, ports.hasEnabledPort else { return nil }
        let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        var variables: [String] = []
        if let port = ports.httpsPort { variables.append("https_proxy=http://\(address):\(port)") }
        if let port = ports.httpPort { variables.append("http_proxy=http://\(address):\(port)") }
        if let port = ports.socksPort { variables.append("all_proxy=socks5://\(address):\(port)") }
        return "export " + variables.joined(separator: " ")
    }

    private func copyProxyCommand(host: String) {
        let ports = currentSystemProxyPortsFromState()
        guard let script = Self.terminalProxyCommand(host: host, ports: ports) else { return }
        copyTextToPasteboard(script)
        appendLog(level: "info", message: tr("log.proxy_export.copied"))
        self.statusItemBanner = StatusItemBanner(
            symbolName: "doc.on.clipboard.fill",
            title: tr("ui.banner.copied.title"),
            primaryDetail: self.buildSystemProxyDisplayString(host: host, ports: ports) ?? host,
            secondaryDetail: nil)
    }

    func switchProxy(group: String, target: String) async {
        _ = await changeSelection(group: group, target: target)
    }

    func restoreAutomaticSelection(group: String) async -> Bool {
        guard let current = proxyGroups.first(where: { $0.name == group }),
              current.isAutomaticGroup, current.fixed != nil else { return false }
        return await changeSelection(group: group, target: nil)
    }

    private func changeSelection(group: String, target: String?) async -> Bool {
        let controller = controllerSessionID
        guard !isQuickRuleSaving, !isProxyProviderSaving, pendingSelections[group] != controller else { return false }
        pendingSelections[group] = controller
        defer { if pendingSelections[group] == controller { pendingSelections[group] = nil } }
        let generation = proxyProviderPresentationGeneration
        let previous = proxyGroups.first { $0.name == group }?.now
        let session = connectionsStore.sessionID
        func current() -> Bool {
            isCurrentControllerSession(controller) && connectionsStore.sessionID == session &&
                generation == proxyProviderPresentationGeneration && !Task.isCancelled
        }
        let title = target.map { tr("log.action_name.switch_proxy", group, $0) } ?? tr("ui.selection.restore")
        let confirmed = await runNoResponseAction(title) {
            let client = try self.clientOrThrow()
            // Only connections that predate the change can be eligible for cleanup.
            var ids: [String] = []
            if self.autoCloseConnectionsOnSwitch, previous != nil, previous != target {
                let active: [ConnectionSummary]
                if self.connectionsStore.hasLiveSnapshot, !self.connectionsStore.connections.isEmpty {
                    active = self.connectionsStore.connections
                } else {
                    let snapshot: ConnectionsSnapshot? = try? await client.request(.getConnections)
                    active = snapshot?.connections ?? []
                }
                ids = ConnectionScope.group(group).matchingIDs(in: active)
            }
            guard current() else { throw QuickRuleError.contextChanged }
            let endpoint: Endpoint = target.map { .switchProxy(name: group, target: $0) } ?? .unfixProxy(name: group)
            try await client.requestNoResponse(endpoint)
            guard current() else { throw QuickRuleError.contextChanged }
            let response: ProxyGroupsResponse = try await client.request(.proxies)
            guard current() else { throw QuickRuleError.contextChanged }
            self.applyProxyGroupsResponse(response, proxyProviders: nil)
            guard let updated = response.proxies[group], let now = updated.now.trimmedNonEmpty,
                  target.map({ $0 == now }) ?? (updated.isAutomaticGroup && updated.reportsFixed && updated.fixed == nil)
            else { throw SelectionUnconfirmed(message: self.tr("ui.selection.unconfirmed")) }
            if self.autoCloseConnectionsOnSwitch, previous != now, !ids.isEmpty {
                _ = await self.closeConnections(ids, client: client, session: session)
            }
        }
        if !confirmed, current() {
            statusItemBanner = StatusItemBanner(symbolName: "exclamationmark.triangle", title: title,
                                                primaryDetail: tr("ui.selection.unconfirmed"), secondaryDetail: nil)
        }
        return confirmed
    }

    private struct SelectionUnconfirmed: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func refreshGroupLatency(_ group: ProxyGroup, syncHistory: Bool = true, expectedGeneration: Int? = nil) async {
        if let expectedGeneration, expectedGeneration != self.proxyProviderPresentationGeneration { return }
        guard !self.isQuickRuleSaving, !self.groupLatencyLoading.contains(group.name) else { return }
        let session = self.controllerSessionID
        let generation = self.proxyProviderPresentationGeneration
        groupLatencyLoading.insert(group.name)
        defer {
            if self.controllerSessionID == session { groupLatencyLoading.remove(group.name) }
        }

        let testURL = self.healthcheckSettings(for: group).url ?? defaultHealthcheckURL
        let timeout = group.timeout.flatMap { $0 > 0 ? $0 : nil } ?? defaultHealthcheckTimeoutMilliseconds
        var measured = false
        await runRefresh {
            let response: GroupDelayMeasurement
            do {
                response = try await self.clientOrThrow().request(.groupDelay(name: group.name, url: testURL, timeout: timeout))
            } catch APIError.statusCode(404, _) {
                guard generation == self.proxyProviderPresentationGeneration else { return }
                self.appendLog(level: "warning", message: self.tr("log.latency.group_missing"))
                measured = true
                return
            } catch APIError.statusCode(let status, _) where status == 504 || status == 503 {
                measured = true
                return
            }
            guard generation == self.proxyProviderPresentationGeneration else { return }
            measured = true
            self.applyMeasuredNodeDelays(response.values, testURL: testURL)
        }
        if syncHistory, measured, generation == self.proxyProviderPresentationGeneration { await refreshProxyGroups() }
    }

    func refreshAllGroupLatencies(includeHiddenGroups: Bool = false) async {
        let modeScopedGroups = self.currentMode == .global
            ? self.proxyGroups
            : self.proxyGroups.filter { $0.name.caseInsensitiveCompare("GLOBAL") != .orderedSame }
        let groups = includeHiddenGroups
            ? modeScopedGroups
            : modeScopedGroups.filter { $0.hidden != true }
        let generation = self.proxyProviderPresentationGeneration
        await withTaskGroup(of: Void.self) { taskGroup in
            for group in groups {
                taskGroup.addTask { [weak self] in
                    await self?.refreshGroupLatency(group, syncHistory: false, expectedGeneration: generation)
                }
            }
        }
        if !groups.isEmpty, generation == self.proxyProviderPresentationGeneration { await refreshProxyGroups() }
    }

    func isProxyLatencyTesting(group: String, node: String) -> Bool {
        self.proxyLatencyTesting.contains(ProxyLatencyTestKey(group: group, node: node))
    }

    func refreshProxyLatency(group: String, node: String) async {
        let key = ProxyLatencyTestKey(group: group, node: node)
        guard !self.isQuickRuleSaving, !self.proxyLatencyTesting.contains(key) else { return }
        let session = self.controllerSessionID
        let generation = self.proxyProviderPresentationGeneration

        self.proxyLatencyTesting.insert(key)
        defer {
            if self.controllerSessionID == session { self.proxyLatencyTesting.remove(key) }
        }

        let proxyGroup = self.proxyGroups.first { $0.name == group }
        let testURL = proxyGroup.flatMap { self.healthcheckSettings(for: $0).url } ?? defaultHealthcheckURL
        let timeout = proxyGroup?.timeout.flatMap { $0 > 0 ? $0 : nil } ?? defaultHealthcheckTimeoutMilliseconds

        var needsCoreHistory = false
        await runRefresh {
            let response: DelayMeasurement
            do {
                let client = try self.clientOrThrow()
                do {
                    response = try await client.request(.proxyDelay(name: node, url: testURL, timeout: timeout))
                } catch APIError.statusCode(404, _) {
                    guard generation == self.proxyProviderPresentationGeneration else { return }
                    // A provider node need not exist in the controller's top-level proxy map.
                    let owners = self.proxyProvidersDetail.filter { $0.value.proxies?.contains { $0.name == node } == true }
                    guard owners.count == 1, let owner = owners.first?.key else {
                        self.appendLog(level: "warning", message: self.tr("log.latency.node_missing"))
                        needsCoreHistory = true
                        return
                    }
                    response = try await client.request(.proxyProviderProxyHealthcheck(
                        provider: owner, proxy: node, url: testURL, timeout: timeout))
                }
            } catch APIError.statusCode(404, _) {
                guard generation == self.proxyProviderPresentationGeneration else { return }
                self.appendLog(level: "warning", message: self.tr("log.latency.node_missing"))
                needsCoreHistory = true
                return
            } catch APIError.statusCode(let status, _) where status == 504 || status == 503 {
                needsCoreHistory = true
                return
            }
            guard generation == self.proxyProviderPresentationGeneration, let value = response.value else { return }
            needsCoreHistory = value == 0
            self.applyMeasuredNodeDelays([node: value], testURL: testURL)
        }
        if needsCoreHistory, generation == self.proxyProviderPresentationGeneration { await refreshProxyGroups() }
    }

    func applyMeasuredNodeDelays(_ delays: [String: Int], testURL: String, measuredAt: Date = Date()) {
        guard !delays.isEmpty else { return }

        var samples = self.proxyLatencyHistory
        for (name, delay) in delays {
            if delay > 0 { self.proxyStore.timedOutNodes.remove(name) }
            samples[name] = ProxyLatencySample.merge(
                api: [ProxyLatencySample(delay: delay, time: measuredAt, testURL: testURL)], previous: samples[name] ?? [])
        }
        self.proxyLatencyHistory = samples
    }

    func foldedNodes(in group: ProxyGroup) -> Set<String> {
        guard foldTimeoutNodes else { return [] }
        return proxyStore.timedOutNodes.intersection(group.all).subtracting(proxyGroups.map(\.name)).subtracting([group.now].compactMap { $0 })
    }

    func delayText(group: String, node: String, fallbackToGroupHistory: Bool = false) -> String {
        guard let value = delayValue(
            group: group,
            node: node,
            fallbackToGroupHistory: fallbackToGroupHistory)
        else { return tr("ui.common.unknown") }
        if value == 0 {
            return tr("ui.common.timeout")
        }
        return tr("ui.common.latency_ms", value)
    }

    func delayValue(group: String, node: String, fallbackToGroupHistory: Bool = false) -> Int? {
        self.latencySamples(group: group, node: node, fallbackToGroupHistory: fallbackToGroupHistory).last?.delay
    }

    func delaySamples(group: String, node: String, fallbackToGroupHistory: Bool = false) -> [Int] {
        self.latencySamples(group: group, node: node, fallbackToGroupHistory: fallbackToGroupHistory).map(\.delay)
    }

    func latencySamples(group: String, node: String, fallbackToGroupHistory: Bool = false) -> [ProxyLatencySample] {
        for name in self.proxySelectionChain(startingAt: node).reversed() {
            if let samples = self.proxyLatencyHistory[name], !samples.isEmpty {
                return samples
            }
        }
        if fallbackToGroupHistory {
            for name in self.proxySelectionChain(startingAt: group).reversed() {
                if let samples = self.proxyLatencyHistory[name], !samples.isEmpty {
                    return samples
                }
            }
        }
        return []
    }

    func proxySelectionChain(startingAt start: String) -> [String] {
        var chain: [String] = []
        var current = start
        var seen = Set<String>()
        while seen.insert(current).inserted {
            chain.append(current)
            guard let next = self.proxyStore.groupSelections[current] else { break }
            current = next
        }
        return chain
    }

    nonisolated static func formattedSelectionSummary(chain: [String]) -> ProxySelectionSummary? {
        guard chain.count > 1 else { return nil }
        return ProxySelectionSummary(inlineText: chain.dropFirst().joined(separator: " › "),
                                     fullChainText: chain.joined(separator: " → "))
    }

    func resolvedProxySelectionSummary(for node: String) -> ProxySelectionSummary? {
        Self.formattedSelectionSummary(chain: self.proxySelectionChain(startingAt: node))
    }

    func controllerHost() -> String {
        guard let host = controllerHost(from: controller), !host.isEmpty else {
            return "127.0.0.1"
        }
        return host
    }

    private func managedEndpointProxyCommandHost() -> String {
        guard !self.isRemoteTarget else {
            return self.controllerHost()
        }

        let configuredHost = self.controllerHost(from: self.localExternalControllerDisplay) ?? self.controllerHost()
        guard self.settingsAllowLan else {
            return configuredHost
        }
        guard self.shouldUseCurrentDeviceIPv4ForProxyCommand(host: configuredHost) else {
            return configuredHost
        }

        return DeviceIPv4AddressResolver.currentAddress() ?? self.controllerHost()
    }

    private func shouldUseCurrentDeviceIPv4ForProxyCommand(host: String) -> Bool {
        switch host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "localhost", "127.0.0.1", "::1", "0.0.0.0", "::", "0:0:0:0:0:0:0:0":
            true
        default:
            false
        }
    }

    func buildSystemProxyDisplayString(host: String, ports: SystemProxyPorts) -> String? {
        guard let port = ports.primaryPort, port > 0 else { return nil }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedHost.contains(":"), !trimmedHost.hasPrefix("[") {
            return "[\(trimmedHost)]:\(port)"
        }
        return "\(trimmedHost):\(port)"
    }

    func makeControllerUIURL(
        _ controller: String,
        secret: String? = nil,
        hasConfiguredExternalUI: Bool? = nil,
        externalUIName: String? = nil) -> String
    {
        let resolvedSecret = secret ?? self.controllerSecret
        let resolvedHasConfiguredExternalUI = hasConfiguredExternalUI ?? self.hasConfiguredExternalUI
        let resolvedExternalUIName = externalUIName ?? self.configuredExternalUIName

        if resolvedHasConfiguredExternalUI {
            return self.configuredControllerUIURL(controller, externalUIName: resolvedExternalUIName)
        }
        return self.metaCubeXDSetupURL(controller, secret: resolvedSecret)
    }

    func openControllerWebUI() {
        guard let url = URL(string: self.controllerUIURL) else { return }
        _ = NSWorkspace.shared.open(url)
    }

    private func configuredControllerUIURL(_ controller: String, externalUIName: String?) -> String {
        guard var components = URLComponents(string: self.normalizedControllerAddress(controller)) else {
            return "\(self.normalizedControllerAddress(controller))/ui"
        }

        var path = "/ui"
        if let externalUIName = externalUIName?.trimmedNonEmpty {
            path += "/\(self.encodedURLPathComponent(externalUIName))"
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.string ?? "\(self.normalizedControllerAddress(controller))\(path)"
    }

    private func metaCubeXDSetupURL(_ controller: String, secret: String?) -> String {
        let controllerComponents = URLComponents(string: self.normalizedControllerAddress(controller))
        let usesHTTPS = controllerComponents?.scheme?.lowercased() == "https"
        let host = controllerComponents?.host?.trimmedNonEmpty ?? "127.0.0.1"
        let port = controllerComponents?.port ?? (usesHTTPS ? 443 : 80)

        var fragmentComponents = URLComponents()
        fragmentComponents.path = "/setup"
        fragmentComponents.queryItems = [
            URLQueryItem(name: "http", value: usesHTTPS ? "false" : "true"),
            URLQueryItem(name: "hostname", value: host),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "secret", value: secret?.trimmed ?? ""),
        ]

        var components = URLComponents(string: "https://metacubex.github.io/metacubexd/")!
        components.fragment = fragmentComponents.string
        return components.string ?? "https://metacubex.github.io/metacubexd/#/setup"
    }

    private func encodedURLPathComponent(_ value: String) -> String {
        let allowedCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        return value.addingPercentEncoding(withAllowedCharacters: allowedCharacters) ?? value
    }
}

extension AppViewModel {
    /// Resolves the active local mihomo proxy port for AI advisor requests without mutating runtime selection.
    /// Remote controllers are not supported because runtime `/configs` does not expose plaintext proxy passwords.
    func resolveAIAdvisorProxyEndpoint() async -> AIAdvisorProxyEndpoint? {
        guard !self.isRemoteTarget else { return nil }
        guard let client = try? self.clientOrThrow(),
              let config: ConfigSnapshot = try? await client.request(.getConfigs)
        else { return nil }
        return Self.aiAdvisorProxyEndpoint(from: config, host: "127.0.0.1", isRemote: false)
    }

    nonisolated static func aiAdvisorProxyEndpoint(
        from config: ConfigSnapshot,
        host: String = "127.0.0.1",
        isRemote: Bool = false) -> AIAdvisorProxyEndpoint?
    {
        guard !isRemote else { return nil }
        if let mixed = config.mixedPort, (1...65535).contains(mixed) {
            return AIAdvisorProxyEndpoint(scheme: .http, host: host, port: mixed)
        }
        if let port = config.port, (1...65535).contains(port) {
            return AIAdvisorProxyEndpoint(scheme: .http, host: host, port: port)
        }
        if let socks = config.socksPort, (1...65535).contains(socks) {
            return AIAdvisorProxyEndpoint(scheme: .socks5, host: host, port: socks)
        }
        return nil
    }
}

extension AppViewModel {
    func resolvedConnectionHost(for connection: ConnectionSummary) -> String? {
        let host = connection.metadata?.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !host.isEmpty {
            return host
        }

        let destinationIP = connection.metadata?.destinationIP?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !destinationIP.isEmpty {
            return destinationIP
        }
        return nil
    }

    func copyConnectionHost(_ host: String) {
        self.copyAndLog(host, message: tr("log.connection.copy_host", host), bannerDetail: host)
    }

    func copyConnectionID(_ id: String) {
        self.copyAndLog(id, message: tr("log.connection.copy_id", id), bannerDetail: id)
    }

    func copyLogMessage(_ log: AppErrorLogEntry) {
        self.copyAndLog(log.message, message: tr("log.logs.copied_message"), bannerDetail: tr("ui.action.copy_log_message"))
    }

    func copyLogEntry(_ log: AppErrorLogEntry) {
        self.copyAndLog(self.formattedLogEntry(log), message: tr("log.logs.copied_entry"), bannerDetail: tr("ui.action.copy_log_entry"))
    }

    func copySubscriptionURL(_ urlString: String) {
        self.copyTextToPasteboard(urlString)
        self.presentCopiedBanner(tr("ui.banner.copied.subscription_url"))
    }

    func copyRecommendedIPQualityNodes(_ nodes: [String]) {
        guard !nodes.isEmpty else { return }
        let payload = nodes.joined(separator: "\n")
        self.copyAndLog(
            payload,
            message: tr("ui.ip_quality.copied_recommended_log", nodes.count),
            bannerDetail: tr("ui.ip_quality.copied_recommended_banner", nodes.count))
    }

    func copyDiagnosticSummary(_ summary: String) {
        guard !summary.trimmed.isEmpty else { return }
        self.copyAndLog(
            summary,
            message: tr("ui.batch_ip_quality.copied_summary_log"),
            bannerDetail: tr("ui.batch_ip_quality.copied_summary_banner"))
    }

    func latestNodeLatencyMap(for nodes: [String]) -> [String: Int] {
        var map: [String: Int] = [:]
        for node in nodes {
            if let delay = self.delayValue(group: "", node: node, fallbackToGroupHistory: false), delay > 0 {
                map[node] = delay
            } else {
                for detail in self.proxyProvidersDetail.values {
                    if let match = detail.proxies?.first(where: { $0.name == node }),
                       let delay = match.delayHistory.last, delay > 0
                    {
                        map[node] = delay
                        break
                    }
                }
            }
        }
        return map
    }

    var batchAIUnlockUnavailableReasonKey: String? {
        if self.isRemoteTarget {
            return "ui.batch_unlock.error.remote_unsupported"
        }
        guard self.configService.selectedConfig != nil else {
            return "ui.batch_unlock.error.config_unavailable"
        }
        guard self.processManager.detectedBinaryPath != nil else {
            return "ui.batch_unlock.error.binary_unavailable"
        }
        return nil
    }

    var canRunBatchAIUnlock: Bool {
        self.batchAIUnlockUnavailableReasonKey == nil
    }

    func makeBatchAIUnlockContext() throws -> (probe: BatchAIUnlockProbe, configData: Data, selectedNodes: [String: String]) {
        guard !self.isRemoteTarget else { throw BatchAIUnlockError.remoteTargetUnsupported }
        guard let configURL = self.configService.selectedConfig,
              let configData = try? Data(contentsOf: configURL)
        else {
            throw BatchAIUnlockError.configUnavailable
        }
        guard let binary = self.processManager.detectedBinaryPath else {
            throw BatchAIUnlockError.coreBinaryUnavailable
        }
        let home = MihomoProcessManager.resolveWorkingDirectoryURL(configPath: configURL.path)
        let selectedNodes = Dictionary(uniqueKeysWithValues: self.proxyStore.proxyGroups.compactMap { group in
            group.now.map { (group.name, $0) }
        })
        return (BatchAIUnlockProbe(binary: binary, home: home), configData, selectedNodes)
    }

    func makeBatchIPQualityContext() throws -> (probe: BatchIPQualityProbe, configData: Data, selectedNodes: [String: String]) {
        let base = try self.makeBatchAIUnlockContext()
        return (BatchIPQualityProbe(binary: base.probe.binary, home: base.probe.home), base.configData, base.selectedNodes)
    }

    func makeNodeDeepInspectionContext() throws -> (probe: NodeDeepInspectionProbe, configData: Data, selectedNodes: [String: String]) {
        let base = try self.makeBatchAIUnlockContext()
        return (NodeDeepInspectionProbe(binary: base.probe.binary, home: base.probe.home), base.configData, base.selectedNodes)
    }

    func copyTextToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func formattedLogEntry(_ log: AppErrorLogEntry) -> String {
        let source = log.source.rawValue.uppercased()
        return "[\(ValueFormatter.dateTime(log.timestamp))] [\(source)] [\(log.level.uppercased())] \(log.message)"
    }

    private func presentCopiedBanner(_ detail: String) {
        self.statusItemBanner = StatusItemBanner(
            symbolName: "doc.on.doc",
            title: tr("ui.banner.copied.title"),
            primaryDetail: detail,
            secondaryDetail: nil)
    }

    private func copyAndLog(_ text: String, message: String, bannerDetail: String? = nil) {
        self.copyTextToPasteboard(text)
        appendLog(level: "info", message: message)
        if let bannerDetail {
            self.presentCopiedBanner(bannerDetail)
        }
    }
}

extension AppViewModel {
    @discardableResult
    func closeAllConnections() async -> Bool {
        await self.runConnectionMutation(
            actionName: tr("log.action_name.close_all_connections"),
            operation: {
                try await self.clientOrThrow().requestNoResponse(.closeAllConnections)
            })
    }

    @discardableResult
    func closeConnection(id: String) async -> Bool {
        await self.runConnectionMutation(
            actionName: tr("log.action_name.close_connection", id),
            operation: {
                try await self.clientOrThrow().requestNoResponse(.closeConnection(id: id))
            })
    }

    /// A manual selection may only partially succeed. Never report it as a successful "close all".
    @discardableResult
    func closeConnections(ids: [String]) async -> Set<String> {
        guard !ids.isEmpty, !Task.isCancelled else { return [] }
        let session = self.connectionsStore.sessionID
        let controller = self.controllerSessionID
        var unique = Set<String>()
        let targets = ids.filter { unique.insert($0).inserted }
        self.ensureAPIClient()
        let closed: Set<String>
        if let client = self.apiClient {
            closed = await self.closeConnections(targets, client: client, session: session)
        } else {
            closed = []
        }
        guard self.isCurrentControllerSession(controller), self.connectionsStore.sessionID == session else { return [] }
        let failed = targets.count - closed.count
        let summary = tr("log.connections.batch_result", closed.count, failed)
        self.appendLog(level: failed == 0 ? "info" : "error", message: summary)
        self.statusItemBanner = StatusItemBanner(
            symbolName: failed == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            title: tr("ui.action.close_connection"), primaryDetail: summary, secondaryDetail: nil)
        await self.refreshConnections()
        return closed
    }

    /// Automatic cleanup after a node switch remains best-effort; only manual actions show feedback.
    @discardableResult
    private func closeConnections(_ ids: [String], client: MihomoAPIService, session: UUID) async -> Set<String> {
        await withTaskGroup(of: String?.self) { requests in
            var closed = Set<String>()
            for (index, id) in ids.enumerated() {
                if index >= 6, let result = await requests.next(), let result { closed.insert(result) }
                guard !Task.isCancelled, self.connectionsStore.sessionID == session else { break }
                requests.addTask {
                    do {
                        try await client.requestNoResponse(.closeConnection(id: id))
                        return id
                    } catch {
                        return nil
                    }
                }
            }
            for await result in requests {
                if let result { closed.insert(result) }
            }
            return closed
        }
    }

    func copyAllLogs() {
        self.flushPendingMihomoLogsIfNeeded()
        self.copyLogs(errorLogs, filtered: false)
    }

    func copyLogs(_ entries: [AppErrorLogEntry], filtered: Bool) {
        let content = entries
            .map(self.formattedLogEntry)
            .joined(separator: "\n")

        self.copyTextToPasteboard(content)
        appendLog(level: "info", message: tr("log.logs.copied_all", entries.count))
        self.presentCopiedBanner(tr("ui.banner.copied.logs", entries.count))
    }

    private func runConnectionMutation(actionName: String, operation: @escaping () async throws -> Void) async -> Bool {
        let session = self.controllerSessionID
        return await runNoResponseAction(actionName) {
            try await operation()
            guard self.isCurrentControllerSession(session) else { return }
            await self.refreshConnections()
        }
    }
}
