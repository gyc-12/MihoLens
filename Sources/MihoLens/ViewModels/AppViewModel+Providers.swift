import Foundation

@MainActor
extension AppViewModel {
    private struct ProviderRefreshStatusUpdate {
        let phase: ProviderRefreshPhase
        let trigger: ProviderRefreshTrigger?
        let progressDone: Int
        let progressTotal: Int
        let message: String?
        let generation: Int
    }

    func updateRuleProvider(name: String) async {
        await self.runSingleProviderUpdate(
            actionName: tr("log.action_name.update_rule_provider", name),
            operation: {
                try await self.clientOrThrow().requestNoResponse(.updateRuleProvider(name: name))
            })
    }

    func refreshRuleProviders() async {
        guard !isRuleProvidersRefreshing else { return }
        let session = self.controllerSessionID
        func checkpoint() -> Bool { self.isCurrentControllerSession(session) }
        isRuleProvidersRefreshing = true
        defer {
            if self.controllerSessionID == session { self.isRuleProvidersRefreshing = false }
        }

        do {
            guard checkpoint() else { return }
            let client = try self.clientOrThrow()
            let summary: ProviderSummary = try await client.request(.ruleProviders)
            guard checkpoint() else { return }
            let names = summary.providers.keys.sorted()
            _ = await self.updateProvidersSequential(
                names: names,
                operation: { name in
                    try await client.requestNoResponse(.updateRuleProvider(name: name))
                },
                onError: { name, error in
                    tr("log.providers.rule_update_failed", name, error.localizedDescription)
                }, shouldContinue: checkpoint)
        } catch {
            guard checkpoint() else { return }
            appendLog(level: "error", message: tr("log.providers.fetch_rule_failed", error.localizedDescription))
        }

        guard checkpoint() else { return }
        await self.refreshProvidersAndRules()
    }

    func updateProxyProvider(name: String) async {
        guard !self.isQuickRuleSaving, !providerUpdating.contains(name) else { return }
        let session = self.controllerSessionID
        providerUpdating.insert(name)
        defer {
            if self.controllerSessionID == session { providerUpdating.remove(name) }
        }

        await self.runSingleProviderUpdate(
            actionName: tr("log.action_name.update_proxy_provider", name),
            operation: {
                try await self.clientOrThrow().requestNoResponse(.updateProxyProvider(name: name))
            })
    }

    func visibleRuntimeProviders(_ providers: [String: ProviderDetail]) -> [String: ProviderDetail] {
        providers.filter { self.shouldIncludeProxyProvider(named: $0.key, detail: $0.value) }
    }

    @discardableResult
    func publishRuntimeProxyProviders(_ providers: [String: ProviderDetail]) -> Int {
        if self.isPanelPresented, let client = self.apiClient {
            self.controllerSession.proxyProviderMetadata = .init(
                client: client, generation: self.proxyProviderPresentationGeneration, providers: providers)
        }
        let visible = self.visibleRuntimeProviders(providers)
        self.proxyProvidersDetail = visible
        self.providerProxyCount = visible.count
        return visible.count
    }

    private func shouldIncludeProxyProvider(named key: String, detail: ProviderDetail) -> Bool {
        let resolvedName = detail.name.trimmedNonEmpty ?? key
        if resolvedName.caseInsensitiveCompare("default") == .orderedSame {
            return false
        }

        let vehicleType = detail.vehicleType.trimmedOrEmpty
        return vehicleType.caseInsensitiveCompare("Compatible") != .orderedSame
    }

    func enqueueProviderRefresh(trigger: ProviderRefreshTrigger) {
        guard !self.isQuickRuleSaving else { return }
        self.cancelProviderRefresh(reason: "superseded")
        providerRefreshGeneration += 1
        let generation = providerRefreshGeneration
        controllerSession.providerRefreshTask = Task { [weak self] in
            await self?.runProviderRefreshInBackground(trigger: trigger, generation: generation)
        }
    }

    func cancelProviderRefresh(reason: String) {
        guard controllerSession.providerRefreshTask != nil else { return }
        controllerSession.providerRefreshTask?.cancel()
        controllerSession.providerRefreshTask = nil
        let localizedReason = self.providerRefreshCancelReason(reason)
        self.updateProviderRefreshStatus(
            ProviderRefreshStatusUpdate(
                phase: .cancelled,
                trigger: providerRefreshStatus.trigger,
                progressDone: providerRefreshStatus.progressDone,
                progressTotal: providerRefreshStatus.progressTotal,
                message: tr("app.provider_refresh.cancelled_reason", localizedReason),
                generation: providerRefreshGeneration))
    }

