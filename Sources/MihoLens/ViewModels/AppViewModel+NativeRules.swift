import AppKit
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
        nativeRuleSaveNotice = nil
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
        if presentedSnapshotURL != snapshot.url { nativeRuleSaveNotice = nil }
        presentedSnapshotID = snapshot.id
        presentedSnapshotURL = snapshot.url
        if let current = nativeProxyProviderDocument, current.configURL != snapshot.url { nativeProxyProviderNotice = nil }
        if !isRemoteTarget, !processManager.isRunning {
            applyEditableSettingsSnapshotToUI(snapshot.settings)
            tunStack = snapshot.tunStack
        }
        nativeDNSSnapshot = snapshot.dns
        nativeSnifferSnapshot = snapshot.sniffer
        nativeRuleDocument = try? snapshot.rules.get()
        nativeProxyProviderDocument = try? snapshot.providers.get()
        self.restoreGroupVisibilityIfNeeded()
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
        let process = processManager.status
        let session = controllerSessionID
        func checkContext() throws {
            guard isCurrentControllerSession(session), !isRemoteTarget, processManager.status == process,
                  isSelectedRoutingConfig(url), !running || (activeFile && appliedProviderConfig?.status == process
                    && appliedProviderConfig?.data == edit.originalConfig) else { throw QuickRuleError.contextChanged }
        }
        try checkContext()
        let client: (any MihomoAPITransporting)? = activeFile ? try self.clientOrThrow() : nil
        var updatedPayload = ""
        var previousPayload = ""
        _ = try await self.quickRuleService.commit(
            edit,
            validate: { path in
                try await self.processManager.validateConfig(configPath: path)
                try checkContext()
                if let client {
                    let latest: [String: JSONValue] = try await client.request(.getConfigs)
                    updatedPayload = try self.quickRuleService.reloadPayload(
                        edit.updatedData, runtime: latest, settingsFromFile: self.lifecycle.writer == .sniffer ? ["sniffing"] : [])
                    previousPayload = try self.quickRuleService.reloadPayload(edit.originalConfig, runtime: latest)
                    try checkContext()
                }
            },
            didWrite: { self.acknowledgeQuickRuleConfigWrite(url) },
            apply: {
                guard let client else { return }
                try checkContext()
                try await client.requestNoResponse(.putConfigs(force: false, path: "", payload: updatedPayload))
                try checkContext()
            },
            restoreRuntime: {
                guard let client, self.controllerSessionID == session, self.processManager.status == process else { return }
                try await client.requestNoResponse(.putConfigs(force: false, path: "", payload: previousPayload))
            })
        if activeFile { self.updateAppliedProviderConfig(after: edit) }
        return activeFile
    }

    func openNativeRuleEditor(_ entry: NativeRuleEntry, revision: UInt64? = nil) {
        guard canEditQuickRules, let document = nativeRuleDocument, isSelectedRoutingConfig(document.configURL),
              revision == nil || revision == nativeRuleDocumentRevision,
              document.entries.indices.contains(entry.index), document.entries[entry.index] == entry else { return }
        nativeRuleEditorContext = NativeRuleEditorContext(
            document: document, entry: entry, isSubscription: remoteConfigSubscriptions[document.configURL.lastPathComponent] != nil,
            session: controllerSessionID, revision: nativeRuleDocumentRevision)
    }

    func openNativeRuleInsertion(before entry: NativeRuleEntry? = nil, copy: Bool = false, revision: UInt64? = nil) {
        guard canEditQuickRules, let document = nativeRuleDocument, isSelectedRoutingConfig(document.configURL),
              revision == nil || revision == nativeRuleDocumentRevision else { return }
        if let entry {
            guard document.entries.indices.contains(entry.index), document.entries[entry.index] == entry else { return }
        }
        nativeRuleEditorContext = .insertion(
            document: document, at: entry?.index ?? 0, raw: copy ? entry?.raw ?? "" : "DOMAIN,,DIRECT",
            isSubscription: remoteConfigSubscriptions[document.configURL.lastPathComponent] != nil,
            session: controllerSessionID, revision: nativeRuleDocumentRevision)
    }

    func saveNativeRule(document: NativeRuleDocument, entry: NativeRuleEntry, raw: String, isCustom: Bool,
                        insertionIndex: Int? = nil, session: UUID? = nil, revision: UInt64? = nil) async throws
        -> NativeRuleSaveResult
    {
        guard canEditQuickRules, !isCoreSettingSyncing, !isTunSyncing, isSelectedRoutingConfig(document.configURL),
              session == nil || session == controllerSessionID, revision == nil || revision == nativeRuleDocumentRevision,
              let current = nativeRuleDocument, current.configURL == document.configURL,
              current.originalData == document.originalData, entry.sourcePath == canonicalProviderPath(document.configURL).path
        else { throw QuickRuleError.contextChanged }
        let originalSession = controllerSessionID
        let originalRevision = nativeRuleDocumentRevision
        lifecycle.writer = .rules
        nativeRuleSavingIndex = insertionIndex == nil ? entry.index : nil
        nativeRuleSaveNotice = nil
        defer {
            lifecycle.writer = nil
            nativeRuleSavingIndex = nil
            refreshNativeRuleDocument()
        }
        let service = nativeRuleService
        let edit = try await Task.detached(priority: .userInitiated) {
            if let insertionIndex {
                return try service.prepareInsertion(document: document, index: insertionIndex, raw: raw, isCustom: isCustom)
            }
            return try service.prepare(document: document, entry: entry, raw: raw, isCustom: isCustom, allowExpansion: false)
        }.value
        guard isCurrentControllerSession(originalSession), originalRevision == nativeRuleDocumentRevision,
              entry.sourcePath == edit.targetURL.standardizedFileURL.path, isSelectedRoutingConfig(document.configURL)
        else { throw QuickRuleError.contextChanged }
        let result = try await commitRoutingRuleEdit(edit, document: document,
                                                     changesRouting: insertionIndex != nil || raw != entry.raw)
        if insertionIndex != nil { ruleNavigationIDs.removeAll() }
        nativeRuleSaveNotice = tr(result.applied ? "ui.native_rule.saved" : "ui.native_rule.saved_file")
        return result
    }

    func requestNativeRuleDeletion(_ entry: NativeRuleEntry, revision: UInt64) {
        Task { @MainActor in
            do {
                _ = try await deleteNativeRule(entry, revision: revision) { document, selected in
                    let name = document.configURL.lastPathComponent
                    var message = tr("ui.native_rule.delete_details", name, selected.index + 1)
                    if remoteConfigSubscriptions[name] != nil {
                        message += "\n" + tr("ui.native_rule.delete_subscription")
                    }
                    return runModalAlert(
                        style: .warning, message: tr("ui.native_rule.delete_confirm"), informative: message,
                        buttons: [tr("ui.action.cancel"), tr("ui.action.delete")])
                    { alert in
                        alert.buttons[1].hasDestructiveAction = true
                        alert.setScrollableDetails(selected.raw, width: 380, height: 64, maxCharacters: .max)
                    } == .alertSecondButtonReturn
                }
            } catch {
                let message: String
                switch error {
                case QuickRuleError.contextChanged: message = tr("ui.native_rule.delete_stale")
                case NativeRuleListEditor.Failure.unsafeLayout: message = tr("ui.native_rule.delete_unsafe")
                default: message = quickRuleErrorText(error)
                }
                runModalAlert(style: .warning, message: tr("ui.native_rule.delete_failed"),
                              informative: message, buttons: [tr("ui.action.ok")])
            }
        }
    }

    func deleteNativeRule(_ entry: NativeRuleEntry, revision: UInt64,
                          confirm: (NativeRuleDocument, NativeRuleEntry) -> Bool) async throws -> NativeRuleSaveResult? {
        guard canEditQuickRules, revision == nativeRuleDocumentRevision,
              let document = nativeRuleDocument, isSelectedRoutingConfig(document.configURL),
              document.entries.indices.contains(entry.index), document.entries[entry.index] == entry
        else { throw QuickRuleError.contextChanged }
        let session = controllerSessionID
        guard confirm(document, entry) else { return nil }
        // A modal confirmation runs a nested event loop. Never reinterpret its index on a new snapshot.
        guard canEditQuickRules, isCurrentControllerSession(session), revision == nativeRuleDocumentRevision,
              isSelectedRoutingConfig(document.configURL) else { throw QuickRuleError.contextChanged }
        lifecycle.writer = .rules
        nativeRuleSavingIndex = entry.index
        nativeRuleSaveNotice = nil
        defer {
            lifecycle.writer = nil
            nativeRuleSavingIndex = nil
            refreshNativeRuleDocument()
        }
        let service = nativeRuleService
        let edit = try await Task.detached(priority: .userInitiated) {
            try service.prepareDeletion(document: document, entry: entry)
        }.value
        guard isCurrentControllerSession(session), !isRemoteTarget, revision == nativeRuleDocumentRevision,
              isSelectedRoutingConfig(document.configURL), entry.sourcePath == edit.targetURL.standardizedFileURL.path
        else { throw QuickRuleError.contextChanged }
        let result = try await commitRoutingRuleEdit(edit, document: document)
        // Connection navigation stores source offsets; deleting an entry shifts the following offsets.
        ruleNavigationIDs.removeAll()
        nativeRuleSaveNotice = tr(result.applied ? "ui.native_rule.deleted" : "ui.native_rule.deleted_file")
        return result
    }

    /// Serialised by isQuickRuleSaving. Verify runtime correspondence before applying a file.
    func commitRoutingRuleEdit(_ edit: NativeRuleEdit, document: NativeRuleDocument, changesRouting: Bool = true,
                              settingsFromFile: Set<String> = [], requireProcessLookup: Bool = false)
        async throws -> NativeRuleSaveResult
    {
        self.ensureAPIClient()
        let running = self.processManager.isRunning
        let process = self.processManager.status
        let session = self.controllerSessionID
        let source = self.canonicalProviderPath(document.configURL)
        let active = self.activeConfigURL
        func checkContext() throws {
            guard self.isCurrentControllerSession(session), !self.isRemoteTarget,
                  self.processManager.status == process, self.activeConfigURL == active,
                  self.isSelectedRoutingConfig(document.configURL),
                  source == self.canonicalProviderPath(document.configURL),
                  edit.provider != nil || source == edit.targetURL.standardizedFileURL,
                  self.canonicalProviderPath(edit.targetURL) == edit.targetURL.standardizedFileURL
            else { throw QuickRuleError.contextChanged }
        }
        try checkContext()
        var runtime: [String: JSONValue] = [:]
        var client: (any MihomoAPITransporting)?
        // Matching rules alone are insufficient if the active file contains other unapplied changes.
        let baseline = self.appliedProviderConfig
        let matchesAppliedFile = baseline?.status != process || baseline?.data == edit.originalConfig
        if running, active == source, matchesAppliedFile, self.isActiveRuleDocument(document) {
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
                try checkContext()
                if let reloadClient {
                    let current: RulesSummary = try await reloadClient.request(.rules)
                    guard document.matchesRuntime(current.rules) else { throw QuickRuleError.contextChanged }
                    let latest: [String: JSONValue] = try await reloadClient.request(.getConfigs)
                    try checkProcessLookup(latest)
                    updatedPayload = try self.quickRuleService.reloadPayload(
                        edit.provider == nil ? edit.updatedData : edit.originalConfig, runtime: latest,
                        settingsFromFile: settingsFromFile)
                    previousPayload = try self.quickRuleService.reloadPayload(edit.originalConfig, runtime: latest)
                    try checkContext()
                }
                if let provider = edit.provider {
                    let library = self.ruleLibraryService
                    let remainsExclusive = await Task.detached(priority: .userInitiated) {
                        library.exclusivelyOwned(provider.url, by: provider.name,
                                                 config: edit.configURL, original: edit.originalConfig)
                    }.value
                    guard remainsExclusive else { throw QuickRuleError.contextChanged }
                    try checkContext()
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
                try checkContext()
            },
            restoreRuntime: {
                guard let reloadClient, self.controllerSessionID == session, self.processManager.status == process else { return }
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
