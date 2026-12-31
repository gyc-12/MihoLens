import Foundation

@MainActor
extension AppViewModel {
    func startPolling() {
        self.teardownStreams()
        self.updateDataAcquisitionPolicy()
    }

    func cancelPolling() {
        self.proxyProviderPresentationGeneration &+= 1
        self.controllerSession.coreVersionRead = nil
        self.controllerSession.proxyProviderMetadata = nil
        self.teardownStreams()
    }

    private func teardownStreams() {
        acquisition.stopPolling()
        for kind in StreamKind.allCases {
            cancelStream(kind)
        }
        currentConnectionsStreamIntervalMilliseconds = nil
    }

    private var canAcquireControllerData: Bool {
        guard !isConfiguringConnectionTarget else { return false }
        return isRemoteTarget || (!backgroundCoreNeedsRestart && processManager.isRunning
            && lifecycle.phase != .connecting && coreActionState != .stopping)
    }

    func refreshFromAPI(includeSlowCalls: Bool, forceVersionCheck: Bool = false) async {
        guard canAcquireControllerData else { return }
        let session = self.controllerSessionID
        await self.refreshHighFrequency()
        guard self.isCurrentControllerSession(session) else { return }
        await self.refreshMediumFrequency(forceVersionCheck: forceVersionCheck)
        if includeSlowCalls, self.isCurrentControllerSession(session) {
            await self.refreshLowFrequency(includeProxyProviderMetadata: false)
        }
    }

    private func refreshHighFrequency() async {
        self.updateDataAcquisitionPolicy()
    }

    func setPanelVisibility(_ presented: Bool) {
        guard isPanelPresented != presented else { return }
        isPanelPresented = presented
        if !presented {
            self.resetTrafficTotalsForHiddenPanel()
            self.releasePanelCachedData()
        }
        trimInMemoryLogsForCurrentVisibility()
        self.updateDataAcquisitionPolicy()

        guard presented else { return }
        self.flushPendingTrafficSnapshotIfNeeded(immediately: true)
        self.scheduleRefreshForActivatedTab(activeMenuTab)
        Task { [weak self] in
            await self?.refreshLatestAppRelease(force: false)
        }
    }

    func setActiveMenuTab(_ tab: RootTab) {
        let changed = activeMenuTab != tab
        activeMenuTab = tab
        if changed, tab != .rules { self.ruleNavigationIDs = [] }
        self.updateDataAcquisitionPolicy()

        guard changed, isPanelPresented else { return }
        self.scheduleRefreshForActivatedTab(tab)
    }

