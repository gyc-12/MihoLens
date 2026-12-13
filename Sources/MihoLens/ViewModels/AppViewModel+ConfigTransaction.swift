import Foundation

@MainActor
extension AppViewModel {
    func configErrorText(_ error: Error) -> String {
        switch error {
        case QuickRuleError.contextChanged: tr("log.config.context_changed")
        case QuickRuleError.invalidConfig: tr("log.config.invalid_yaml")
        default: quickRuleErrorText(error)
        }
    }

    enum ReplacementResult: Equatable { case unchanged, saved, applied }

    /// The download deliberately runs outside the writer lock. A completed edit invalidates its baseline.
    func replaceNativeConfig(at url: URL, load: () async throws -> Data) async throws -> ReplacementResult {
        let name = url.lastPathComponent
        let directory = configService.configDirectory
        let selected = configService.selectedConfig
        let subscription = remoteConfigSubscriptions[name]
        let session = controllerSessionID
        let process = processManager.status
        let original = try NativeConfigTransaction.original(at: url)
        func verifyTarget() throws {
            guard isCurrentControllerSession(session), configService.configDirectory == directory,
                  directory?.standardizedFileURL == url.deletingLastPathComponent().standardizedFileURL,
                  configService.selectedConfig == selected, remoteConfigSubscriptions[name] == subscription,
                  processManager.status == process else { throw QuickRuleError.contextChanged }
        }
        let data = try await load()
        try await Task.detached(priority: .utility) { try ConfigImportService.validateClashConfigData(data) }.value
        try verifyTarget()
        guard try NativeConfigTransaction.original(at: url) == original else { throw QuickRuleError.contextChanged }
        guard data != original else { return .unchanged }
        // An inactive local file can still be maintained while the panel displays another machine.
        guard canChangeMachineTarget, !modeSwitchInFlight, providerUpdating.isEmpty else { throw QuickRuleError.contextChanged }
        lifecycle.writer = .replacement
        defer { lifecycle.writer = nil }
        let active = processManager.isRunning && activeConfigURL == canonicalProviderPath(url)
        guard !active || (!isRemoteTarget && original != nil && isSelectedRoutingConfig(url)) else { throw QuickRuleError.contextChanged }
        let client = active ? try clientOrThrow() : nil
        let previous = original ?? Data()
        let edit = NativeRuleEdit(configURL: url, originalConfig: previous, targetURL: url, originalData: previous,
                                  updatedData: data, provider: nil, creating: original == nil)
        var nextPayload = ""
        var oldPayload = ""
        let service = quickRuleService
        let backup = try await service.commit(edit, validate: { path in
            try await self.processManager.validateConfig(configPath: path)
            try verifyTarget()
            if let client {
                let runtime: [String: JSONValue] = try await client.request(.getConfigs)
                let old = self.appliedProviderConfig?.data ?? previous
                (nextPayload, oldPayload) = try await Task.detached(priority: .utility) {
                    try (service.reloadPayload(data, runtime: runtime), service.reloadPayload(old, runtime: runtime))
                }.value
                try verifyTarget()
            }
        }, didWrite: {
            self.acknowledgeQuickRuleConfigWrite(url)
        }, apply: {
            guard let client else { return }
            self.proxyProviderPresentationGeneration &+= 1
            try await client.requestNoResponse(.putConfigs(force: false, path: "", payload: nextPayload))
            try verifyTarget()
        }, restoreRuntime: {
            guard let client, self.processManager.status == process, self.controllerSessionID == session else { return }
            let payload = oldPayload
            try await Task { @MainActor in
                try await client.requestNoResponse(.putConfigs(force: false, path: "", payload: payload))
            }.value
        })
        if active { rememberAppliedProviderConfig(url: url, data: data) }
        reloadConfigFileList()
        if let backup { appendLog(level: "info", message: tr("log.config.backup_created", backup.path)) }
        if active { await refreshProvidersAndRules() }
        return active ? .applied : .saved
    }

    var activeConfigURL: URL? {
        guard processManager.isRunning else { return nil }
        if let appliedProviderConfig, appliedProviderConfig.status == processManager.status { return appliedProviderConfig.url }
        if let path = defaults.string(forKey: lastSuccessfulConfigPathKey) { return canonicalProviderPath(URL(fileURLWithPath: path)) }
        return configService.selectedConfig.map(canonicalProviderPath)
    }
}
