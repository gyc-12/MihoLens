import AppKit
import CryptoKit
import Foundation
import UniformTypeIdentifiers

@MainActor
extension AppViewModel {
    func seedBundledConfigIfNeeded() {
        let fileManager = FileManager.default
        let targetURL = workingDirectoryManager.configDirectoryURL
            .appendingPathComponent("MihoLens.yaml", isDirectory: false)

        do {
            // Never replace edited profiles, subscriptions, symlinks or an active core's file.
            let existing = fileManager.fileExists(atPath: targetURL.path)
            if existing {
                guard !processManager.isRunning,
                      (try? targetURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 10760,
                      loadPersistedRemoteConfigSubscriptions()[targetURL.lastPathComponent] == nil
                else { return }
            }
            guard let bundledConfigURL = bundledDefaultConfigURL(fileManager: fileManager) else { return }
            let data = try Data(contentsOf: bundledConfigURL)
            try ConfigImportService.validateClashConfigData(data)
            if existing {
                guard let previous = try? NativeConfigTransaction.original(at: targetURL),
                      Self.isLegacyBundledTemplate(previous) else { return }
                try NativeConfigTransaction.installTemplate(data, at: targetURL, replacing: previous)
            } else {
                try NativeConfigTransaction.installTemplate(data, at: targetURL, replacing: nil)
            }
        } catch {
            appendLog(
                level: "error",
                message: tr("log.config.import_local.failed", "MihoLens.yaml", error.localizedDescription))
        }
    }

    static func isLegacyBundledTemplate(_ data: Data) -> Bool {
        // Byte-for-byte stock 0.1.0 template. Its GeoSite and empty provider require a network on first use.
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            == "2976a39d4c04e2f7642f43d6c5bd3ca1f80b0eec685a2bae2ea56dad87940f7e"
    }

    private func bundledDefaultConfigURL(fileManager: FileManager = .default) -> URL? {
        AppResourceBundleLocator.bundledConfigTemplateURL(fileManager: fileManager)
    }

    func selectConfigFile(named fileName: String) async {
        guard !isRemoteTarget, !isQuickRuleSaving else { return }
        guard let candidate = configService.availableConfigs.first(where: { $0.lastPathComponent == fileName }) else {
            appendLog(level: "error", message: tr("log.config.not_found", fileName))
            return
        }
        lifecycle.pendingSelection = candidate
        if coreActionState == .idle { await applyPendingSelection() }
    }

    func applyPendingSelection() async {
        guard coreActionState == .idle, let candidate = lifecycle.pendingSelection else { return }
        lifecycle.pendingSelection = nil
        guard canChangeMachineTarget, !isRemoteTarget, configService.availableConfigs.contains(candidate),
              FileManager.default.fileExists(atPath: candidate.path),
              candidate.resolvingSymlinksInPath().deletingLastPathComponent() == configService.configDirectory?.resolvingSymlinksInPath()
        else {
            appendLog(level: "error", message: tr("log.config.context_changed"))
            return
        }
        if processManager.isRunning, activeConfigURL != canonicalProviderPath(candidate) {
            await restartCore(trigger: .configSwitch, selecting: candidate)
        } else {
            commitSelection(candidate)
        }
    }

    func commitSelection(_ url: URL) {
        configService.selectConfig(url)
        _ = syncSelectedConfigSelection(configService.selectedConfig)
        syncConfigDisplayState()
        appendLog(level: "info", message: tr("log.config.selected", selectedConfigName))
    }

    func importLocalConfigFile() async {
        guard let configDirectory = ensureConfigDirectoryAvailable() else { return }

        self.prepareModalWindowPresentation()
        let panel = NSOpenPanel()
        self.configureModalWindow(panel)
        panel.title = tr("ui.quick.import_local_config")
        panel.directoryURL = configDirectory
        var allowedTypes: [UTType] = []
        if let yamlType = UTType(filenameExtension: "yaml") {
            allowedTypes.append(yamlType)
        }
        if let ymlType = UTType(filenameExtension: "yml"), !allowedTypes.contains(ymlType) {
            allowedTypes.append(ymlType)
        }
        if !allowedTypes.isEmpty {
            panel.allowedContentTypes = allowedTypes
        }
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }
        guard let fileName = normalizedConfigFileName(sourceURL.lastPathComponent) else {
            appendLog(level: "error", message: tr("log.config.import.invalid_filename", sourceURL.lastPathComponent))
            return
        }

        let session = controllerSessionID
        do {
            let data = try await Task.detached(priority: .utility) { try Data(contentsOf: sourceURL) }.value
            guard isCurrentControllerSession(session), configService.configDirectory == configDirectory else {
                throw QuickRuleError.contextChanged
            }
            guard let imported = try await importLocalConfig(data, named: fileName, resolve: confirmLocalImport) else {
                appendLog(level: "info", message: tr("log.config.import.cancelled", fileName))
                return
            }
            let message: String = switch imported.result {
            case .unchanged: tr("app.config.import.unchanged", imported.name)
            case let .copied(copy): tr("log.config.saved", copy)
            case .applied: tr("log.config.applied", imported.name)
            case .saved: tr("log.config.saved", imported.name)
            }
            appendLog(level: "info", message: message)
            runModalAlert(style: .informational, message: tr("ui.quick.import_local_config"),
                          informative: message, buttons: [tr("ui.action.ok")])
        } catch {
            let message = tr("log.config.import_local.failed", fileName, self.configErrorText(error))
            appendLog(level: "error", message: message)
            runModalAlert(style: .warning, message: tr("ui.quick.import_local_config"),
                          informative: message, buttons: [tr("ui.action.ok")])
        }
    }