    private func scheduleRefreshForActivatedTab(_ tab: RootTab) {
        acquisition.activatedTabTask?.cancel()
        acquisition.activatedTabTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.isPanelPresented, self.activeMenuTab == tab else { return }
            await self.refreshForActivatedTab(tab)
        }
    }

    func desiredDataAcquisitionPolicy(
        panelPresented: Bool,
        activeTab: RootTab) -> DataAcquisitionPolicy
    {
        let trafficEnabled = panelPresented || self.statusBarDisplayMode != .iconOnly

        if !panelPresented {
            return DataAcquisitionPolicy(
                enableTrafficStream: trafficEnabled,
                enableMemoryStream: false,
                enableConnectionsStream: self.trafficStatisticsEnabled,
                connectionsIntervalMilliseconds: self.trafficStatisticsEnabled ? 2500 : nil,
                enableLogsStream: false,
                mediumFrequencyIntervalNanoseconds: self.backgroundMediumFrequencyIntervalNanoseconds,
                lowFrequencyIntervalNanoseconds: self.backgroundLowFrequencyIntervalNanoseconds)
        }

        let lowFrequencyInterval: UInt64 = switch activeTab {
        case .proxy, .rules:
            self.foregroundLowFrequencyPrimaryTabsIntervalNanoseconds
        default:
            self.foregroundLowFrequencyOtherTabsIntervalNanoseconds
        }

        let memoryEnabled = activeTab == .proxy
        let showsConnections = activeTab == .proxy || activeTab == .connections
        let logsEnabled = activeTab == .logs

        return DataAcquisitionPolicy(
            enableTrafficStream: trafficEnabled,
            enableMemoryStream: memoryEnabled,
            enableConnectionsStream: showsConnections || self.trafficStatisticsEnabled,
            connectionsIntervalMilliseconds: showsConnections ? 1000 : (self.trafficStatisticsEnabled ? 2500 : nil),
            enableLogsStream: logsEnabled,
            mediumFrequencyIntervalNanoseconds: self.foregroundMediumFrequencyIntervalNanoseconds,
            lowFrequencyIntervalNanoseconds: lowFrequencyInterval)
    }

    func updateDataAcquisitionPolicy() {
        guard canAcquireControllerData else {
            self.teardownStreams()
            return
        }

        let policy = self.desiredDataAcquisitionPolicy(
            panelPresented: isPanelPresented,
            activeTab: activeMenuTab)

        acquisition.updatePolling(policy: policy, presented: isPanelPresented, medium: { [weak self] in
            guard let self, self.canAcquireControllerData else { return }
            await self.refreshMediumFrequency(includeProxyProviderMetadata: false)
        }, low: { [weak self] in
            guard let self, self.canAcquireControllerData else { return }
            await self.refreshLowFrequency()
        })
        self.applyStreamPolicy(policy)
    }

    private func refreshForActivatedTab(_ tab: RootTab) async {
        if tab == .proxy {
            async let helper: Void = self.refreshSystemProxyHelperRuntimeSnapshot()
            if canAcquireControllerData { await self.refreshMediumFrequency() }
            await helper
            return
        }
        guard canAcquireControllerData else { return }

        switch tab {
        case .proxy:
            break
        case .rules:
            await refreshProvidersAndRules(includeProxyProviders: false)
        case .connections:
            await self.refreshConnections()
        case .logs:
            break
        case .system:
            await self.refreshMediumFrequency()
            guard !Task.isCancelled else { return }
            if !self.isRemoteTarget, self.hasSystemProxyOpenIntent {
                await self.refreshSystemProxyStatus()
            }
        }
    }

    private typealias ProviderRead = (providers: [String: ProviderDetail], error: Error?)

    private func fetchProxyProvidersSummarySafely(client: any MihomoAPITransporting) async -> ProviderRead {
        do {
            let providers: ProviderSummary = try await client.request(.proxyProviders)
            return (providers.providers, nil)
        } catch {
            return ([:], error)
        }
    }

    func refreshMediumFrequency(forceVersionCheck: Bool = false, includeProxyProviderMetadata: Bool = true) async {
        guard !self.isProxyProviderSaving else { return }
        let generation = self.proxyProviderPresentationGeneration
        async let versionRefresh: Void = self.refreshVersionForCurrentController(force: forceVersionCheck)
        await runRefresh {
            let client = try self.clientOrThrow()
            async let configTask: ConfigSnapshot = client.request(.getConfigs)

            if self.activeMenuTab == .proxy {
                async let proxyGroupsTask: ProxyGroupsResponse = client.request(.proxies)
                async let providersTask: ProviderRead? = includeProxyProviderMetadata
                    ? self.fetchProxyProvidersSummarySafely(client: client) : nil

                let (configSnapshot, resolvedGroups, providersResult) = try await (
                    configTask,
                    proxyGroupsTask,
                    providersTask)

                guard !Task.isCancelled, !self.isProxyProviderSaving, generation == self.proxyProviderPresentationGeneration else { return }
                self.applyRuntimeConfigSnapshot(configSnapshot)
                if let providersResult { self.noteProxyProvidersAPIAvailability(error: providersResult.error) }
                self.applyProxyGroupsResponse(
                    resolvedGroups,
                    proxyProviders: providersResult.flatMap { $0.error == nil ? $0.providers : nil })
            } else {
                let configSnapshot = try await configTask
                guard !Task.isCancelled, !self.isProxyProviderSaving, generation == self.proxyProviderPresentationGeneration else { return }
                self.applyRuntimeConfigSnapshot(configSnapshot)
            }
        }
        // Publish both fresh data and API health before waiting for optional version metadata.
        await versionRefresh
    }

    private func refreshVersionForCurrentController(force: Bool) async {
        guard !Task.isCancelled, let client = try? self.clientOrThrow() else { return }
        await self.refreshCoreVersion(client: client, force: force)
    }

    func fetchRuntimeConfigSnapshot() async throws -> ConfigSnapshot {
        let session = self.controllerSessionID
        let client = try clientOrThrow()
        let config: ConfigSnapshot = try await client.request(.getConfigs)
        guard self.isCurrentControllerSession(session) else { throw CancellationError() }
        self.applyRuntimeConfigSnapshot(config)
        return config
    }

    func applyRuntimeConfigSnapshot(_ config: ConfigSnapshot) {
        if case let .remote(machine) = self.remoteMachineStore.activeTarget, self.lastSyncedEditableSettings == nil {
            self.lifecycle.phase = .idle
            if self.apiStatus == .failed { self.apiStatus = .degraded }
            self.remoteMachineStore.machineStatuses[machine.id] = .connected(version: self.version)
        }
        self.runtimeFindProcessMode = config.findProcessMode?.trimmed.lowercased()
        let remoteMode = normalizeMode(config.mode)
        if let remoteMode {
            currentMode = remoteMode
        }
        logLevel = config.logLevel ?? logLevel

        port = config.port
        socksPort = config.socksPort
        redirPort = config.redirPort
        tproxyPort = config.tproxyPort
        mixedPort = config.mixedPort ?? 0

        tunStack = config.tun?.stack?.trimmedNonEmpty ?? tunStack

        if !self.isRemoteTarget, let externalController = config.externalController {
            applyExternalControllerFromConfig(externalController)
        }
        if self.isRemoteTarget || config.externalUIURL != nil || config.externalUIName != nil {
            self.applyExternalUIConfiguration(
                hasURL: config.externalUIURL.trimmedNonEmpty != nil,
                name: config.externalUIName)
        }
        syncEditableSettings(from: config)
        refreshLogsStreamLevelIfNeeded()
    }

    func resetTrafficPresentation() {
        traffic = TrafficSnapshot(up: 0, down: 0)
        self.clearTrafficPresentationHistory()
    }

    func clearProxyPresentation() {
        self.proxyProviderPresentationGeneration &+= 1
        acquisition.invalidateFrames(collector: trafficStatisticsCollector)
        self.connectionsStore.resetSession()
        proxyGroups = []
        proxyLatencyHistory = [:]
        proxyStore.timedOutNodes = []
        connectionDetailContext = nil
        proxyGroupDetailName = nil
        networkCheckContext = nil
        domainRouteContext = nil
        pendingDomainRouteQuickTarget = nil
        showsTrafficStatistics = false
        ruleNavigationIDs = []
        pendingConnectionRuleNavigation = false
        proxyNodeTypes = [:]
        proxyStore.proxyDialerProxies = [:]
        groupLatencyLoading = []
        proxyLatencyTesting = []
        providerProxyCount = 0
        proxyProvidersDetail = [:]
        providerUpdating = []
    }

    func clearTrafficPresentationHistory() {
        displayUpTotal = 0
        displayDownTotal = 0
        trafficHistoryUp = []
        trafficHistoryDown = []
        trafficHistoryUp.reserveCapacity(historyMaxPoints)
        trafficHistoryDown.reserveCapacity(historyMaxPoints)
        lastTrafficSampleAt = nil
    }

    func resetTrafficTotalsForHiddenPanel() {
        displayUpTotal = 0
        displayDownTotal = 0
        lastTrafficSampleAt = nil
    }

    private func releasePanelCachedData() {
        self.controllerSession.proxyProviderMetadata = nil
        acquisition.invalidateFrames(collector: trafficStatisticsCollector)
        connectionsStore.releaseActiveSnapshot()

        memory = MemorySnapshot(inuse: 0)

        groupLatencyLoading.removeAll(keepingCapacity: false)
        proxyLatencyTesting.removeAll(keepingCapacity: false)

        providerRuleCount = 0
        rulesCount = 0
        ruleProviders.removeAll(keepingCapacity: false)
        ruleItems.removeAll(keepingCapacity: false)
    }

    func appendTrafficHistory(up: Int64, down: Int64) {
        trafficHistoryUp.append(max(0, up))
        trafficHistoryDown.append(max(0, down))

        if trafficHistoryUp.count > historyMaxPoints {
            trafficHistoryUp.removeFirst(trafficHistoryUp.count - historyMaxPoints)
        }
        if trafficHistoryDown.count > historyMaxPoints {
            trafficHistoryDown.removeFirst(trafficHistoryDown.count - historyMaxPoints)
        }
    }

    func updateTrafficTotals(from snapshot: TrafficSnapshot) {
        if let upTotal = snapshot.upTotal, let downTotal = snapshot.downTotal {
            displayUpTotal = max(0, upTotal)
            displayDownTotal = max(0, downTotal)
            lastTrafficSampleAt = Date()
            return
        }

        let now = Date()
        if let last = lastTrafficSampleAt {
            let delta = max(0, now.timeIntervalSince(last))
            displayUpTotal += Int64(Double(max(0, snapshot.up)) * delta)
            displayDownTotal += Int64(Double(max(0, snapshot.down)) * delta)
        }
        lastTrafficSampleAt = now
    }

    func refreshLowFrequency(includeProxyProviderMetadata: Bool = true) async {
        switch activeMenuTab {
        case .proxy:
            if includeProxyProviderMetadata, self.isPanelPresented {
                await self.refreshProxyProviderMetadata()
            }
            if !self.isRemoteTarget {
                await self.refreshSystemProxyStatus()
            }
        case .rules:
            if self.isPanelPresented {
                await refreshProvidersAndRules(includeProxyProviders: false)
            }
        case .system:
            if !self.isRemoteTarget {
                await self.refreshSystemProxyStatus()
            }
        case .connections, .logs:
            break
        }
    }

    private func refreshProxyProviderMetadata() async {
        let generation = self.proxyProviderPresentationGeneration
        guard !self.isProxyProviderSaving, let client = try? self.clientOrThrow() else { return }
        let result = await self.fetchProxyProvidersSummarySafely(client: client)
        guard !Task.isCancelled, self.isPanelPresented, self.activeMenuTab == .proxy,
              !self.isProxyProviderSaving, generation == self.proxyProviderPresentationGeneration,
              self.apiClient === client else { return }
        self.noteProxyProvidersAPIAvailability(error: result.error)
        if result.error == nil { self.publishRuntimeProxyProviders(result.providers) }
    }

    func refreshProxyGroups() async {
        guard !self.isProxyProviderSaving else { return }
        let generation = self.proxyProviderPresentationGeneration
        await runRefresh {
            let client = try self.clientOrThrow()
            async let groupsTask: ProxyGroupsResponse = client.request(.proxies)
            async let providersTask = self.fetchProxyProvidersSummarySafely(client: client)

            let (resolvedGroups, providersResult) = try await (groupsTask, providersTask)
            guard !Task.isCancelled, !self.isProxyProviderSaving, generation == self.proxyProviderPresentationGeneration else { return }
            self.noteProxyProvidersAPIAvailability(error: providersResult.error)
            self.applyProxyGroupsResponse(resolvedGroups, proxyProviders: providersResult.error == nil ? providersResult.providers : nil)
        }
    }

    private func noteProxyProvidersAPIAvailability(error: Error?) {
        if let error {
            guard !self.proxyProvidersAPIUnavailableLogged else { return }
            self.proxyProvidersAPIUnavailableLogged = true
            self.appendLog(
                level: "info",
                message: tr("log.providers.api_unavailable", error.localizedDescription))
        } else if self.proxyProvidersAPIUnavailableLogged {
            self.proxyProvidersAPIUnavailableLogged = false
        }
    }

    func applyProxyGroupsResponse(
        _ response: ProxyGroupsResponse,
        proxyProviders: [String: ProviderDetail]?)
    {
        let cachedMetadata = self.controllerSession.proxyProviderMetadata.flatMap { snapshot in
            snapshot.client === self.apiClient && snapshot.generation == self.proxyProviderPresentationGeneration
                ? snapshot.providers : nil
        }
        let providerLookup = proxyProviders ?? cachedMetadata ?? self.proxyProvidersDetail
        let visibilityOverrides = !self.isRemoteTarget && self.processManager.isRunning
            && self.appliedProviderConfig?.status == self.processManager.status
            ? self.appliedProviderConfig?.groupVisibilityOverrides ?? [:] : [:]
        if let proxyProviders { self.publishRuntimeProxyProviders(proxyProviders) }
        let groupsWithHealthcheck = response.proxies.values.compactMap { proxy -> ProxyGroup? in
            guard !proxy.all.isEmpty else { return nil }
            let provider = providerLookup[proxy.name]
            let resolvedTestURL = proxy.testUrl?.trimmedNonEmpty ?? provider?.testUrl?.trimmedNonEmpty
            let resolvedTimeout = proxy.timeout.flatMap { $0 > 0 ? $0 : nil }
                ?? provider?.timeout.flatMap { $0 > 0 ? $0 : nil }

            return ProxyGroup(
                name: proxy.name,
                type: proxy.type,
                now: proxy.now,
                fixed: proxy.fixed, reportsFixed: proxy.reportsFixed,
                all: proxy.all,
                testUrl: resolvedTestURL,
                timeout: resolvedTimeout,
                icon: proxy.icon,
                hidden: visibilityOverrides[proxy.name] ?? proxy.hidden,
                dialerProxy: proxy.dialerProxy,
                latencyHistory: proxy.latencyHistory,
                interval: proxy.interval, lazy: proxy.lazy)
        }

        let sortIndex = (response.proxies["GLOBAL"]?.all ?? []) + ["GLOBAL"]
        var sortIndexMap: [String: Int] = [:]
        for (index, name) in sortIndex.enumerated() where sortIndexMap[name] == nil {
            sortIndexMap[name] = index
        }

        let groups = groupsWithHealthcheck
            .sorted { lhs, rhs in
                let lhsOrder = sortIndexMap[lhs.name] ?? .max
                let rhsOrder = sortIndexMap[rhs.name] ?? .max

                if lhsOrder != rhsOrder {
                    return lhsOrder < rhsOrder
                }

                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

        var delaySamples: [String: [ProxyLatencySample]] = [:]
        var nodeTypes: [String: String] = [:]
        var dialers: [String: String] = [:]
        if !self.isRemoteTarget, let document = self.nativeProxyProviderDocument,
           document.configURL == self.configService.selectedConfig,
           self.appliedProviderConfig == nil || self.nativeProvidersMatchRunningConfig {
            dialers = document.dialerProxies
        }
        for proxy in response.proxies.values {
            if let dialer = proxy.dialerProxy { dialers[proxy.name] = dialer }
            if let type = proxy.type.trimmedNonEmpty {
                nodeTypes[proxy.name] = type
            }
            if !proxy.latencyHistory.isEmpty {
                delaySamples[proxy.name] = proxy.latencyHistory
            }
        }

        var names = Set(response.proxies.keys)
        for provider in providerLookup.values {
            for node in provider.proxies ?? [] {
                names.insert(node.name)
                if let dialer = node.dialerProxy, dialers[node.name] == nil {
                    dialers[node.name] = dialer
                }
                if !node.latencyHistory.isEmpty, delaySamples[node.name] == nil {
                    delaySamples[node.name] = node.latencyHistory
                }
                if let type = node.type.trimmedNonEmpty, nodeTypes[node.name] == nil {
                    nodeTypes[node.name] = type
                }
            }
        }

        self.proxyGroups = groups
        var history: [String: [ProxyLatencySample]] = [:]
        history.reserveCapacity(delaySamples.count)
        let previous = self.proxyLatencyHistory
        for name in names {
            let merged = ProxyLatencySample.merge(api: delaySamples[name] ?? [], previous: previous[name] ?? [])
            if !merged.isEmpty { history[name] = merged }
        }
        var timedOut = Set(delaySamples.compactMap { name, samples in
            history[name]?.last?.delay == 0 && ProxyLatencySample.hasConsecutiveTimeouts(samples) ? name : nil
        })
        // Only timeout candidates need the cross-provider ambiguity check.
        if !timedOut.isEmpty {
            var seen: Set<String> = []
            for provider in providerLookup.values where provider.vehicleType?.lowercased() != "compatible" {
                for node in provider.proxies ?? [] where timedOut.contains(node.name) {
                    if !seen.insert(node.name).inserted { timedOut.remove(node.name) }
                }
            }
        }
        self.proxyStore.timedOutNodes = timedOut
        self.proxyLatencyHistory = history
        self.proxyNodeTypes = nodeTypes
        self.proxyStore.proxyDialerProxies = dialers
    }

    func refreshConnections() async {
        guard canAcquireControllerData else { return }
        let policy = self.desiredDataAcquisitionPolicy(panelPresented: isPanelPresented, activeTab: activeMenuTab)
        guard policy.enableConnectionsStream else {
            cancelStream(.connections)
            return
        }
        self.syncConnectionsStream(enabled: true, intervalMilliseconds: policy.connectionsIntervalMilliseconds)
    }

    func refreshSystemProxyStatus() async {
        guard !self.isProxySyncing else { return }
        guard let target = self.managedProxyTarget else {
            self.isSystemProxyEnabled = false
            self.systemProxyActiveDisplay = nil
            if !self.hasSystemProxyOpenIntent { self.resetSystemProxyObservedState() }
            return
        }

        do {
            let enabled = try await self.isSystemProxyConfigured(host: target.host, ports: target.ports)
            guard target == self.managedProxyTarget, !self.isProxySyncing, !Task.isCancelled else { return }
            isSystemProxyEnabled = enabled
            guard enabled else {
                self.managedProxyTarget = nil
                self.systemProxyActiveDisplay = nil
                self.forgetSystemProxyRecovery()
                return
            }
            systemProxyActiveDisplay = self.buildSystemProxyDisplayString(host: target.host, ports: target.ports)
            await self.refreshSystemProxyExceptionsFromSystemIfPossible()
            await self.refreshSystemProxyHelperRuntimeSnapshot()
        } catch {
            appendLog(level: "error", message: tr("log.system_proxy.read_failed", systemProxyErrorMessage(error)))
            await self.refreshSystemProxyHelperStatus()
        }
    }

    private func applyStreamPolicy(_ policy: DataAcquisitionPolicy) {
        self.syncStream(.traffic, enabled: policy.enableTrafficStream) { startTrafficStream() }
        self.syncStream(.memory, enabled: policy.enableMemoryStream) { startMemoryStream() }
        self.syncConnectionsStream(
            enabled: policy.enableConnectionsStream,
            intervalMilliseconds: policy.connectionsIntervalMilliseconds)
        self.syncStream(
            .logs,
            enabled: policy.enableLogsStream,
            forceRestart: currentLogsStreamLevel != logsStreamLevelFilter())
        {
            startLogsStream()
        }
    }

    private func syncConnectionsStream(enabled: Bool, intervalMilliseconds: Int?) {
        self.syncStream(
            .connections,
            enabled: enabled,
            forceRestart: currentConnectionsStreamIntervalMilliseconds != intervalMilliseconds)
        {
            startConnectionsStream(intervalMilliseconds: intervalMilliseconds)
        }
    }

    private func syncStream(
        _ kind: StreamKind,
        enabled: Bool,
        forceRestart: Bool = false,
        start: () -> Void)
    {
        guard enabled else {
            cancelStream(kind)
            return
        }
        guard forceRestart || webSocketTask(for: kind) == nil else { return }
        start()
    }
}