    private func runProviderRefreshInBackground(trigger: ProviderRefreshTrigger, generation: Int) async {
        let session = self.controllerSessionID
        func checkpoint() -> Bool {
            self.isCurrentControllerSession(session) && generation == self.providerRefreshGeneration
        }
        guard checkpoint() else { return }
        let client: MihomoAPIService
        do {
            client = try self.clientOrThrow()
        } catch {
            self.updateProviderRefreshStatus(ProviderRefreshStatusUpdate(
                phase: .failed, trigger: trigger, progressDone: 0, progressTotal: 0,
                message: error.localizedDescription, generation: generation))
            self.controllerSession.providerRefreshTask = nil
            return
        }

        // The core owns initial downloads and subscription intervals. Forcing a PUT for
        // every provider at each launch duplicates downloads, especially after errors.
        var failures = 0
        var count = 0
        do {
            let proxies: ProviderSummary = try await client.request(.proxyProviders)
            guard checkpoint() else { return }
            count += self.publishRuntimeProxyProviders(proxies.providers)
        } catch {
            guard checkpoint() else { return }
            failures += 1
            appendLog(level: "error", message: tr("log.providers.fetch_proxy_failed", error.localizedDescription))
        }
        guard checkpoint() else { return }
        do {
            let rules: ProviderSummary = try await client.request(.ruleProviders)
            guard checkpoint() else { return }
            ruleProviders = rules.providers
            providerRuleCount = rules.providers.count
            count += rules.providers.count
        } catch {
            guard checkpoint() else { return }
            failures += 1
            appendLog(level: "error", message: tr("log.providers.fetch_rule_failed", error.localizedDescription))
        }
        guard checkpoint() else { return }
        updateProviderRefreshStatus(ProviderRefreshStatusUpdate(
            phase: failures == 0 ? .succeeded : .failed,
            trigger: trigger, progressDone: count, progressTotal: count,
            message: failures == 0 ? tr("app.provider_refresh.updated") : tr("app.provider_refresh.partial_failed", failures),
            generation: generation))
        controllerSession.providerRefreshTask = nil
    }

    private func updateProviderRefreshStatus(_ update: ProviderRefreshStatusUpdate) {
        guard update.generation == providerRefreshGeneration else { return }
        providerRefreshStatus = ProviderRefreshStatus(
            phase: update.phase,
            trigger: update.trigger,
            progressDone: update.progressDone,
            progressTotal: update.progressTotal,
            message: update.message,
            updatedAt: Date())
    }

    func refreshProvidersAndRules(includeProxyProviders: Bool = true) async {
        guard !self.isProxyProviderSaving else { return }
        let generation = self.proxyProviderPresentationGeneration
        await runRefresh {
            let client = try self.clientOrThrow()
            async let proxyProvidersTask: ProviderSummary? = includeProxyProviders ? client.request(.proxyProviders) : nil
            async let ruleProvidersTask: ProviderSummary = client.request(.ruleProviders)
            async let rulesTask: RulesSummary = client.request(.rules)

            let (proxyProviders, ruleProviders, rules) = try await (
                proxyProvidersTask,
                ruleProvidersTask,
                rulesTask)

            guard !Task.isCancelled, !self.isProxyProviderSaving, generation == self.proxyProviderPresentationGeneration else { return }
            if let proxyProviders {
                self.publishRuntimeProxyProviders(proxyProviders.providers)
            }
            self.ruleProviders = ruleProviders.providers
            self.ruleItems = rules.rules
            self.providerRuleCount = ruleProviders.providers.count
            self.rulesCount = rules.totalCount
        }
    }

    private func updateProvidersSequential(
        names: [String],
        operation: (String) async throws -> Void,
        onError: (String, Error) -> String,
        shouldContinue: () -> Bool,
        onStep: (() -> Void)? = nil) async -> (completed: Bool, failed: Int)
    {
        var failed = 0
        for name in names {
            if !shouldContinue() {
                return (completed: false, failed: failed)
            }

            do {
                try await operation(name)
            } catch {
                guard shouldContinue() else { return (false, failed) }
                failed += 1
                appendLog(level: "error", message: onError(name, error))
            }
            guard shouldContinue() else { return (false, failed) }
            onStep?()
        }
        return (completed: true, failed: failed)
    }

    private func providerRefreshCancelReason(_ reason: String) -> String {
        switch reason {
        case "stop requested":
            tr("app.provider_refresh.reason.stop_requested")
        case "restart requested":
            tr("app.provider_refresh.reason.restart_requested")
        case "quit requested":
            tr("app.provider_refresh.reason.quit_requested")
        case "config switch requested":
            tr("app.provider_refresh.reason.config_switch_requested")
        case "superseded":
            tr("app.provider_refresh.reason.superseded")
        default:
            reason
        }
    }

    private func runSingleProviderUpdate(actionName: String, operation: @escaping () async throws -> Void) async {
        let session = self.controllerSessionID
        await runNoResponseAction(actionName) {
            guard self.isCurrentControllerSession(session) else { return }
            try await operation()
            guard self.isCurrentControllerSession(session) else { return }
            await self.refreshProvidersAndRules()
        }
    }
}
