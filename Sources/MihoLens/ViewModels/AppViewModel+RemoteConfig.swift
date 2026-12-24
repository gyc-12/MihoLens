import AppKit
import Foundation
import UniformTypeIdentifiers

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

@MainActor
extension AppViewModel {
    func importRemoteConfigFile() async {
        guard let configDirectory = ensureConfigDirectoryAvailable() else { return }
        guard let input = promptRemoteConfigImportInput() else { return }

        let urlText = input.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let remoteURL = URL(string: urlText), isSupportedRemoteConfigURL(remoteURL) else {
            let message = tr("log.config.remote.invalid_url", urlText)
            appendLog(level: "error", message: message)
            self.presentRemoteConfigImportResultAlert(success: false, message: message)
            return
        }

        let fallbackName = self.inferredRemoteConfigFileName(from: remoteURL)
        guard let fileName = normalizedConfigFileName(input.fileName, fallback: fallbackName) else {
            let message = tr("log.config.import.invalid_filename", input.fileName)
            appendLog(level: "error", message: message)
            self.presentRemoteConfigImportResultAlert(success: false, message: message)
            return
        }

        let targetURL = configDirectory.appendingPathComponent(fileName, isDirectory: false)
        let existsAlready = FileManager.default.fileExists(atPath: targetURL.path)

        if existsAlready {
            guard self.confirmOverwriteConfig(named: fileName) else {
                appendLog(level: "info", message: tr("log.config.import.cancelled", fileName))
                return
            }
        }

        do {
            _ = try await self.replaceNativeConfig(at: targetURL, fromSubscription: true) {
                try await self.downloadRemoteConfigData(from: remoteURL, userAgent: self.remoteSubscriptionUserAgent())
            }

            let subscription = RemoteConfigSubscription(
                urlString: remoteURL.absoluteString,
                autoUpdateEnabled: input.autoUpdateEnabled,
                autoUpdateIntervalHours: input.autoUpdateIntervalHours,
                lastUpdateCheckAt: Date())
            self.upsertRemoteConfigSubscription(for: fileName, subscription: subscription)
            let message = tr("log.config.import_remote.success", fileName)
            appendLog(level: "info", message: message)

            self.presentRemoteConfigImportResultAlert(success: true, message: message)
        } catch {
            let message = tr("log.config.import_remote.failed", fileName, self.configErrorText(error))
            appendLog(level: "error", message: message)
            self.presentRemoteConfigImportResultAlert(success: false, message: message)
        }
    }

    func updateAllRemoteConfigFiles() async {
        pruneRemoteConfigSubscriptionsIfNeeded()
        let sources = remoteConfigSubscriptions
        guard !sources.isEmpty else {
            appendLog(level: "info", message: tr("log.config.remote.no_sources"))
            return
        }
        var updated = 0
        var failed = 0
        for name in sources.keys.sorted() {
            guard !Task.isCancelled else { return }
            guard sources[name] == remoteConfigSubscriptions[name] else { continue }
            switch await refreshRemoteConfigFile(named: name) {
            case .applied, .saved: updated += 1
            case .unchanged, .copied: break
            case nil: failed += 1
            }
        }
        appendLog(level: "info", message: tr("log.config.remote.update_summary", updated, failed))
    }

    enum ConfigDeletionChoice {
        case cancel, delete, handover(URL)
    }

    func deleteConfigFile(named fileName: String) async {
        guard canBeginNativeWrite else { return }
        do {
            try await self.performConfigDeletion(named: fileName) { replacements in
                self.confirmConfigDeletion(named: fileName, replacements: replacements)
            } offerRecovery: { failure in
                self.runModalAlert(
                    style: .warning,
                    message: self.tr("app.config.delete.handover_failed"),
                    informative: self.tr("app.config.delete.recovery", fileName, failure),
                    buttons: [self.tr("app.config.delete.restart_original"), self.tr("ui.action.cancel")]) == .alertFirstButtonReturn
            }
        } catch {
            let message = tr("log.config.delete.failed", fileName, configErrorText(error))
            appendLog(level: "error", message: message)
            runModalAlert(style: .warning, message: tr("app.config.delete.title", fileName),
                          informative: message, buttons: [tr("ui.action.ok")])
        }
    }

