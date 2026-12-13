import AppKit
import Foundation

@MainActor
extension AppViewModel {
    private struct CoreBootstrapOptions {
        let overlaySyncingKey: String
        let providerTrigger: ProviderRefreshTrigger
        let refreshProxyGroupsAfterBootstrap: Bool
        let refreshSystemProxyBeforeOverlay: Bool
        let refreshSystemProxyAfterBootstrap: Bool
        let autoTestGroupLatencies: Bool
    }

    private enum CoreTransitionKind {
        case stop
        case restart
    }

    func startCore(trigger: StartTrigger = .manual) async {
        guard !self.isRemoteTarget else { return }
        guard canChangeMachineTarget, !processManager.isRunning else { return }
        if trigger == .manual {
            shouldResumeCoreAfterNetworkRecovery = false
        }
        coreActionState = .starting
        defer { finishCoreAction() }
        var settingsOverlay = currentEditableSettingsSnapshot()
        settingsOverlay = self.overlayApplyingPendingCoreFeatureRecovery(settingsOverlay)
        preserveLocalSettingsOnNextSync = true
        do {
            guard let configPath = await resolveSelectedConfigPath() else {
                let message = tr("log.start.no_config")
                self.reportCoreStartFailure(message: message, trigger: trigger, markFailedOnManual: false)
                return
            }

            let url = URL(fileURLWithPath: configPath)
            let baseline = try Data(contentsOf: url)
            settingsOverlay = try await prepareTunOverlayForCoreStartup(settingsOverlay)

            guard await self.validateConfigBeforeCoreLaunch(configPath: configPath) else {
                preserveLocalSettingsOnNextSync = false
                if trigger == .auto {
                    let fileName = URL(fileURLWithPath: configPath).lastPathComponent
                    startupErrorMessage = tr("app.config.validation_failed.startup", fileName)
                    lifecycle.phase = .idle
                    apiStatus = .unknown
                } else {
                    lifecycle.phase = .failed
                    apiStatus = .failed
                }
                return
            }

            guard isSelectedRoutingConfig(url), try Data(contentsOf: url) == baseline else { throw QuickRuleError.contextChanged }
            let launchController = applyExternalControllerFromSelectedConfigFile(configPath: configPath, data: baseline)
            lifecycle.phase = .connecting
            self.beginLocalControllerSession()
            let process = try await self.processManager.start(configPath: configPath, controller: launchController)
            try await self.confirmLocalController(process, url: url, baseline: baseline)
            self.rememberAppliedProviderConfig(url: url, data: baseline)

            await self.completeCoreBootstrap(
                configPath: configPath,
                settingsOverlay: settingsOverlay,
                options: CoreBootstrapOptions(
                    overlaySyncingKey: "start-overlay",
                    providerTrigger: .start,
                    refreshProxyGroupsAfterBootstrap: false,
                    refreshSystemProxyBeforeOverlay: true,
                    refreshSystemProxyAfterBootstrap: false,
                    autoTestGroupLatencies: true))
        } catch {
            preserveLocalSettingsOnNextSync = false
            if !self.processManager.isRunning { self.resetStoppedRuntime(failed: true) }
            let message = tr("log.start.failed", self.coreErrorMessage(error))
            self.reportCoreStartFailure(message: message, trigger: trigger, markFailedOnManual: true)
        }
    }

    private func reportCoreStartFailure(message: String, trigger: StartTrigger, markFailedOnManual: Bool) {
        self.appendLog(level: "error", message: message)
        self.presentCoreFailureAlert(
            title: self.tr("app.core.alert.start_failed.title"),
            message: message,
            dedupeKey: "core-start-failed")
        if trigger == .auto {
            self.startupErrorMessage = message
            self.lifecycle.phase = .idle
            self.apiStatus = .unknown
        } else if markFailedOnManual {
            self.lifecycle.phase = .failed
            self.apiStatus = .failed
        }
    }

