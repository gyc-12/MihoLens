import Foundation

@MainActor
extension AppViewModel {
    var canChangeMachineTarget: Bool {
        !self.isConfiguringConnectionTarget && !self.isCoreActionProcessing && !self.isCoreSettingSyncing
            && !self.isTunSyncing && !self.isProxySyncing && !self.isProxyProviderSaving
    }

    var canEditControllerSettings: Bool {
        guard !self.isConfiguringConnectionTarget else { return false }
        return self.isRemoteTarget ? self.lastSyncedEditableSettings != nil : self.processManager.isRunning
    }

    func isCurrentControllerSession(_ id: UUID) -> Bool {
        !Task.isCancelled && self.controllerSessionID == id
    }

    func switchToMachineTarget(_ target: MachineTarget) async {
        guard self.canChangeMachineTarget else { return }
        self.controllerSession.selectionGeneration += 1
        let selection = self.controllerSession.selectionGeneration
        let session = self.controllerSessionID
        if case let .remote(machine) = target {
            let status = await self.remoteMachineStore.refreshConnectivity(for: machine)
            guard status.isConnected, self.remoteMachineStore.machines.contains(machine) else { return }
        }
        guard selection == self.controllerSession.selectionGeneration, self.canChangeMachineTarget, self.isCurrentControllerSession(session) else { return }
        await self.bindMachineTarget(target)
    }

    enum RemoteMachineSaveResult: Equatable {
        case saved
        case blocked
        case rebindFailed(String)
    }

    func saveRemoteMachine(_ machine: RemoteMachine) async -> RemoteMachineSaveResult {
        guard let previous = self.remoteMachineStore.machines.first(where: { $0.id == machine.id }) else {
            self.remoteMachineStore.addMachine(machine)
            return .saved
        }
        let rebind = self.remoteMachineStore.activeTargetID == machine.id
            && (!previous.hasSameConnection(as: machine) || self.lastSyncedEditableSettings == nil || self.apiStatus == .failed)
        guard !rebind || self.canChangeMachineTarget else { return .blocked }
        self.remoteMachineStore.updateMachine(machine)
        if rebind, let failure = await self.bindMachineTarget(.remote(machine)) {
            return .rebindFailed(failure)
        }
        return .saved
    }

    @discardableResult
    private func bindMachineTarget(_ target: MachineTarget) async -> String? {
        self.isConfiguringConnectionTarget = true
        if !self.isRemoteTarget { self.localSettingsBeforeRemoteSwitch = self.currentEditableSettingsSnapshot() }
        self.activatedTabRefreshGeneration += 1
        self.cancelProviderRefresh(reason: "superseded")
        self.invalidateControllerSession()
        let session = self.controllerSessionID
        self.isRuleProvidersRefreshing = false
        self.modeSwitchInFlight = false
        self.cancelDeferredEditableSettingsOverlaySync()
        self.cancelProxyPortsAutoSave()
        self.pendingAppLaunchOverlaySettings = nil
        self.preserveLocalSettingsOnNextSync = false
        self.settingsErrorMessage = nil
        self.settingsSavedMessage = nil
        self.apiClient = nil
        self.controllerSecret = nil
        self.apiStatus = .unknown
        self.version = "-"
        self.logLevel = ConfigLogLevel.info.rawValue
        self.lastAPIRefreshErrorFingerprint = nil
        self.cancelPolling()
        self.trafficStatisticsCollector.switchTarget()
        self.runtimeFindProcessMode = nil
        self.remoteMachineStore.selectTarget(target)
        self.resetTrafficPresentation()
        self.resetLogsForTargetChange()
        self.clearProxyPresentation()
        self.ruleItems = []
        self.ruleProviders = [:]
        self.rulesCount = 0
        self.providerRuleCount = 0
        self.lastSyncedEditableSettings = nil
        self.tunStack = nil
        self.port = nil
        self.socksPort = nil
        self.mixedPort = 0
        self.redirPort = nil
        self.tproxyPort = nil
        let emptySettings = EditableSettingsSnapshot(
            mode: .rule, allowLan: false, ipv6: false, tcpConcurrent: false, tunEnabled: false,
            logLevel: ConfigLogLevel.info.rawValue, port: "", socksPort: "", mixedPort: "", redirPort: "", tproxyPort: "")

        switch target {
        case .local:
            self.lifecycle.phase = .idle
            self.applyExternalUIConfiguration(hasURL: false, name: nil)
            self.appendLog(level: "info", message: self.tr("log.remote.switched_to_local"))
            if let configPath = await self.resolveSelectedConfigPath() {
                self.applyExternalControllerFromSelectedConfigFile(configPath: configPath)
            } else {
                let fallback = "127.0.0.1:9090"
                self.controller = fallback
                self.externalControllerDisplay = fallback
                self.localExternalControllerDisplay = fallback
                self.refreshControllerUIURL()
                self.ensureAPIClient()
            }

            // Reattaching to a running core reads its live settings without replaying the launch overlay.
            let local = self.localSettingsBeforeRemoteSwitch ?? self.loadPersistedEditableSettingsSnapshot() ?? emptySettings
            self.applyEditableSettingsSnapshotToUI(local)
            self.localSettingsBeforeRemoteSwitch = nil

        case let .remote(machine):
            self.lifecycle.phase = .connecting
            self.applyEditableSettingsSnapshotToUI(emptySettings)
            self.appendLog(
                level: "info",
                message: self.tr("log.remote.switched_to_remote", machine.name, machine.displayAddress))
            self.controller = machine.controllerAddress
            self.controllerSecret = machine.secret
            self.externalControllerDisplay = machine.displayAddress
            self.applyExternalUIConfiguration(hasURL: false, name: nil)
            self.ensureAPIClient()
        }

        self.isConfiguringConnectionTarget = false
        await self.scheduleNativeSnapshot()?.value
        guard self.isCurrentControllerSession(session) else { return nil }
        await self.refreshFromAPI(includeSlowCalls: true)

        guard self.isCurrentControllerSession(session) else { return nil }
        if self.lastSyncedEditableSettings == nil, self.isRemoteTarget || self.processManager.isRunning {
            _ = try? await self.fetchRuntimeConfigSnapshot()
        }

        guard self.isCurrentControllerSession(session) else { return nil }
        if case .local = target {
            self.refreshSSIDStrategyState(requestAuthorizationIfNeeded: self.ssidStrategyEnabled)
            await self.applySSIDStrategyForCurrentSSIDIfNeeded()
        }

        guard self.isCurrentControllerSession(session) else { return nil }
        var failureMessage: String?
        switch target {
        case let .remote(machine):
            if self.lastSyncedEditableSettings == nil {
                let message = self.tr("log.remote.rebind_failed", machine.displayAddress)
                self.apiStatus = .failed
                self.lifecycle.phase = .failed
                self.remoteMachineStore.machineStatuses[machine.id] = .failed(reason: message)
                self.appendLog(level: "error", message: message)
                failureMessage = message
            }
        case .local:
            self.lifecycle.phase = .idle
        }
        self.updateDataAcquisitionPolicy()
        return failureMessage
    }
}