extension AppViewModel {
    func runRefresh(_ block: () async throws -> Void) async {
        let generation = self.proxyProviderPresentationGeneration
        func isCurrent() -> Bool {
            !Task.isCancelled && generation == self.proxyProviderPresentationGeneration && !self.isProxyProviderSaving
        }
        guard isCurrent() else { return }
        do {
            self.ensureAPIClient()
            try await block()
            guard isCurrent() else { return }
            guard !self.isRemoteTarget || self.lastSyncedEditableSettings != nil else { return }
            if self.apiStatus != .healthy {
                self.apiStatus = .healthy
            }
            self.lastAPIRefreshErrorFingerprint = nil
        } catch {
            guard isCurrent(), !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            if self.isRemoteTarget, self.lastSyncedEditableSettings == nil {
                self.apiStatus = .failed
            } else if self.apiStatus != .degraded {
                self.apiStatus = .degraded
            }
            let fingerprint = "\(String(reflecting: type(of: error))):\(error.localizedDescription)"
            guard self.lastAPIRefreshErrorFingerprint != fingerprint else { return }
            self.lastAPIRefreshErrorFingerprint = fingerprint
            self.appendLog(level: "error", message: error.localizedDescription)
        }
    }

    @discardableResult
    func runNoResponseAction(_ name: String, operation: () async throws -> Void) async -> Bool {
        let session = self.controllerSessionID
        guard !Task.isCancelled else { return false }
        do {
            ensureAPIClient()
            try await operation()
            guard self.isCurrentControllerSession(session) else { return false }
            appendLog(level: "info", message: tr("log.action.success", name))
            return true
        } catch {
            guard self.isCurrentControllerSession(session) else { return false }
            appendLog(level: "error", message: tr("log.action.failed", name, error.localizedDescription))
            return false
        }
    }
}