    /// The alert can run a nested event loop. Bind the choice to the original file and session.
    func performConfigDeletion(
        named fileName: String,
        decide: ([URL]) -> ConfigDeletionChoice,
        offerRecovery: (String) -> Bool
    ) async throws {
        guard canBeginNativeWrite, lifecycle.pendingSelection == nil,
              let target = configService.availableConfigs.first(where: { $0.lastPathComponent == fileName }),
              let original = try NativeConfigTransaction.original(at: target) else { throw QuickRuleError.contextChanged }
        let session = controllerSessionID
        let source = remoteConfigSubscriptions[fileName]
        let active = activeConfigURL
        let deletingActive = active == canonicalProviderPath(target)
        let replacements = deletingActive ? configService.availableConfigs.filter {
            guard $0 != target, let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink != true
        } : []
        if deletingActive && replacements.isEmpty {
            throw NSError(domain: "MihoLens.Config", code: 409,
                          userInfo: [NSLocalizedDescriptionKey: tr("log.config.stop_before_delete")])
        }

        let choice = decide(replacements)
        if case .cancel = choice { return }
        func verifyOriginal() throws {
            guard !Task.isCancelled, canBeginNativeWrite, lifecycle.pendingSelection == nil,
                  configService.availableConfigs.contains(target), remoteConfigSubscriptions[fileName] == source,
                  try NativeConfigTransaction.original(at: target) == original else { throw QuickRuleError.contextChanged }
        }
        try verifyOriginal()
        guard isCurrentControllerSession(session), activeConfigURL == active else { throw QuickRuleError.contextChanged }
        switch choice {
        case .cancel: return
        case .delete:
            guard !deletingActive else { throw QuickRuleError.contextChanged }
        case let .handover(next):
            guard deletingActive, isSelectedRoutingConfig(target), replacements.contains(next),
                  configService.availableConfigs.contains(next), try NativeConfigTransaction.original(at: next) != nil
            else { throw QuickRuleError.contextChanged }
            var stoppedFailure: String?
            await restartCore(trigger: .configSwitch, selecting: next) { stoppedFailure = $0 }
            if let stoppedFailure {
                try verifyOriginal()
                let stoppedSession = controllerSessionID
                guard !processManager.isRunning, isSelectedRoutingConfig(target), offerRecovery(stoppedFailure) else { return }
                try verifyOriginal()
                guard isCurrentControllerSession(stoppedSession), !processManager.isRunning, isSelectedRoutingConfig(target)
                else { throw QuickRuleError.contextChanged }
                await startCore()
                return
            }
            // Validation failures are already explained by the launch flow.
            guard activeConfigURL == canonicalProviderPath(next), isSelectedRoutingConfig(next) else { return }
            try verifyOriginal()
        }
        try FileManager.default.removeItem(at: target)
        removeRemoteConfigSubscription(for: fileName)
        refreshConfigStateAfterMutation()
        acknowledgeQuickRuleConfigWrite(target)
        configFileSignatureSnapshot.removeValue(forKey: fileName)
        appendLog(level: "info", message: tr("log.config.delete.success", fileName))
    }