    func stopCore(trigger: StopTrigger = .manual) async {
        guard !self.isRemoteTarget else { return }
        guard !isCoreActionProcessing, !self.isProxySyncing else { return }
        if trigger == .manual {
            shouldResumeCoreAfterNetworkRecovery = false
        }
        let recoverySnapshotBeforeStop = self.currentCoreFeatureRecoverySnapshot()
        coreActionState = .stopping
        defer { finishCoreAction() }
        await self.prepareCoreFeatureRecoveryBeforeCoreTransition(
            fallbackRecovery: recoverySnapshotBeforeStop,
            transitionKind: .stop,
            disableRuntimeTunBeforeStop: trigger == .networkLoss)
        self.cancelDeferredEditableSettingsOverlaySync()
        cancelProviderRefresh(reason: "stop requested")
        await self.processManager.stop()
        self.resetStoppedRuntime(failed: false)
    }

    func resetStoppedRuntime(failed: Bool) {
        self.appliedProviderConfig = nil
        self.cancelProviderRefresh(reason: "stop requested")
        self.beginLocalControllerSession()
        self.isConfiguringConnectionTarget = false
        self.lifecycle.phase = failed ? .failed : .idle
        self.apiStatus = failed ? .failed : .unknown
        self.isTunEnabled = false
        self.preserveLocalSettingsOnNextSync = false
    }

    private func beginLocalControllerSession() {
        self.cancelPolling()
        self.invalidateControllerSession()
        self.deferredEditableSettingsOverlay = nil
        self.pendingAppLaunchOverlaySettings = nil
        self.modeSwitchInFlight = false
        self.isRuleProvidersRefreshing = false
        self.activatedTabRefreshGeneration += 1
        self.trafficStatisticsCollector.reset(targetID: "local")
        self.runtimeFindProcessMode = nil
        self.lastSyncedEditableSettings = nil
        self.clearProxyPresentation()
        self.resetTrafficPresentation()
        self.ruleItems = []
        self.ruleProviders = [:]
        self.rulesCount = 0
        self.providerRuleCount = 0
    }

    private func confirmLocalController(_ process: CoreLifecycleStatus, url: URL, baseline: Data) async throws {
        let session = controllerSessionID
        do {
            try await CoreLifecycleCoordinator.waitForController(clientOrThrow(), process: processManager, expected: process)
            guard isCurrentControllerSession(session), try Data(contentsOf: url) == baseline else {
                throw QuickRuleError.contextChanged
            }
        } catch {
            if processManager.status == process, processManager.isRunning { await processManager.stop() }
            throw error
        }
    }

    private func finishCoreAction() {
        coreActionState = .idle
        guard lifecycle.pendingSelection != nil else { return }
        Task { [weak self] in await self?.applyPendingSelection() }
    }

