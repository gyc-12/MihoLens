import Foundation

@MainActor
extension AppViewModel {
    var canEditCoreFlags: Bool {
        canEditControllerSettings && !isCoreSettingSyncing && (isRemoteTarget || canBeginNativeWrite)
    }

    /// Acquire the native write lock before the first await. Only touch an exact, applied profile.
    @discardableResult
    func saveLocalCoreSettings(_ patch: [String: ConfigPatchValue], label: String) async -> Bool {
        guard !isRemoteTarget, canEditCoreFlags, !Task.isCancelled, !patch.isEmpty else { return false }
        let session = controllerSessionID
        let process = processManager.status
        lifecycle.writer = .coreFlag
        settingsSyncingKey = label
        clearSettingsFeedback()
        defer {
            settingsSyncingKey = nil
            lifecycle.writer = nil
            scheduleNativeSnapshot()
        }
        do {
            guard let url = configService.selectedConfig, let applied = appliedProviderConfig,
                  applied.url == canonicalProviderPath(url), applied.status == process,
                  try NativeConfigTransaction.original(at: url) == applied.data
            else { throw QuickRuleError.contextChanged }
            func checkContext() throws {
                guard isCurrentControllerSession(session), !isRemoteTarget, isSelectedRoutingConfig(url),
                      processManager.isRunning, processManager.status == process, activeConfigURL == applied.url
                else { throw QuickRuleError.contextChanged }
            }
            let data = applied.data
            let edit = try await Task.detached(priority: .userInitiated) {
                try NativeCoreSettingsService.prepare(patch, url: url, data: data)
            }.value
            try checkContext()
            let client = try clientOrThrow()
            let before: ConfigSnapshot = try await client.request(.getConfigs)
            let original = try before.editableValues(matching: patch)
            let syncPorts = !Set(patch.keys).isDisjoint(with: ["port", "socks-port", "mixed-port"])
            if syncPorts, requiresSystemProxyListener, !before.systemProxyPorts(applying: patch).hasEnabledPort {
                throw NativeCoreSettingsService.Failure.lastProxyPort
            }
            try checkContext()
            var issued = false
            var verified: ConfigSnapshot?
            _ = try await quickRuleService.commit(edit, validate: { path in
                try await self.processManager.validateConfig(configPath: path)
                try checkContext()
            }, didWrite: {
                self.acknowledgeQuickRuleConfigWrite(url)
            }, apply: {
                try checkContext()
                if original != patch {
                    issued = true
                    try await client.requestNoResponse(.patchConfigs(body: patch.mapValues(\.jsonValue)))
                    try checkContext()
                }
                let current: ConfigSnapshot = try await client.request(.getConfigs)
                try checkContext()
                guard try current.editableValues(matching: patch) == patch else {
                    throw NativeCoreSettingsService.Failure.notApplied
                }
                verified = current
            }, restoreRuntime: {
                guard issued, self.controllerSessionID == session, !self.isRemoteTarget,
                      self.processManager.status == process else { return }
                try await Task { @MainActor in
                    var current: ConfigSnapshot? = try? await client.request(.getConfigs)
                    try checkContext()
                    if (try? current?.editableValues(matching: original)) != original {
                        try await client.requestNoResponse(.patchConfigs(body: original.mapValues(\.jsonValue)))
                        current = try await client.request(.getConfigs)
                        try checkContext()
                    }
                    guard let current, try current.editableValues(matching: original) == original else {
                        throw NativeCoreSettingsService.Failure.notApplied
                    }
                    self.applyRuntimeConfigSnapshot(current)
                }.value
            })
            updateAppliedProviderConfig(after: edit)
            if let verified { applyRuntimeConfigSnapshot(verified) }
            if syncPorts {
                await syncSystemProxyPortIfNeeded(shouldSync: true, previousPorts: systemProxyPorts(from: before))
            }
            guard isCurrentControllerSession(session) else { return false }
            let subscription = remoteConfigSubscriptions[url.lastPathComponent] != nil
            let message = tr(subscription ? "app.settings.saved.native_subscription" : "app.settings.saved.native_flag",
                             label, url.lastPathComponent)
            settingsSavedMessage = message
            scheduleSettingsFeedbackAutoClearIfNeeded(message: message)
            return true
        } catch {
            guard isCurrentControllerSession(session) else { return false }
            let reason: String
            switch error {
            case NativeCoreSettingsService.Failure.unsupportedYAML: reason = tr("app.settings.error.native_yaml")
            case NativeCoreSettingsService.Failure.notApplied: reason = tr("app.settings.error.native_unconfirmed")
            default: reason = configErrorText(error)
            }
            if case NativeCoreSettingsService.Failure.lastProxyPort = error {
                settingsFailure = .lastProxyPort
            } else {
                settingsErrorMessage = tr("app.settings.error.save_failed", label, reason)
            }
            appendLog(level: "error", message: settingsErrorMessage ?? reason)
            return false
        }
    }
}

extension ConfigSnapshot {
    func systemProxyPorts(applying patch: [String: ConfigPatchValue]) -> SystemProxyPorts {
        func portValue(_ key: String, _ current: Int?) -> Int? {
            if case let .int(value) = patch[key] { return value }
            return current
        }
        return SystemProxyPorts.resolve(mixedPort: portValue("mixed-port", mixedPort),
            httpPort: portValue("port", port), socksPort: portValue("socks-port", socksPort))
    }

    /// Use the very same shape for the apply check and rollback: never reset an unrelated field.
    func editableValues(matching patch: [String: ConfigPatchValue]) throws -> [String: ConfigPatchValue] {
        var values: [String: ConfigPatchValue] = [:]
        for (key, desired) in patch {
            switch key {
            case "allow-lan": values[key] = allowLan.map(ConfigPatchValue.bool)
            case "ipv6": values[key] = ipv6.map(ConfigPatchValue.bool)
            case "tcp-concurrent": values[key] = tcpConcurrent.map(ConfigPatchValue.bool)
            case "mode": values[key] = mode.map { .string($0.lowercased()) }
            case "log-level": values[key] = logLevel.map { .string($0.lowercased()) }
            case "port": values[key] = port.map(ConfigPatchValue.int)
            case "socks-port": values[key] = socksPort.map(ConfigPatchValue.int)
            case "mixed-port": values[key] = mixedPort.map(ConfigPatchValue.int)
            case "redir-port": values[key] = redirPort.map(ConfigPatchValue.int)
            case "tproxy-port": values[key] = tproxyPort.map(ConfigPatchValue.int)
            case "tun":
                guard case let .object(fields) = desired else { throw NativeCoreSettingsService.Failure.notApplied }
                var tunValues: [String: ConfigPatchValue] = [:]
                if fields["enable"] != nil, let enabled = tunEnabled { tunValues["enable"] = .bool(enabled) }
                if fields["stack"] != nil, let stack = tun?.stack { tunValues["stack"] = .string(stack.lowercased()) }
                guard tunValues.count == fields.count else { throw NativeCoreSettingsService.Failure.notApplied }
                values[key] = .object(tunValues)
            default: throw NativeCoreSettingsService.Failure.unsupportedYAML
            }
            guard values[key] != nil else { throw NativeCoreSettingsService.Failure.notApplied }
        }
        return values
    }
}
