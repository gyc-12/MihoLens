import Foundation

@MainActor
extension AppViewModel {
    func effectiveMixedPort() -> Int {
        if self.mixedPort > 0 {
            return self.mixedPort
        }

        let trimmed = self.settingsMixedPort.trimmed
        if let value = Int(trimmed), (1...65535).contains(value) {
            return value
        }

        return 7890
    }

    func applyEditableSettingsSnapshotToUI(_ snapshot: EditableSettingsSnapshot) {
        suppressSettingsPersistence = true
        currentMode = snapshot.mode
        settingsAllowLan = snapshot.allowLan
        settingsIPv6 = snapshot.ipv6
        settingsTCPConcurrent = snapshot.tcpConcurrent
        isTunEnabled = snapshot.tunEnabled
        settingsLogLevel = snapshot.logLevel
        settingsPort = snapshot.port
        settingsSocksPort = snapshot.socksPort
        settingsMixedPort = snapshot.mixedPort
        settingsRedirPort = snapshot.redirPort
        settingsTProxyPort = snapshot.tproxyPort
        suppressSettingsPersistence = false
    }

    func patchSingleConfig(_ key: String, value: ConfigPatchValue) async {
        _ = await self.patchConfigBody(
            [key: value],
            syncingKey: key,
            successMessage: tr("app.settings.saved.single_key", key))
    }

    @discardableResult
    func patchConfigBody(
        _ body: [String: ConfigPatchValue],
        syncingKey: String,
        successMessage: String) async -> Bool
    {
        guard isRemoteTarget, canEditCoreFlags, !Task.isCancelled else { return false }
        let session = controllerSessionID
        controllerSession.settingsFeedbackClearTask?.cancel()
        controllerSession.settingsFeedbackClearTask = nil
        settingsSyncingKey = syncingKey
        settingsErrorMessage = nil
        settingsSavedMessage = nil
        defer { settingsSyncingKey = nil }
        let patchKeysDescription = body.keys.sorted().joined(separator: ", ")
        do {
            self.ensureAPIClient()
            let client = try self.clientOrThrow()
            appendLog(level: "info", message: "PATCH /configs [\(patchKeysDescription)]")
            try await client.requestNoResponse(.patchConfigs(body: body.mapValues(\.jsonValue)))
            guard self.isCurrentControllerSession(session) else { return false }
            appendLog(level: "info", message: "PATCH /configs succeeded [\(patchKeysDescription)]")
            await refreshFromAPI(includeSlowCalls: false)
            guard self.isCurrentControllerSession(session) else { return false }
            await self.reconcileEditableSettingsWithRuntimeConfig()
            guard self.isCurrentControllerSession(session) else { return false }
            settingsSavedMessage = successMessage
            self.scheduleSettingsFeedbackAutoClearIfNeeded(message: successMessage)
            return true
        } catch {
            guard self.isCurrentControllerSession(session) else { return false }
            appendLog(
                level: "error",
                message: "PATCH /configs failed [\(patchKeysDescription)]: \(error.localizedDescription)")
            let message = tr("app.settings.error.save_failed", syncingKey, error.localizedDescription)
            settingsErrorMessage = message
            settingsSavedMessage = nil
            await refreshFromAPI(includeSlowCalls: false)
            guard self.isCurrentControllerSession(session) else { return false }
            await self.reconcileEditableSettingsWithRuntimeConfig()
            guard self.isCurrentControllerSession(session) else { return false }
            return false
        }
    }

    func clearSettingsFeedback() {
        controllerSession.settingsFeedbackClearTask?.cancel()
        controllerSession.settingsFeedbackClearTask = nil
        settingsSavedMessage = nil
        settingsErrorMessage = nil
    }

    func scheduleSettingsFeedbackAutoClearIfNeeded(message: String) {
        guard message.trimmedNonEmpty != nil else { return }

        controllerSession.settingsFeedbackClearTask?.cancel()
        controllerSession.settingsFeedbackClearTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch {
                return
            }

            guard let self else { return }
            if self.settingsSavedMessage == message {
                self.settingsSavedMessage = nil
            }
        }
    }

    func clientOrThrow() throws -> MihomoAPIService {
        if apiClient == nil {
            ensureAPIClient()
        }
        if let apiClient {
            return apiClient
        }
        throw APIError.invalidURL
    }

    func syncSystemProxyPortIfNeeded(shouldSync: Bool, previousPorts: SystemProxyPorts?) async {
        guard shouldSync, isSystemProxyEnabled, let managed = self.managedProxyTarget, managed.isLocal else { return }
        let session = self.controllerSessionID
        do {
            let target = try await resolveSystemProxyTargetFromRuntimeConfig()
            guard try await self.isSystemProxyConfigured(host: managed.host, ports: managed.ports),
                  self.isCurrentControllerSession(session), self.managedProxyTarget == managed,
                  self.processManager.isRunning else { return }
            try await enableManagedSystemProxy(host: target.host, ports: target.ports)
            try await self.applyCurrentSystemProxyExceptionsIfNeeded()
            systemProxyActiveDisplay = buildSystemProxyDisplayString(host: target.host, ports: target.ports)
            appendLog(level: "info", message: tr("log.system_proxy.port_synced", target.ports.primaryPort ?? 0))

            if let previousPorts, previousPorts != target.ports {
                await closeAllConnections()
            }
        } catch {
            appendLog(level: "error", message: tr("log.system_proxy.port_sync_failed", systemProxyErrorMessage(error)))
            await self.refreshSystemProxyHelperStatus()
        }
    }

    func reconcileEditableSettingsWithRuntimeConfig() async {
        do {
            _ = try await self.fetchRuntimeConfigSnapshot()
        } catch {
            appendLog(level: "error", message: "Settings reconciliation failed: \(error.localizedDescription)")
        }
    }

    var proxyPortFields: [SettingsPortField] {
        [
            SettingsPortField(key: "port", value: settingsPort),
            SettingsPortField(key: "socks-port", value: settingsSocksPort),
            SettingsPortField(key: "mixed-port", value: settingsMixedPort),
            SettingsPortField(key: "redir-port", value: settingsRedirPort),
            SettingsPortField(key: "tproxy-port", value: settingsTProxyPort),
        ]
    }

    func validatedPortPatchBody(
        fields: [SettingsPortField],
        errorMessageKey: String,
        skipEmptyValues: Bool) -> [String: ConfigPatchValue]?
    {
        var body: [String: ConfigPatchValue] = [:]

        for field in fields {
            let trimmedValue = field.value.trimmed
            if skipEmptyValues, trimmedValue.isEmpty {
                continue
            }

            guard let intValue = Int(trimmedValue), (0...65535).contains(intValue) else {
                settingsErrorMessage = tr(errorMessageKey, field.key)
                settingsSavedMessage = nil
                return nil
            }

            body[field.key] = .int(intValue)
        }

        return body
    }

    func syncEditableFields<Value: Equatable>(
        from previous: EditableSettingsSnapshot,
        to incoming: EditableSettingsSnapshot,
        fields: [(ReferenceWritableKeyPath<AppViewModel, Value>, KeyPath<EditableSettingsSnapshot, Value>)])
    {
        for (stateKeyPath, snapshotKeyPath) in fields {
            guard self[keyPath: stateKeyPath] == previous[keyPath: snapshotKeyPath] else { continue }
            self[keyPath: stateKeyPath] = incoming[keyPath: snapshotKeyPath]
        }
    }
}