    func restartCore(
        trigger: ProviderRefreshTrigger = .restart, selecting candidate: URL? = nil,
        onStoppedFailure: ((String) -> Void)? = nil
    ) async {
        guard !isRemoteTarget, canChangeMachineTarget else { return }
        coreActionState = .restarting
        defer { finishCoreAction() }
        let previous = configService.selectedConfig
        do {
            let path: String?
            if let candidate { path = candidate.path } else { path = await resolveSelectedConfigPath() }
            guard let configPath = path else {
                self.reportCoreRestartFailure(message: tr("log.start.no_config"))
                return
            }
            let url = URL(fileURLWithPath: configPath)
            let baseline = try Data(contentsOf: url)
            guard await self.validateConfigBeforeCoreLaunch(configPath: configPath) else { return }
            if candidate != nil, lifecycle.pendingSelection != nil { return }
            guard configService.selectedConfig == previous, try Data(contentsOf: url) == baseline else {
                throw QuickRuleError.contextChanged
            }
            preserveLocalSettingsOnNextSync = true
            cancelProviderRefresh(reason: "restart requested")
            let recoverySnapshotBeforeRestart = self.currentCoreFeatureRecoverySnapshot()
            await self.prepareCoreFeatureRecoveryBeforeCoreTransition(
                fallbackRecovery: recoverySnapshotBeforeRestart,
                transitionKind: .restart,
                disableRuntimeTunBeforeStop: false)
            let settingsOverlay = self.overlayApplyingPendingCoreFeatureRecovery(currentEditableSettingsSnapshot())
            self.isConfiguringConnectionTarget = true
            self.lifecycle.phase = .connecting
            self.apiStatus = .unknown
            self.beginLocalControllerSession()
            let launchController = applyExternalControllerFromSelectedConfigFile(configPath: configPath, data: baseline)
            let process = try await self.processManager.restart(configPath: configPath, controller: launchController)
            try await self.confirmLocalController(process, url: url, baseline: baseline)
            self.isConfiguringConnectionTarget = false
            if let candidate { self.commitSelection(candidate) }
            self.rememberAppliedProviderConfig(url: url, data: baseline)
            await self.completeCoreBootstrap(
                configPath: configPath,
                settingsOverlay: settingsOverlay,
                options: CoreBootstrapOptions(
                    overlaySyncingKey: "restart-overlay",
                    providerTrigger: trigger,
                    refreshProxyGroupsAfterBootstrap: true,
                    refreshSystemProxyBeforeOverlay: false,
                    refreshSystemProxyAfterBootstrap: true,
                    autoTestGroupLatencies: false))
        } catch {
            self.isConfiguringConnectionTarget = false
            if let previous { self.applyExternalControllerFromSelectedConfigFile(configPath: previous.path) }
            if self.processManager.isRunning {
                self.lifecycle.phase = .idle
                self.updateDataAcquisitionPolicy()
            } else {
                self.resetStoppedRuntime(failed: true)
            }
            preserveLocalSettingsOnNextSync = false
            let message = tr("log.restart.failed", self.coreErrorMessage(error))
            if !self.processManager.isRunning, let onStoppedFailure {
                self.appendLog(level: "error", message: message)
                onStoppedFailure(message)
            } else {
                self.reportCoreRestartFailure(message: message)
            }
        }
    }

    private func reportCoreRestartFailure(message: String) {
        self.appendLog(level: "error", message: message)
        self.presentCoreFailureAlert(
            title: self.tr("app.core.alert.restart_failed.title"),
            message: message,
            dedupeKey: "core-restart-failed")
    }

    func performPrimaryCoreAction() async {
        guard !isCoreActionProcessing, !self.isProxySyncing else { return }
        if isRuntimeRunning {
            await self.restartCore()
        } else {
            await self.startCore(trigger: .manual)
        }
    }

    func setUILanguage(_ language: AppLanguage) {
        guard uiLanguage != language else { return }
        uiLanguage = language
        defaults.set(language.rawValue, forKey: uiLanguageKey)
    }

    func setAppearanceMode(_ mode: AppAppearanceMode) {
        guard appearanceMode != mode else { return }
        appearanceMode = mode
        defaults.set(mode.rawValue, forKey: appearanceModeKey)
        self.applyAppAppearance()
    }

    func setAppIconVariant(_ variant: AppIconVariant) {
        guard appIconVariant != variant else { return }
        appIconVariant = variant
        defaults.set(variant.rawValue, forKey: appIconVariantKey)
        self.applyAppIcon(syncBundleIcon: true)
    }

    func applyAppIcon(syncBundleIcon: Bool = false) {
        BrandIcon.applyApplicationIcon(self.appIconVariant, syncBundleIcon: syncBundleIcon)
    }

    func quitApp() async {
        self.prepareForTermination()
        self.isPanelPresented = false
        for window in NSApplication.shared.windows {
            window.orderOut(nil)
        }
        NSApplication.shared.terminate(nil)
    }

    func shutdownForTermination() {
        self.prepareForTermination()
        self.trafficStatisticsCollector.flushSynchronously()
        if let target = self.managedProxyTarget, target.isLocal {
            let cleared = self.systemProxyService.clearBlocking(target, timeout: 2.0)
            self.defaults.set(cleared, forKey: self.systemProxyEnabledOnQuitKey)
            if cleared { self.managedProxyTarget = nil }
        }
        if processManager.isRunning {
            self.processManager.stopImmediately()
        }
    }