    private func confirmConfigDeletion(named name: String, replacements: [URL]) -> ConfigDeletionChoice {
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 28), pullsDown: false)
        picker.addItems(withTitles: replacements.map(\.lastPathComponent))
        picker.setAccessibilityLabel(tr("app.config.delete.replacement"))
        let running = !replacements.isEmpty
        let message = running ? tr("app.config.delete.handover") : tr("app.config.delete.message")
        let action = running ? tr("app.config.delete.switch_delete") : tr("ui.action.delete")
        let result = runModalAlert(
            style: .warning, message: tr("app.config.delete.title", name), informative: message,
            buttons: [tr("ui.action.cancel"), action])
        { alert in
            if running { alert.accessoryView = picker }
            alert.buttons[1].hasDestructiveAction = true
        }
        guard result == .alertSecondButtonReturn else { return .cancel }
        guard running else { return .delete }
        guard replacements.indices.contains(picker.indexOfSelectedItem) else { return .cancel }
        return .handover(replacements[picker.indexOfSelectedItem])
    }

    func showSelectedConfigInFinder() {
        guard let configDirectory = ensureConfigDirectoryAvailable() else { return }
        if let selected = configService.selectedConfig, FileManager.default.fileExists(atPath: selected.path) {
            NSWorkspace.shared.activateFileViewerSelecting([selected])
            return
        }

        if !NSWorkspace.shared.open(configDirectory) {
            appendLog(level: "error", message: tr("log.config.show_in_finder.failed", configDirectory.path))
        }
    }

    func showCoreDirectoryInFinder() {
        do {
            try workingDirectoryManager.bootstrapDirectories()
            let coreDirectory = try workingDirectoryManager.normalizeAndValidateWithinRoot(
                workingDirectoryManager.coreDirectoryURL,
                mustBeDirectory: true)
            if !NSWorkspace.shared.open(coreDirectory) {
                appendLog(level: "error", message: tr("log.core.show_in_finder.failed", coreDirectory.path))
            }
        } catch {
            appendLog(
                level: "error",
                message: tr("log.core.show_in_finder.failed", workingDirectoryManager.coreDirectoryURL.path))
        }
    }

    func reloadConfigFileList() {
        guard self.ensureConfigDirectoryAvailable() != nil else { return }
        self.refreshConfigStateAfterMutation()
        appendLog(level: "info", message: tr("log.config.loaded_count", configService.availableConfigs.count))
    }

    func refreshRemoteConfigMenuStates() {
        let subscriptions = self.remoteConfigSubscriptions
        guard !subscriptions.isEmpty else {
            self.remoteConfigMenuStates = [:]
            return
        }

        var nextStates: [String: RemoteConfigMenuState] = [:]
        nextStates.reserveCapacity(subscriptions.count)

        for (fileName, sub) in subscriptions {
            let updatedAt = self.remoteConfigUpdatedAt(for: fileName)
            nextStates[fileName] = self.mergedRemoteConfigMenuState(
                for: fileName,
                updatedAt: updatedAt,
                subscription: sub)
        }

        self.remoteConfigMenuStates = nextStates
    }

    func remoteConfigMenuState(for fileName: String) -> RemoteConfigMenuState {
        self.remoteConfigMenuStates[fileName] ?? .idle
    }

    @discardableResult
    func refreshRemoteConfigFile(named fileName: String, automatic: Bool = false) async -> ReplacementResult? {
        guard remoteConfigMenuState(for: fileName).phase != .refreshing,
              let directory = ensureConfigDirectoryAvailable() else { return nil }
        pruneRemoteConfigSubscriptionsIfNeeded()
        guard let source = remoteConfigSubscriptions[fileName] else { return nil }
        setRemoteConfigMenuState(for: fileName, phase: .refreshing)
        var phase = RemoteConfigRefreshPhase.failed
        defer {
            if remoteConfigSubscriptions[fileName] == source {
                remoteConfigSubscriptions[fileName] = source.markChecked()
                persistRemoteConfigSubscriptions()
                setRemoteConfigMenuState(for: fileName, phase: phase, updatedAt: remoteConfigUpdatedAt(for: fileName))
            } else if remoteConfigSubscriptions[fileName] != nil {
                setRemoteConfigMenuState(for: fileName, phase: .idle)
            }
        }
        do {
            guard let remoteURL = URL(string: source.urlString), isSupportedRemoteConfigURL(remoteURL),
                  let target = configService.availableConfigs.first(where: { $0.lastPathComponent == fileName }),
                  target.deletingLastPathComponent() == directory else { throw QuickRuleError.invalidConfig }
            let review: ((ConfigReview) -> LocalImportChoice)? = automatic ? nil : {
                self.confirmConfigReview($0, name: fileName, restoring: false)
            }
            let result = try await replaceNativeConfig(at: target, fromSubscription: true, review: review) {
                try await self.downloadRemoteConfigData(from: remoteURL, userAgent: self.remoteSubscriptionUserAgent())
            }
            phase = .idle
            if case let .copied(copy) = result {
                runModalAlert(style: .informational, message: tr("log.config.saved", copy),
                              informative: tr("ui.review.copy"), buttons: [tr("ui.action.ok")])
            } else if result != .unchanged {
                appendLog(level: "info", message: tr(result == .applied ? "log.config.applied" : "log.config.saved", fileName))
            }
            return result
        } catch is CancellationError {
            phase = .idle
            return .unchanged
        } catch {
            appendLog(level: "error", message: tr("log.config.remote.update_item_failed", fileName, configErrorText(error)))
            return nil
        }
    }

    func ensureConfigDirectoryAvailable() -> URL? {
        if let configDirectory = configService.configDirectory {
            return configDirectory
        }

        do {
            try workingDirectoryManager.bootstrapDirectories()
            configService.setConfigDirectory(workingDirectoryManager.configDirectoryURL)
            self.refreshConfigStateAfterMutation()
            return configService.configDirectory
        } catch {
            appendLog(level: "error", message: tr("log.working_dir_init_failed", error.localizedDescription))
            return nil
        }
    }

    private func refreshConfigStateAfterMutation() {
        _ = configService.reloadConfigs()
        if self.syncSelectedConfigSelection(configService.selectedConfig) == nil {
            selectedConfigName = "-"
            defaults.removeObject(forKey: selectedConfigKey)
        }
        syncConfigDisplayState()
    }

    @discardableResult
    func syncSelectedConfigSelection(_ selected: URL?) -> String? {
        self.configDirectoryMonitor?.updateSelectedFile(selected)
        guard let selected else { return nil }
        selectedConfigName = selected.lastPathComponent
        defaults.set(selected.lastPathComponent, forKey: selectedConfigKey)
        return selected.path
    }

    @discardableResult
    func writeConfigData(_ data: Data, to targetURL: URL) throws -> Bool {
        guard !self.isQuickRuleSaving else { throw QuickRuleError.contextChanged }
        return try configService.writeConfigData(data, to: targetURL)
    }

    func confirmOverwriteConfig(named fileName: String) -> Bool {
        self.runModalAlert(
            style: .warning,
            message: tr("app.config.import.overwrite.title", fileName),
            informative: tr("app.config.import.overwrite.message"),
            buttons: [tr("ui.action.overwrite"), tr("ui.action.cancel")]) == .alertFirstButtonReturn
    }

    private func presentRemoteConfigImportResultAlert(success: Bool, message: String) {
        self.runModalAlert(
            style: success ? .informational : .warning,
            message: success
                ? tr("app.config.remote_import.alert.success.title")
                : tr("app.config.remote_import.alert.failure.title"),
            informative: message,
            buttons: [tr("ui.action.ok")])
    }

    private struct RemoteConfigImportInput {
        let urlString: String
        let fileName: String
        let autoUpdateEnabled: Bool
        let autoUpdateIntervalHours: Int
    }

    private func promptRemoteConfigImportInput() -> RemoteConfigImportInput? {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 142))

        let urlLabel = NSTextField(labelWithString: tr("ui.quick.remote.url_label"))
        urlLabel.font = .systemFont(ofSize: T.FontSize.callout, weight: .medium)
        urlLabel.frame = NSRect(x: 0, y: 124, width: 340, height: 16)

        let urlField = NSTextField(frame: NSRect(x: 0, y: 98, width: 340, height: 24))
        urlField.placeholderString = tr("ui.quick.remote.url_placeholder")

        let fileLabel = NSTextField(labelWithString: tr("ui.quick.remote.filename_label"))
        fileLabel.font = .systemFont(ofSize: T.FontSize.callout, weight: .medium)
        fileLabel.frame = NSRect(x: 0, y: 76, width: 340, height: 16)

        let fileField = NSTextField(frame: NSRect(x: 0, y: 50, width: 340, height: 24))
        fileField.placeholderString = tr("ui.quick.remote.filename_placeholder")

        let separator = NSBox(frame: NSRect(x: 0, y: 38, width: 340, height: 1))
        separator.boxType = .separator

        let autoUpdateCheckbox = NSButton(
            checkboxWithTitle: tr("ui.quick.remote.auto_update_label"),
            target: nil,
            action: nil)
        autoUpdateCheckbox.frame = NSRect(x: 0, y: 8, width: 140, height: 22)
        autoUpdateCheckbox.state = .on

        let intervalUnit = NSTextField(labelWithString: tr("ui.quick.remote.interval_unit"))
        intervalUnit.font = .systemFont(ofSize: T.FontSize.callout, weight: .regular)
        intervalUnit.textColor = .secondaryLabelColor
        intervalUnit.frame = NSRect(x: 306, y: 12, width: 34, height: 16)

        let intervalField = NSTextField(frame: NSRect(x: 252, y: 8, width: 50, height: 22))
        intervalField.stringValue = "\(RemoteConfigSubscription.defaultAutoUpdateIntervalHours)"
        intervalField.alignment = .center

        let eachLabel = NSTextField(labelWithString: tr("ui.quick.remote.interval_each"))
        eachLabel.font = .systemFont(ofSize: T.FontSize.callout, weight: .regular)
        eachLabel.textColor = .secondaryLabelColor
        eachLabel.frame = NSRect(x: 220, y: 12, width: 28, height: 16)

        container.addSubview(urlLabel)
        container.addSubview(urlField)
        container.addSubview(fileLabel)
        container.addSubview(fileField)
        container.addSubview(separator)
        container.addSubview(autoUpdateCheckbox)
        container.addSubview(eachLabel)
        container.addSubview(intervalField)
        container.addSubview(intervalUnit)

        let response = self.runModalAlert(
            style: .informational,
            message: tr("ui.quick.import_remote_config"),
            informative: tr("app.config.remote_import.prompt"),
            buttons: [tr("ui.action.import"), tr("ui.action.cancel")]) { $0.accessoryView = container }
        guard response == .alertFirstButtonReturn else { return nil }

        let autoUpdate = autoUpdateCheckbox.state == .on
        let intervalHours = max(
            RemoteConfigSubscription.minimumAutoUpdateIntervalHours,
            Int(intervalField.stringValue) ?? RemoteConfigSubscription.defaultAutoUpdateIntervalHours)

        return RemoteConfigImportInput(
            urlString: urlField.stringValue,
            fileName: fileField.stringValue,
            autoUpdateEnabled: autoUpdate,
            autoUpdateIntervalHours: intervalHours)
    }

    func normalizedConfigFileName(_ fileName: String, fallback: String? = nil) -> String? {
        configService.normalizedConfigFileName(fileName, fallback: fallback)
    }

    private func inferredRemoteConfigFileName(from remoteURL: URL) -> String {
        configService.inferredRemoteConfigFileName(from: remoteURL)
    }

    func isSupportedRemoteConfigURL(_ url: URL) -> Bool {
        configService.isSupportedRemoteConfigURL(url)
    }

    private func downloadRemoteConfigData(from remoteURL: URL, userAgent: String? = nil) async throws -> Data {
        try await configService.downloadRemoteConfigData(from: remoteURL, userAgent: userAgent)
    }

    private static let defaultMihomoVersionForUserAgent = "v1.19.27"

    private func remoteSubscriptionUserAgent() async -> String {
        let version = await resolvedMihomoVersionForSubscriptionUserAgent()
        return "clash.meta/\(version)"
    }

    private func resolvedMihomoVersionForSubscriptionUserAgent() async -> String {
        if let current = normalizedMihomoVersionForUserAgent(self.version) {
            return current
        }

        let session = self.controllerSessionID
        guard self.processManager.isRunning, !self.isRemoteTarget, let client = try? clientOrThrow() else {
            return Self.defaultMihomoVersionForUserAgent
        }

        guard let fetched: VersionInfo = try? await client.request(.version) else {
            return Self.defaultMihomoVersionForUserAgent
        }

        let normalized = self.normalizedMihomoVersionForUserAgent(fetched.version) ?? Self
            .defaultMihomoVersionForUserAgent
        if self.isCurrentControllerSession(session), normalized != Self.defaultMihomoVersionForUserAgent {
            self.version = normalized
        }
        return normalized
    }

    private func normalizedMihomoVersionForUserAgent(_ rawVersion: String) -> String? {
        let trimmed = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "-" else { return nil }
        return trimmed
    }

    private func upsertRemoteConfigSubscription(for fileName: String, subscription: RemoteConfigSubscription) {
        remoteConfigSubscriptions[fileName] = subscription
        persistRemoteConfigSubscriptions()
        self.restartRemoteConfigBackgroundTasksIfNeeded()
        self.refreshConfigStateAfterMutation()
    }

    func removeRemoteConfigSubscription(for fileName: String) {
        guard remoteConfigSubscriptions[fileName] != nil else { return }
        remoteConfigSubscriptions.removeValue(forKey: fileName)
        persistRemoteConfigSubscriptions()
        self.restartRemoteConfigBackgroundTasksIfNeeded()
        self.refreshConfigStateAfterMutation()
    }

    private func remoteConfigUpdatedAt(for fileName: String) -> Date? {
        guard let configURL = self.configService.availableConfigs.first(where: { $0.lastPathComponent == fileName })
        else {
            return nil
        }
        return try? configURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func mergedRemoteConfigMenuState(
        for fileName: String,
        updatedAt: Date?,
        subscription: RemoteConfigSubscription) -> RemoteConfigMenuState
    {
        let current = self.remoteConfigMenuStates[fileName] ?? .idle
        let phase: RemoteConfigRefreshPhase = switch current.phase {
        case .refreshing:
            .refreshing
        case .failed:
            current.updatedAt == updatedAt ? .failed : .idle
        case .idle:
            .idle
        }
        return RemoteConfigMenuState(
            updatedAt: updatedAt,
            phase: phase,
            autoUpdateEnabled: subscription.autoUpdateEnabled,
            nextUpdateAt: subscription.nextUpdateAt())
    }

    private func setRemoteConfigMenuState(
        for fileName: String,
        phase: RemoteConfigRefreshPhase,
        updatedAt: Date? = nil)
    {
        let existing = self.remoteConfigMenuStates[fileName]
        let sub = self.remoteConfigSubscriptions[fileName]
        let resolvedUpdatedAt = updatedAt ?? existing?.updatedAt
        self.remoteConfigMenuStates[fileName] = RemoteConfigMenuState(
            updatedAt: resolvedUpdatedAt,
            phase: phase,
            autoUpdateEnabled: sub?.autoUpdateEnabled ?? false,
            nextUpdateAt: sub?.nextUpdateAt())
    }

    func startRemoteConfigAutoUpdateTaskIfNeeded() {
        guard remoteConfigAutoUpdateTask == nil || remoteConfigAutoUpdateTask?.isCancelled == true else { return }
        let hasAutoUpdate = remoteConfigSubscriptions.values.contains { $0.autoUpdateEnabled }
        guard hasAutoUpdate else { return }
        remoteConfigAutoUpdateTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.performDueRemoteConfigAutoUpdatesIfNeeded()
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    break
                }
            }
        }
    }

    func stopRemoteConfigAutoUpdateTask() {
        remoteConfigAutoUpdateTask?.cancel()
        remoteConfigAutoUpdateTask = nil
    }

    func restartRemoteConfigAutoUpdateTaskIfNeeded() {
        self.stopRemoteConfigAutoUpdateTask()
        self.startRemoteConfigAutoUpdateTaskIfNeeded()
    }

    func restartRemoteConfigBackgroundTasksIfNeeded() {
        self.restartRemoteConfigAutoUpdateTaskIfNeeded()
        self.stopRemoteConfigMenuRefreshTimer()
        self.startRemoteConfigMenuRefreshTimerIfNeeded()
    }

    func performDueRemoteConfigAutoUpdatesIfNeeded() async {
        guard canChangeMachineTarget else { return }
        let due = remoteConfigSubscriptions
            .compactMap { $0.value.isDue() ? $0.key : nil }
            .sorted()
        guard !due.isEmpty else { return }
        for fileName in due {
            guard !Task.isCancelled else { break }
            if isRemoteTarget, activeConfigURL?.lastPathComponent == fileName { continue }
            await self.refreshRemoteConfigFile(named: fileName, automatic: true)
        }
    }

    func startRemoteConfigMenuRefreshTimerIfNeeded() {
        guard remoteConfigMenuRefreshTask == nil || remoteConfigMenuRefreshTask?.isCancelled == true else { return }
        guard !remoteConfigSubscriptions.isEmpty else { return }
        remoteConfigMenuRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    break
                }
                self?.refreshRemoteConfigMenuStates()
            }
        }
    }

    func stopRemoteConfigMenuRefreshTimer() {
        remoteConfigMenuRefreshTask?.cancel()
        remoteConfigMenuRefreshTask = nil
    }
}
