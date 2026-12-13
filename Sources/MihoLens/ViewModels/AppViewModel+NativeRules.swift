import Foundation

struct NativeRuleSaveResult {
    let backupURL: URL?
    let applied: Bool
}

struct NativeRulesPresentationKey: Equatable {
    let documentRevision: UInt64
    let ruleItemsRevision: UInt64
    let isRemoteTarget: Bool
    let isRunning: Bool
    let lastSuccessfulConfigPath: String?
}

struct NativeRulesPresentationCache {
    let key: NativeRulesPresentationKey
    let matchesRuntime: Bool
    var items: [RuleItem]?
}

@MainActor
extension AppViewModel {
    var nativeRuleService: NativeRuleService {
        NativeRuleService(homeDirectory: self.workingDirectoryManager.rootDirectoryURL)
    }

    var displayedRuleItems: [RuleItem] {
        self.updateNativeRulesPresentationCache()
        if let items = self.nativeRulesPresentationCache?.items { return items }
        let items = self.makeDisplayedRuleItems()
        self.nativeRulesPresentationCache?.items = items
        return items
    }

    private func makeDisplayedRuleItems() -> [RuleItem] {
        if self.isRemoteTarget { return self.ruleItems }
        guard let document = self.nativeRuleDocument else { return [] }
        guard self.nativeRulesPresentationCache?.matchesRuntime == true else { return document.entries.map(\.item) }
        return zip(document.entries, self.ruleItems).map { entry, runtime in
            let item = entry.item
            return RuleItem(type: item.type, payload: item.payload, proxy: item.proxy,
                            index: runtime.index, nativeEntry: entry, statistics: runtime.statistics)
        }
    }

    var nativeRulesMatchRuntime: Bool {
        self.updateNativeRulesPresentationCache()
        return self.nativeRulesPresentationCache?.matchesRuntime == true
    }

    private func updateNativeRulesPresentationCache() {
        // Read directly mutable runtime/defaults state on every access. Revisions
        // cover whole-value assignment and Array/Optional writeback mutations.
        let key = NativeRulesPresentationKey(
            documentRevision: self.nativeRuleDocumentRevision,
            ruleItemsRevision: self.proxyStore.ruleItemsRevision,
            isRemoteTarget: self.isRemoteTarget,
            isRunning: self.processManager.isRunning,
            lastSuccessfulConfigPath: self.defaults.string(forKey: self.lastSuccessfulConfigPathKey))
        guard self.nativeRulesPresentationCache?.key != key else { return }
        let matchesRuntime: Bool
        if !key.isRemoteTarget, key.isRunning, let document = self.nativeRuleDocument {
            matchesRuntime = self.isActiveRuleDocument(document) && document.matchesRuntime(self.ruleItems)
        } else {
            matchesRuntime = false
        }
        self.nativeRulesPresentationCache = NativeRulesPresentationCache(key: key, matchesRuntime: matchesRuntime)
    }

    func isSelectedRoutingConfig(_ config: URL) -> Bool {
        self.configService.selectedConfig?.standardizedFileURL.resolvingSymlinksInPath()
            == config.standardizedFileURL.resolvingSymlinksInPath()
    }

    func isActiveRuleDocument(_ document: NativeRuleDocument) -> Bool {
        guard let path = self.defaults.string(forKey: self.lastSuccessfulConfigPathKey) else { return false }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            == document.configURL.resolvingSymlinksInPath().standardizedFileURL
    }

    @discardableResult
    func scheduleNativeSnapshot() -> Task<Void, Never>? {
        nativeSnapshotTask?.cancel()
        guard !isRemoteTarget, let url = configService.selectedConfig else {
            clearNativeSnapshot()
            return nil
        }
        if presentedSnapshotURL != url { clearNativeSnapshot() }
        let cache = nativeSnapshotCache
        let service = nativeRuleService
        let task = Task { [weak self] in
            do {
                let snapshot = try await cache.read(url: url, service: service)
                guard let self, !Task.isCancelled, !self.isRemoteTarget, self.configService.selectedConfig == url else { return }
                self.publishNativeSnapshot(snapshot)
            } catch {
                guard let self, !Task.isCancelled, !self.isRemoteTarget, self.configService.selectedConfig == url else { return }
                self.clearNativeSnapshot(error)
            }
        }
        nativeSnapshotTask = task
        return task
    }

    /// Synchronous edit boundaries require the exact on-disk version before returning to the caller.
    func refreshNativeRuleDocument() {
        nativeSnapshotTask?.cancel()
        guard !isRemoteTarget, let url = configService.selectedConfig else { return clearNativeSnapshot() }
        do {
            let data = try Data(contentsOf: url)
            if nativeRuleDocument?.configURL == url, nativeRuleDocument?.originalData == data,
               nativeProxyProviderDocument?.configURL == url, nativeProxyProviderDocument?.data == data { return }
            publishNativeSnapshot(try NativeConfigSnapshot(url: url, data: data, service: nativeRuleService))
        } catch { clearNativeSnapshot(error) }
    }