    func cancelOwnedTasks() {
        nativeSnapshotTask?.cancel()
        nativeSnapshotTask = nil
        self.lifecycle.pendingSelection = nil
        self.shouldResumeCoreAfterNetworkRecovery = false
        self.stopNetworkReachabilityMonitoring()
        self.stopConfigDirectoryMonitoring()
        self.cancelDeferredEditableSettingsOverlaySync()
        self.cancelProviderRefresh(reason: "quit requested")
        self.invalidateControllerSession()
        self.cancelPolling()
        self.stopRemoteConfigAutoUpdateTask()
        self.stopRemoteConfigMenuRefreshTimer()
        self.streamCoordinator.cancelAll()
        self.remoteMachineStore.stopPeriodicConnectivityChecks(includingSelection: true)
        self.ssidStrategyApplyTask?.cancel()
        self.ssidStrategyApplyTask = nil
        self.ssidMonitorService.stop()
        self.trafficDecodeTask?.cancel()
        self.trafficDecodeTask = nil
        self.mihomoLogFlushTask?.cancel()
        self.mihomoLogFlushTask = nil
        self.autoStartTask?.cancel()
        self.autoStartTask = nil
    }

    private func prepareForTermination() {
        self.defaults.set(self.managedProxyTarget?.isLocal == true, forKey: self.systemProxyEnabledOnQuitKey)
        self.cancelOwnedTasks()
        self.flushPendingMihomoLogsIfNeeded()
        self.miholensLogStore?.flush()
        self.mihomoLogStore?.flush()
    }

