import Foundation

@MainActor
extension AppViewModel {
    enum EditableCoreSetting: String, CaseIterable, Identifiable {
        case allowLan = "allow-lan"
        case ipv6
        case tcpConcurrent = "tcp-concurrent"
        case logLevel = "log-level"

        var id: String {
            self.rawValue
        }

        var configKey: String {
            self.rawValue
        }
    }

    private func boolStateKeyPath(for setting: EditableCoreSetting) -> ReferenceWritableKeyPath<AppViewModel, Bool>? {
        switch setting {
        case .allowLan:
            \.settingsAllowLan
        case .ipv6:
            \.settingsIPv6
        case .tcpConcurrent:
            \.settingsTCPConcurrent
        case .logLevel:
            nil
        }
    }

    private func stringStateKeyPath(for setting: EditableCoreSetting)
    -> ReferenceWritableKeyPath<AppViewModel, String>? {
        switch setting {
        case .logLevel:
            \.settingsLogLevel
        case .allowLan, .ipv6, .tcpConcurrent:
            nil
        }
    }

    func boolValue(for setting: EditableCoreSetting) -> Bool {
        guard let keyPath = self.boolStateKeyPath(for: setting) else {
            assertionFailure("Setting \(setting.configKey) does not store a Bool")
            return false
        }
        return self[keyPath: keyPath]
    }

    func stringValue(for setting: EditableCoreSetting) -> String {
        guard let keyPath = self.stringStateKeyPath(for: setting) else {
            assertionFailure("Setting \(setting.configKey) does not store a String")
            return ""
        }
        return self[keyPath: keyPath]
    }

    func applyEditableCoreSetting(_ setting: EditableCoreSetting, to value: Bool) async {
        guard self.boolStateKeyPath(for: setting) != nil else {
            assertionFailure("Setting \(setting.configKey) does not accept Bool updates")
            return
        }
        if self.isRemoteTarget {
            await self.patchSingleConfig(setting.configKey, value: .bool(value))
        } else {
            await self.saveLocalCoreSettings([setting.configKey: .bool(value)], label: setting.configKey)
        }
    }

    func applyEditableCoreSetting(_ setting: EditableCoreSetting, to value: String) async {
        guard self.stringStateKeyPath(for: setting) != nil else {
            assertionFailure("Setting \(setting.configKey) does not accept String updates")
            return
        }

        let normalized = value.trimmed
        if setting == .logLevel, ConfigLogLevel(rawValue: normalized) == nil {
            settingsErrorMessage = tr("app.settings.error.invalid_log_level", value)
            settingsSavedMessage = nil
            return
        }

        if isRemoteTarget {
            await patchSingleConfig(setting.configKey, value: .string(normalized))
        } else {
            await saveLocalCoreSettings([setting.configKey: .string(normalized)], label: setting.configKey)
        }
    }

    func applyProxyPorts(autoSaved: Bool = false) async {
        guard self.canEditCoreFlags else { return }
        cancelProxyPortsAutoSave()
        let fields = proxyPortFields.filter { field in
            guard let previous = lastSyncedEditableSettings else { return !field.value.trimmed.isEmpty }
            return field.value.trimmed != previous.proxyPortText(for: field.key)
        }
        guard !fields.isEmpty, let body = validatedPortPatchBody(
            fields: fields, errorMessageKey: "app.settings.error.port_range", skipEmptyValues: false) else { return }
        if isRemoteTarget {
            if requiresSystemProxyListener,
               !Self.resolveSystemProxyPorts(mixedPort: Int(settingsMixedPort.trimmed),
                   httpPort: Int(settingsPort.trimmed), socksPort: Int(settingsSocksPort.trimmed)).hasEnabledPort {
                if let previous = lastSyncedEditableSettings { applyEditableSettingsSnapshotToUI(previous) }
                clearSettingsFeedback()
                settingsFailure = .lastProxyPort
                return
            }
            let success = tr(autoSaved ? "app.settings.saved.ports_auto" : "app.settings.saved.ports")
            await patchConfigBody(body, syncingKey: autoSaved ? "ports-auto" : "ports", successMessage: success)
        } else {
            // A port edit must not turn all omitted ports into explicit overrides.
            let saved = await saveLocalCoreSettings(body, label: fields.map(\.key).joined(separator: ", "))
            if !saved, let previous = lastSyncedEditableSettings {
                applyEditableSettingsSnapshotToUI(previous)
            }
        }
    }

    func scheduleProxyPortsAutoSaveIfNeeded() {
        guard canEditControllerSettings, !suppressSettingsPersistence else { return }
        controllerSession.proxyPortsAutoSaveTask?.cancel()
        let session = controllerSessionID
        let target = configService.selectedConfig
        controllerSession.proxyPortsAutoSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(750))
                // An unrelated native edit may own the writer. Preserve the field until it
                // completes, but never replay a draft in another session or on a different file.
                while let self, self.isCurrentControllerSession(session), self.canEditControllerSettings,
                      !self.canEditCoreFlags {
                    try await Task.sleep(for: .milliseconds(100))
                }
            } catch { return }
            guard let self, self.isCurrentControllerSession(session) else { return }
            self.controllerSession.proxyPortsAutoSaveTask = nil
            guard self.isRemoteTarget || self.configService.selectedConfig == target else { return }
            await self.applyProxyPorts(autoSaved: true)
        }
    }

    func cancelProxyPortsAutoSave() {
        controllerSession.proxyPortsAutoSaveTask?.cancel()
        controllerSession.proxyPortsAutoSaveTask = nil
    }

    func syncEditableSettings(from config: ConfigSnapshot) {
        let incoming = EditableSettingsSnapshot(config: config)

        // Only unsent text edits may diverge from a fresh controller read. In particular,
        // never replay mode, ports, TUN or log level from another profile's preferences.
        let previous = lastSyncedEditableSettings
        if controllerSession.proxyPortsAutoSaveTask != nil, let previous {
            settingsAllowLan = incoming.allowLan
            settingsIPv6 = incoming.ipv6
            settingsTCPConcurrent = incoming.tcpConcurrent
            settingsLogLevel = incoming.logLevel
            currentMode = incoming.mode
            isTunEnabled = incoming.tunEnabled
            syncEditableFields(from: previous, to: incoming, fields: [
                (\.settingsPort, \.port), (\.settingsSocksPort, \.socksPort), (\.settingsMixedPort, \.mixedPort),
                (\.settingsRedirPort, \.redirPort), (\.settingsTProxyPort, \.tproxyPort),
            ])
        } else {
            applyEditableSettingsSnapshotToUI(incoming)
        }
        lastSyncedEditableSettings = incoming
        if controllerSession.proxyPortsAutoSaveTask == nil { persistEditableSettingsSnapshot() }
    }

    func currentEditableSettingsSnapshot() -> EditableSettingsSnapshot {
        EditableSettingsSnapshot(
            mode: currentMode,
            allowLan: settingsAllowLan,
            ipv6: settingsIPv6,
            tcpConcurrent: settingsTCPConcurrent,
            tunEnabled: isTunEnabled,
            logLevel: settingsLogLevel,
            port: settingsPort,
            socksPort: settingsSocksPort,
            mixedPort: settingsMixedPort,
            redirPort: settingsRedirPort,
            tproxyPort: settingsTProxyPort)
    }
}

private extension EditableSettingsSnapshot {
    func proxyPortText(for key: String) -> String {
        switch key {
        case "port": port
        case "socks-port": socksPort
        case "mixed-port": mixedPort
        case "redir-port": redirPort
        case "tproxy-port": tproxyPort
        default: ""
        }
    }
}