    private func clearNativeSnapshot(_ error: Error? = nil) {
        presentedSnapshotID = nil
        presentedSnapshotURL = nil
        nativeRuleDocument = nil
        nativeProxyProviderDocument = nil
        nativeProxyProviderNotice = nil
        nativeSnifferSnapshot = nil
        nativeDNSSnapshot = nil
        nativeRuleDocumentError = error.map(quickRuleErrorText)
        nativeProxyProviderError = error.map(proxyProviderErrorText)
    }

    private func publishNativeSnapshot(_ snapshot: NativeConfigSnapshot) {
        guard presentedSnapshotID != snapshot.id else { return }
        presentedSnapshotID = snapshot.id
        presentedSnapshotURL = snapshot.url
        if let current = nativeProxyProviderDocument, current.configURL != snapshot.url { nativeProxyProviderNotice = nil }
        nativeDNSSnapshot = snapshot.dns
        nativeSnifferSnapshot = snapshot.sniffer
        nativeRuleDocument = try? snapshot.rules.get()
        nativeProxyProviderDocument = try? snapshot.providers.get()
        if case let .failure(error) = snapshot.rules { nativeRuleDocumentError = quickRuleErrorText(error) }
        else { nativeRuleDocumentError = nil }
        if case let .failure(error) = snapshot.providers { nativeProxyProviderError = proxyProviderErrorText(error) }
        else { nativeProxyProviderError = nil }
        nativeHealthcheckCache = NativeHealthcheckCache(documentRevision: nativeRuleDocumentRevision, settings: snapshot.healthchecks)
    }

    func applyNativeDNSIPv6(_ enabled: Bool) async {
        guard self.canBeginNativeWrite,
              self.configService.selectedConfig != nil else { return }
        self.refreshNativeRuleDocument()
        guard let snapshot = self.nativeDNSSnapshot, snapshot.dnsIPv6 != enabled else { return }
        self.lifecycle.writer = .dns
        self.isNativeDNSSaving = true
        self.settingsErrorMessage = nil
        self.settingsSavedMessage = nil
        defer {
            self.isNativeDNSSaving = false
            self.lifecycle.writer = nil
            self.refreshNativeRuleDocument()
        }
        do {
            let edit = try NativeDNSSettingsService().prepareDNSIPv6(enabled, snapshot: snapshot)
            guard edit.hasChanges else { return }
            let activeFile = try await self.commitNativeSettingsEdit(edit)
            self.settingsSavedMessage = self.tr(activeFile ? "ui.settings.dns_ipv6_applied" : "ui.settings.dns_ipv6_saved_file")
            self.scheduleSettingsFeedbackAutoClearIfNeeded(message: self.settingsSavedMessage ?? "")
        } catch {
            self.settingsErrorMessage = self.quickRuleErrorText(error)
        }
    }

    func saveNativeSniffer(_ draft: NativeSnifferSettings, snapshot: NativeSnifferSnapshot) async throws {
        guard canBeginNativeWrite,
              isSelectedRoutingConfig(snapshot.configURL) else { throw QuickRuleError.contextChanged }
        lifecycle.writer = .sniffer
        defer { lifecycle.writer = nil; refreshNativeRuleDocument() }
        let edit = try NativeSnifferSettingsService().prepare(draft, snapshot: snapshot)
        if edit.hasChanges { _ = try await commitNativeSettingsEdit(edit) }
    }

    /// Caller holds the native configuration write lock through validation, write, reload and recovery.
    func commitNativeSettingsEdit(_ edit: NativeRuleEdit) async throws -> Bool {
        let url = edit.configURL
        let running = self.processManager.isRunning
        let activePath = self.appliedProviderConfig?.url ?? self.defaults.string(forKey: self.lastSuccessfulConfigPathKey)
            .map { self.canonicalProviderPath(URL(fileURLWithPath: $0)) }
        let activeFile = running && activePath == self.canonicalProviderPath(url)
        let client: (any MihomoAPITransporting)? = activeFile ? try self.clientOrThrow() : nil
        var updatedPayload = ""
        var previousPayload = ""
        _ = try await self.quickRuleService.commit(
            edit,
            validate: { path in
                try await self.processManager.validateConfig(configPath: path)
                guard !self.isRemoteTarget, self.isSelectedRoutingConfig(url) else {
                    throw QuickRuleError.contextChanged
                }
                if let client {
                    let latest: [String: JSONValue] = try await client.request(.getConfigs)
                    updatedPayload = try self.quickRuleService.reloadPayload(edit.updatedData, runtime: latest)
                    previousPayload = try self.quickRuleService.reloadPayload(edit.originalConfig, runtime: latest)
                }
            },
            didWrite: { self.acknowledgeQuickRuleConfigWrite(url) },
            apply: {
                guard let client else { return }
                try await client.requestNoResponse(.putConfigs(force: false, path: "", payload: updatedPayload))
            },
            restoreRuntime: {
                guard let client else { return }
                try await client.requestNoResponse(.putConfigs(force: false, path: "", payload: previousPayload))
            })
        if activeFile { self.updateAppliedProviderConfig(after: edit) }
        return activeFile
    }