    func applyAppAppearance() {
        let app = NSApplication.shared
        switch appearanceMode {
        case .system:
            app.appearance = nil
        case .light:
            app.appearance = NSAppearance(named: .aqua)
        case .dark:
            app.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func normalizeMode(_ raw: String?) -> CoreMode? {
        guard let raw else { return nil }
        return CoreMode(rawValue: raw.lowercased())
    }

    @discardableResult
    func validateConfigBeforeCoreLaunch(configPath: String) async -> Bool {
        guard let details = await self.configValidationFailureDetails(configPath: configPath) else {
            return true
        }

        self.handleConfigValidationFailure(configPath: configPath, details: details)
        return false
    }

    func configValidationFailureDetails(configPath: String) async -> String? {
        do {
            try await self.processManager.validateConfig(configPath: configPath)
            return nil
        } catch {
            let detailsRaw = self.coreErrorMessage(error).trimmingCharacters(in: .whitespacesAndNewlines)
            return detailsRaw.isEmpty ? tr("ui.common.unknown") : detailsRaw
        }
    }

    func handleConfigValidationFailure(configPath: String, details: String) {
        let fileName = URL(fileURLWithPath: configPath).lastPathComponent
        appendLog(level: "error", message: tr("log.config.validate_failed", fileName, details))
        self.presentConfigValidationFailedAlert(fileName: fileName, details: details)
    }

    func refreshProxyGroupsAfterRestart() async {
        for _ in 0..<8 {
            await refreshProxyGroups()
            if apiStatus == .healthy {
                return
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    func attemptAutoStartIfNeeded() async {
        if didAttemptAutoStart {
            return
        }
        didAttemptAutoStart = true
        await self.startCore(trigger: .auto)
    }

    private func completeCoreBootstrap(
        configPath: String,
        settingsOverlay: EditableSettingsSnapshot,
        options: CoreBootstrapOptions) async
    {
        let session = self.controllerSessionID
        func active() -> Bool { self.controllerSessionID == session && self.processManager.isRunning }
        guard active() else { return }
        lifecycle.phase = .idle
        apiStatus = .healthy
        resetTrafficPresentation()
        ensureAPIClient()
        startPolling()
        await refreshFromAPI(includeSlowCalls: true)

        guard active() else { return }
        await self.syncEditableSettingsOverlayForCoreBootstrap(
            settingsOverlay,
            syncingKey: options.overlaySyncingKey)
        guard active() else { return }
        await validateTunPermissionsOnStartup()
        guard active() else { return }
        await ensureTunStackOnStartupIfNeeded()
        guard active() else { return }
        await self.verifyTunAfterOverlayIfNeeded(overlay: settingsOverlay)
        guard active() else { return }
        enqueueProviderRefresh(trigger: options.providerTrigger)

        if options.refreshProxyGroupsAfterBootstrap {
            await self.refreshProxyGroupsAfterRestart()
        }

        guard active() else { return }
        scheduleSystemProxyStartupPostflight(
            refreshStatusBeforeOverlay: options.refreshSystemProxyBeforeOverlay,
            refreshStatusAfterBootstrap: options.refreshSystemProxyAfterBootstrap)

        defaults.set(configPath, forKey: lastSuccessfulConfigPathKey)
        startupErrorMessage = nil
        await self.restoreCoreFeaturesAfterStartupIfNeeded()
        guard active() else { return }
        enforceNetworkManagedCorePolicyIfNeeded()

        if options.autoTestGroupLatencies {
            Task { [weak self] in
                guard let self, self.isCurrentControllerSession(session) else { return }
                await self.refreshAllGroupLatencies()
            }
        }
    }

    private func overlayApplyingPendingCoreFeatureRecovery(_ overlay: EditableSettingsSnapshot)
        -> EditableSettingsSnapshot
    {
        guard let recovery = self.pendingCoreFeatureRecoveryState else { return overlay }
        guard recovery.tunEnabled else { return overlay }
        return overlay.withTunEnabled(true)
    }

    private func currentCoreFeatureRecoverySnapshot() -> CoreFeatureRecoveryState {
        self.mergeCoreFeatureRecoveryStates(
            CoreFeatureRecoveryState(
                systemProxyEnabled: self.managedProxyTarget?.isLocal == true,
                tunEnabled: self.isTunEnabled),
            self.pendingCoreFeatureRecoveryState)
    }

    private func mergeCoreFeatureRecoveryStates(
        _ first: CoreFeatureRecoveryState?,
        _ second: CoreFeatureRecoveryState?) -> CoreFeatureRecoveryState
    {
        CoreFeatureRecoveryState(
            systemProxyEnabled: (first?.systemProxyEnabled ?? false) || (second?.systemProxyEnabled ?? false),
            tunEnabled: (first?.tunEnabled ?? false) || (second?.tunEnabled ?? false))
    }

    private func prepareCoreFeatureRecoveryBeforeCoreTransition(
        fallbackRecovery: CoreFeatureRecoveryState,
        transitionKind: CoreTransitionKind,
        disableRuntimeTunBeforeStop: Bool) async
    {
        let runtimeRunningBeforeTransition = self.isRuntimeRunning
        let capturedRecovery = CoreFeatureRecoveryState(
            systemProxyEnabled: runtimeRunningBeforeTransition && self.managedProxyTarget?.isLocal == true,
            tunEnabled: runtimeRunningBeforeTransition && self.isTunEnabled)

        let baseRecovery: CoreFeatureRecoveryState = if capturedRecovery.shouldRecoverAnyFeature {
            capturedRecovery
        } else {
            fallbackRecovery
        }

        let recovery = self.mergeCoreFeatureRecoveryStates(baseRecovery, self.pendingCoreFeatureRecoveryState)
        self.pendingCoreFeatureRecoveryState = recovery.shouldRecoverAnyFeature ? recovery : nil

        if runtimeRunningBeforeTransition, recovery.tunEnabled {
            if transitionKind == .stop, disableRuntimeTunBeforeStop {
                do {
                    try await self.applyTunRuntimeChange(enabled: false)
                } catch {
                    self.appendLog(
                        level: "error",
                        message: self.tr("log.tun.toggle_failed", self.tunErrorMessage(error)))
                }
            }
            self.isTunEnabled = false
            self.appendLog(level: "info", message: self.tr("log.tun.toggled", self.tr("log.tun.disabled")))
        }

        self.localCoreExitGeneration += 1
        await self.clearLocalProxyAfterCoreExit()
    }

    func seedCoreFeatureRecoveryFromPersistedQuitState() {
        let wasSystemProxyEnabled = defaults.bool(forKey: systemProxyEnabledOnQuitKey)
        defaults.removeObject(forKey: systemProxyEnabledOnQuitKey)
        guard wasSystemProxyEnabled else { return }
        guard pendingCoreFeatureRecoveryState == nil else { return }
        pendingCoreFeatureRecoveryState = CoreFeatureRecoveryState(
            systemProxyEnabled: true,
            tunEnabled: false)
    }

    func restoreCoreFeaturesAfterStartupIfNeeded() async {
        guard !self.isRemoteTarget else { return }
        guard let recovery = self.pendingCoreFeatureRecoveryState else { return }
        guard recovery.shouldRecoverAnyFeature else {
            self.pendingCoreFeatureRecoveryState = nil
            return
        }
        guard self.processManager.isRunning else { return }

        if self.networkReachabilityStatus == .offline {
            return
        }

        let session = self.controllerSessionID
        let generation = self.localCoreExitGeneration
        func canRestore() -> Bool {
            self.isCurrentControllerSession(session) && generation == self.localCoreExitGeneration && self.processManager.isRunning
        }
        var remainingSystemProxyRecovery = recovery.systemProxyEnabled
        var remainingTunRecovery = recovery.tunEnabled

        if recovery.tunEnabled {
            var tunRestored = false
            do {
                let runtimeConfig = try await self.fetchRuntimeConfigSnapshot()
                guard canRestore() else { return }
                if runtimeConfig.tunEnabled != true {
                    try await self.patchTunConfig(enable: true)
                    guard canRestore() else { return }
                    try await self.verifyTunRuntimeState(expectedEnabled: true)
                    tunRestored = true
                } else if self.isTunEnabled {
                    tunRestored = true
                }
            } catch {
                self.appendLog(
                    level: "error",
                    message: self.tr("log.tun.toggle_failed", self.tunErrorMessage(error)))
            }

            guard canRestore() else { return }
            if tunRestored {
                self.isTunEnabled = true
                self.persistEditableSettingsSnapshot()
                remainingTunRecovery = false
                self.appendLog(level: "info", message: self.tr("log.tun.toggled", self.tr("log.tun.enabled")))
            }
        }

        if recovery.systemProxyEnabled {
            var shouldRefreshStatusAfterSync = false
            do {
                self.isProxySyncing = true
                defer { self.isProxySyncing = false }
                let target = try await self.resolveSystemProxyTargetFromRuntimeConfig()
                guard canRestore() else { return }
                let applied = try await self.enableManagedSystemProxy(host: target.host, ports: target.ports, onlyIfDisabled: true)
                guard canRestore() else { return }
                remainingSystemProxyRecovery = false
                if applied {
                    self.clearSystemProxyOpenFailureHint()
                    self.systemProxyActiveDisplay = self.buildSystemProxyDisplayString(host: target.host, ports: target.ports)
                    self.appendLog(level: "info", message: self.tr("log.system_proxy.toggled", self.tr("log.system_proxy.enabled")))
                } else {
                    self.appendLog(level: "info", message: self.tr("log.system_proxy.restore_skipped"))
                }
            } catch is CancellationError {
                return
            } catch {
                guard canRestore() else { return }
                self.appendLog(
                    level: "error",
                    message: self.tr("log.system_proxy.toggle_failed", self.systemProxyErrorMessage(error)))
                self.updateSystemProxyOpenFailureHint(for: error)
                await self.refreshSystemProxyHelperStatus()
                shouldRefreshStatusAfterSync = true
            }
            if shouldRefreshStatusAfterSync {
                await self.refreshSystemProxyStatus()
            }
        }

        guard canRestore() else { return }
        let remaining = CoreFeatureRecoveryState(
            systemProxyEnabled: remainingSystemProxyRecovery,
            tunEnabled: remainingTunRecovery)
        self.pendingCoreFeatureRecoveryState = remaining.shouldRecoverAnyFeature ? remaining : nil
    }
}
