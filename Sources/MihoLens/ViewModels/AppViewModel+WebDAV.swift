import Foundation

@MainActor
extension AppViewModel {
    func captureWebDAVBackup() async throws -> WebDAVBackup {
        guard !isRemoteTarget, !isQuickRuleSaving, let directory = configService.configDirectory else { throw QuickRuleError.contextChanged }
        let version = self.currentAppVersionText
        let host = ProcessInfo.processInfo.hostName
        return try await Task.detached(priority: .utility) {
            try WebDAVBackupStore().capture(directory: directory, appVersion: version, hostName: host)
        }.value
    }

    func restoreWebDAVBackup(_ plan: WebDAVBackupStore.Preview) async throws -> URL {
        guard canBeginNativeWrite, configService.configDirectory == plan.directory else { throw QuickRuleError.contextChanged }
        lifecycle.writer = .restore
        defer {
            lifecycle.writer = nil
            reloadConfigFileList()
        }
        let running = processManager.status
        let session = controllerSessionID
        let active = activeConfigURL
        let service = quickRuleService
        let store = WebDAVBackupStore()
        func checkContext() throws {
            guard isCurrentControllerSession(session), processManager.status == running, !isRemoteTarget,
                  configService.configDirectory == plan.directory else { throw QuickRuleError.contextChanged }
        }
        var client: MihomoAPIService?
        var updated = "", previous = ""
        var activeChange: WebDAVBackupStore.Change?
        var issuedReload = false
        let safety = try await store.restore(plan, validate: { changes in
            try await store.validateCandidates(changes, core: self.processManager)
            try checkContext()
            guard let change = changes.first(where: { self.canonicalProviderPath($0.url) == active }) else { return }
            guard !change.isRuleSet, let original = change.original else { throw WebDAVError.invalidBackup }
            let api = try self.clientOrThrow()
            let runtime: [String: JSONValue] = try await api.request(.getConfigs)
            let baseline = self.appliedProviderConfig?.data ?? original
            let requireListener = self.requiresSystemProxyListener
            (updated, previous) = try await Task.detached(priority: .utility) {
                try (service.reloadPayload(change.updated, runtime: runtime, settingsFromFile: NativeCoreSettingsService.profileLoadKeys,
                                           requireProxyListener: requireListener),
                     service.reloadPayload(baseline, runtime: runtime))
            }.value
            try checkContext()
            client = api
            activeChange = change
        }, didWrite: acknowledgeQuickRuleConfigWrite, apply: {
            try checkContext()
            guard let client else { return }
            issuedReload = true
            try await client.requestNoResponse(.putConfigs(force: false, path: "", payload: updated))
            try checkContext()
        }, restoreRuntime: {
            guard let client, issuedReload, self.controllerSessionID == session, self.processManager.status == running else { return }
            let payload = previous
            try await Task { @MainActor in
                try await client.requestNoResponse(.putConfigs(force: false, path: "", payload: payload))
            }.value
        })
        if let activeChange {
            rememberAppliedProviderConfig(url: activeChange.url, data: activeChange.updated)
            await refreshAppliedProfileSettings(activeChange.updated)
        }
        return safety
    }
}
