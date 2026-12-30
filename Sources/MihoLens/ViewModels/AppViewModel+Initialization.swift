import Foundation

@MainActor
extension AppViewModel {
    func configureManagedProcessCallbacks() {
        self.mihomoBinaryPath = self.processManager.detectedBinaryPath ?? "-"
        if let managedProcess = self.processManager as? MihomoProcessManager {
            managedProcess.onLog = { [weak self] line in
                Task { @MainActor in
                    guard self?.isRemoteTarget != true else { return }
                    self?.appendMihomoLog(level: Self.processLogLevel(line), message: line)
                }
            }
            managedProcess.onTermination = { [weak self] code in
                Task { @MainActor in
                    guard let self, !self.processManager.isRunning else { return }
                    let message = await self.handleLocalCoreTermination(code: code)
                    if self.coreActionState == .idle, !self.processManager.isRunning {
                        self.presentCoreFailureAlert(
                            title: self.tr("app.core.alert.process_terminated.title"),
                            message: message,
                            dedupeKey: "core-process-terminated",
                            style: .critical)
                    }
                }
            }
        }
    }

    @discardableResult
    func handleLocalCoreTermination(code: Int32?) async -> String {
        self.localCoreExitGeneration += 1
        let message = code.map { self.tr("log.process.terminated", $0) } ?? self.tr("log.process.background_exit")
        self.appendLog(level: "error", message: message)
        self.appliedProviderConfig = nil
        let localTun = self.isRemoteTarget ? self.localSettingsBeforeRemoteSwitch?.tunEnabled == true : self.isTunEnabled
        let recovery = CoreFeatureRecoveryState(
            systemProxyEnabled: self.managedProxyTarget?.isLocal == true
                || (!self.isRemoteTarget && self.systemProxyEnableIntentInFlight)
                || self.pendingCoreFeatureRecoveryState?.systemProxyEnabled == true,
            tunEnabled: localTun || self.pendingCoreFeatureRecoveryState?.tunEnabled == true)
        self.pendingCoreFeatureRecoveryState = recovery.shouldRecoverAnyFeature ? recovery : nil
        self.localSettingsBeforeRemoteSwitch = self.localSettingsBeforeRemoteSwitch?.withTunEnabled(false)
        if self.isRemoteTarget {
            self.trafficStatisticsCollector.reset(targetID: "local")
        } else {
            self.resetStoppedRuntime(failed: true)
        }
        if let hint = await self.clearLocalProxyAfterCoreExit() {
            return message + "\n\n" + hint
        }
        return message
    }

    func bootstrapDirectoriesAndLogs() {
        do {
            try self.workingDirectoryManager.bootstrapDirectories()
            ensureLogFileExists()
            seedBundledConfigIfNeeded()
        } catch {
            appendLog(level: "error", message: tr("log.working_dir_init_failed", error.localizedDescription))
        }
    }

    func start() {
        guard !self.didStart else { return }
        self.didStart = true
        self.bootstrapDirectoriesAndLogs()
        self.performDeferredInitialization()
    }

    private func performDeferredInitialization() {
        restoreSavedConfigDirectory()
        restoreLastSuccessfulConfigIfAvailable()
        self.remoteConfigSubscriptions = loadPersistedRemoteConfigSubscriptions()
        pruneRemoteConfigSubscriptionsIfNeeded()
        restartRemoteConfigBackgroundTasksIfNeeded()
        self.ssidStrategyRules = loadPersistedSSIDStrategyRules()
        self.pruneSSIDStrategyRulesIfNeeded()
        self.remoteMachineStore.resetActiveTarget()
        let resumed = self.resumeBackgroundCoreIfPresent()
        if !resumed {
            if let configPath = self.configService.selectedConfig?.path {
                _ = self.applyExternalControllerFromSelectedConfigFile(configPath: configPath)
            } else {
                self.refreshControllerUIURL()
            }
        }
        // UserDefaults is never a source of truth for the selected profile.
        self.scheduleNativeSnapshot()
        let persistedSystemProxyExceptions = loadPersistedSystemProxyExceptions() ?? Self.defaultSystemProxyExceptions
        self.replaceSystemProxyExceptionsDraft(with: persistedSystemProxyExceptions)
        self.lastSavedSystemProxyExceptions = self.normalizedSystemProxyExceptionValues(persistedSystemProxyExceptions)

        self.seedCoreFeatureRecoveryFromPersistedQuitState()
        let session = self.controllerSessionID
        self.controllerSession.startupRefreshTask = Task { [weak self] in
            guard let self, self.isCurrentControllerSession(session) else { return }
            await self.refreshFromAPI(includeSlowCalls: true)
            guard self.isCurrentControllerSession(session) else { return }
            if resumed, self.managedProxyTarget != nil {
                await self.refreshSystemProxyStatus()
            } else if self.hasSystemProxyOpenIntent {
                await self.refreshSystemProxyHelperStatus()
                guard self.isCurrentControllerSession(session) else { return }
                await self.refreshSystemProxyStatus()
                guard self.isCurrentControllerSession(session) else { return }
                await self.ensureSystemProxyConsistencyOnFirstLaunchIfNeeded()
            } else {
                self.resetSystemProxyObservedState()
                self.didCheckSystemProxyConsistencyOnLaunch = true
            }
        }

        self.startConfigDirectoryMonitoringIfNeeded()
        let shouldStartCoreForRelaunch = self.defaults.bool(forKey: self.relaunchStartCoreOnceKey)
        self.defaults.removeObject(forKey: self.relaunchStartCoreOnceKey)
        if (self.autoStartCore || shouldStartCoreForRelaunch), !resumed {
            if !self.shouldDeferAutoStartForMissingManagedCore() {
                self.autoStartTask = Task { [weak self] in
                    await self?.attemptAutoStartIfNeeded()
                }
            }
        }

        self.refreshSSIDStrategyState(requestAuthorizationIfNeeded: self.ssidStrategyEnabled)
        self.updateNetworkReachabilityMonitoringState()
        self.refreshMenuBarDisplaySnapshotIfNeeded()
    }
}

extension AppViewModel {
    static func resolveBundledMihomoCoreFlag() -> Bool {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "MihoLensBundlesMihomoCore") else {
            return true
        }

        if let number = value as? NSNumber {
            return number.boolValue
        }
        if let string = value as? String {
            return NSString(string: string).boolValue
        }
        return true
    }

    func hasInstalledManagedMihomoCore() -> Bool {
        FileManager.default.fileExists(atPath: workingDirectoryManager.managedMihomoBinaryURL.path)
    }

    func shouldDeferAutoStartForMissingManagedCore() -> Bool {
        !bundlesMihomoCore && !self.hasInstalledManagedMihomoCore()
    }

    func coreErrorMessage(_ error: Error) -> String {
        if let binaryResolutionError = error as? MihomoBinaryResolutionError {
            switch binaryResolutionError {
            case let .binaryNotFound(expectedDirectory):
                return tr("app.core.error.binary_not_found", expectedDirectory)
            }
        }

        return error.localizedDescription
    }
}