    enum LocalImportChoice { case saveCopy, replace, cancel }

    func importLocalConfig(
        _ data: Data, named fileName: String,
        resolve: (_ name: String, _ copyName: String, _ isSubscription: Bool) -> LocalImportChoice
    ) async throws -> (name: String, result: ReplacementResult)? {
        guard canBeginNativeWrite, let directory = configService.configDirectory,
              normalizedConfigFileName(fileName) == fileName else { throw QuickRuleError.contextChanged }
        let proposed = directory.appendingPathComponent(fileName)
        let original = try NativeConfigTransaction.original(at: proposed)
        // Respect the spelling on disk on case-insensitive volumes: subscriptions use exact filenames.
        let name = original == nil ? fileName : try proposed.resourceValues(forKeys: [.nameKey]).name ?? fileName
        if original == data { return (name, .unchanged) }

        let subscription = remoteConfigSubscriptions[name]
        let session = controllerSessionID
        let selected = configService.selectedConfig
        let active = activeConfigURL
        var destination = name
        if original != nil || subscription != nil {
            let copyName = try self.availableCopyName(for: proposed)
            switch resolve(name, copyName, subscription != nil) {
            case .cancel: return nil
            case .saveCopy: destination = copyName
            case .replace: break
            }
        }
        let replacing = destination == name
        let expected = replacing ? original : nil
        let target = directory.appendingPathComponent(destination)
        guard isCurrentControllerSession(session), canBeginNativeWrite, configService.configDirectory == directory,
              configService.selectedConfig == selected, activeConfigURL == active,
              remoteConfigSubscriptions[destination] == (replacing ? subscription : nil)
        else { throw QuickRuleError.contextChanged }
        let result = try await replaceNativeConfig(at: target) {
            // Never turn an agreed copy into an overwrite, even if a file appeared during confirmation.
            guard try NativeConfigTransaction.original(at: target) == expected else { throw QuickRuleError.contextChanged }
            return data
        }
        if replacing, result != .unchanged, let subscription, remoteConfigSubscriptions[name] == subscription {
            removeRemoteConfigSubscription(for: name)
        }
        return (destination, result)
    }

    func availableCopyName(for url: URL) throws -> String {
        let directory = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        for number in 2...10000 {
            let suffix = "-\(number).\(url.pathExtension)"
            var base = stem
            while base.utf8.count + suffix.utf8.count > 255 { base.removeLast() }
            let name = base + suffix
            if remoteConfigSubscriptions[name] == nil,
               !FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
                return name
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private func confirmLocalImport(name: String, copyName: String, isSubscription: Bool) -> LocalImportChoice {
        let explanation = isSubscription ? tr("app.config.import.subscribed", copyName) : tr("app.config.import.copy_hint", copyName)
        let replaceTitle = isSubscription ? tr("app.config.import.replace_subscription") : tr("ui.action.overwrite")
        let response = runModalAlert(
            style: .warning, message: tr("app.config.import.overwrite.title", name), informative: explanation,
            buttons: [tr("app.config.import.save_copy"), tr("ui.action.cancel"), replaceTitle])
        { alert in
            alert.buttons[1].keyEquivalent = "\u{1b}"
            alert.buttons[2].hasDestructiveAction = true
        }
        switch response {
        case .alertFirstButtonReturn: return .saveCopy
        case .alertThirdButtonReturn: return .replace
        default: return .cancel
        }
    }
}