    func openNativeRuleEditor(_ entry: NativeRuleEntry) {
        guard self.canEditQuickRules, let document = self.nativeRuleDocument else { return }
        self.nativeRuleEditorContext = NativeRuleEditorContext(
            document: document, entry: entry,
            isSubscription: self.remoteConfigSubscriptions[document.configURL.lastPathComponent] != nil)
    }

    func saveNativeRule(document: NativeRuleDocument, entry: NativeRuleEntry, raw: String, isCustom: Bool) async throws
        -> NativeRuleSaveResult
    {
        guard self.canEditQuickRules, !self.isCoreSettingSyncing, !self.isTunSyncing,
            self.isSelectedRoutingConfig(document.configURL)
        else { throw QuickRuleError.contextChanged }
        self.lifecycle.writer = .rules
        self.nativeRuleSavingIndex = entry.index
        defer {
            self.lifecycle.writer = nil
            self.nativeRuleSavingIndex = nil
            self.refreshNativeRuleDocument()
        }
        let edit = try self.nativeRuleService.prepare(document: document, entry: entry, raw: raw, isCustom: isCustom)
        let result = try await self.commitRoutingRuleEdit(edit, document: document, changesRouting: raw != entry.raw)
        self.nativeRuleSaveNotice = self.tr(result.applied ? "ui.native_rule.saved" : "ui.native_rule.saved_file")
        return result
    }

    /// Serialised by isQuickRuleSaving. Verify runtime correspondence before applying a file.
    func commitRoutingRuleEdit(_ edit: NativeRuleEdit, document: NativeRuleDocument, changesRouting: Bool = true,
                              settingsFromFile: Set<String> = [], requireProcessLookup: Bool = false)
        async throws -> NativeRuleSaveResult
    {
        self.ensureAPIClient()
        let running = self.processManager.isRunning
        var runtime: [String: JSONValue] = [:]
        var client: (any MihomoAPITransporting)?
        if running, self.isActiveRuleDocument(document) {
            let candidate = try self.clientOrThrow()
            let rules: RulesSummary = try await candidate.request(.rules)
            if document.matchesRuntime(rules.rules) {
                client = candidate
                runtime = try await candidate.request(.getConfigs)
            }
        }
        var updatedPayload = try self.quickRuleService.reloadPayload(
            edit.provider == nil ? edit.updatedData : edit.originalConfig, runtime: runtime, settingsFromFile: settingsFromFile)
        var previousPayload = try self.quickRuleService.reloadPayload(edit.originalConfig, runtime: runtime)
        func checkProcessLookup(_ values: [String: JSONValue]) throws {
            if requireProcessLookup {
                let mode = try ApplicationRuleService.processMode(in: edit.updatedData,
                    runtime: values.filter { !settingsFromFile.contains($0.key) })
                guard mode != "off" else { throw ApplicationRoutingError.processLookupDisabled }
            }
        }
        try checkProcessLookup(client == nil ? [:] : runtime)
        let reloadClient = changesRouting ? client : nil
        let backup = try await self.quickRuleService.commit(
            edit,
            validate: { path in
                try await self.processManager.validateConfig(configPath: path)
                guard !self.isRemoteTarget, self.isSelectedRoutingConfig(document.configURL) else {
                    throw QuickRuleError.contextChanged
                }
                if let reloadClient {
                    let current: RulesSummary = try await reloadClient.request(.rules)
                    guard document.matchesRuntime(current.rules) else { throw QuickRuleError.contextChanged }
                    let latest: [String: JSONValue] = try await reloadClient.request(.getConfigs)
                    try checkProcessLookup(latest)
                    updatedPayload = try self.quickRuleService.reloadPayload(
                        edit.provider == nil ? edit.updatedData : edit.originalConfig, runtime: latest,
                        settingsFromFile: settingsFromFile)
                    previousPayload = try self.quickRuleService.reloadPayload(edit.originalConfig, runtime: latest)
                }
            },
            didWrite: {
                if edit.provider == nil { self.acknowledgeQuickRuleConfigWrite(document.configURL) }
            },
            apply: {
                guard let reloadClient else { return }
                if let provider = edit.provider {
                    try await reloadClient.requestNoResponse(.updateRuleProvider(name: provider.name))
                } else {
                    try await reloadClient.requestNoResponse(
                        .putConfigs(force: false, path: "", payload: updatedPayload))
                }
            },
            restoreRuntime: {
                guard let reloadClient else { return }
                if let provider = edit.provider {
                    try await reloadClient.requestNoResponse(.updateRuleProvider(name: provider.name))
                } else {
                    try await reloadClient.requestNoResponse(
                        .putConfigs(force: false, path: "", payload: previousPayload))
                }
            })
        if client != nil, edit.provider == nil { self.updateAppliedProviderConfig(after: edit) }
        self.lastRuleSaveApplied = client != nil
        if client != nil { await self.refreshProvidersAndRules() }
        return NativeRuleSaveResult(backupURL: backup, applied: client != nil)
    }
}
