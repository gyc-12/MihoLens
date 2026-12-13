import Foundation

@MainActor
extension AppViewModel {
    func startConfigDirectoryMonitoringIfNeeded() {
        guard self.configDirectoryMonitor == nil else { return }
        guard let directoryURL = self.ensureConfigDirectoryAvailable() else { return }

        _ = self.configService.reloadConfigs()
        self.configFileSignatureSnapshot = Self.configFileSignatureSnapshot(for: self.configService.availableConfigs)
        self.configDirectoryMonitor = ConfigDirectoryMonitor(
            directoryURL: directoryURL,
            selectedFileURL: self.configService.selectedConfig)
        { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleConfigDirectoryRefresh()
            }
        }
    }

    func syncConfigSignatureSnapshotToMonitorBaseline() {
        self.configDirectoryMutationGeneration &+= 1
        guard self.configDirectoryMonitor != nil else { return }
        self.configFileSignatureSnapshot = Self.configFileSignatureSnapshot(for: self.configService.availableConfigs)
    }

    func stopConfigDirectoryMonitoring() {
        self.configDirectoryMutationGeneration &+= 1
        self.configDirectoryMonitor?.cancel()
        self.configDirectoryMonitor = nil
        self.configDirectoryDebounceTask?.cancel()
        self.configDirectoryDebounceTask = nil
        self.configFileSignatureSnapshot = [:]
        self.pendingConfigChangeRestart = false
    }

    private func scheduleConfigDirectoryRefresh(delayNanoseconds: UInt64 = 350_000_000) {
        self.configDirectoryDebounceTask?.cancel()
        self.configDirectoryDebounceTask = Task { [weak self] in
            guard await (try? Task.sleep(nanoseconds: delayNanoseconds)) != nil else { return }
            self?.configDirectoryDebounceTask = nil
            await self?.handleConfigDirectoryChangesIfNeeded()
        }
    }

    private func handleConfigDirectoryChangesIfNeeded() async {
        guard self.canChangeMachineTarget else {
            self.scheduleConfigDirectoryRefresh(delayNanoseconds: 500_000_000)
            return
        }
        guard let directoryURL = self.ensureConfigDirectoryAvailable() else { return }

        let mutationGeneration = self.configDirectoryMutationGeneration
        let previousSelectedPath = self.configService.selectedConfig?.path
        let scan = await Task.detached(priority: .utility) {
            let files = ConfigDirectoryManager.scanConfigFiles(in: directoryURL)
            let signatures = Self.configFileSignatureSnapshot(for: files)
            return (files, signatures)
        }.value
        guard !Task.isCancelled else { return }
        guard self.configDirectoryMutationGeneration == mutationGeneration else {
            self.scheduleConfigDirectoryRefresh(delayNanoseconds: 350_000_000)
            return
        }
        guard self.canChangeMachineTarget else {
            self.scheduleConfigDirectoryRefresh(delayNanoseconds: 500_000_000)
            return
        }

        let changedFileNames = self.changedConfigFileNames(
            previous: self.configFileSignatureSnapshot,
            current: scan.1)
        var selectedConfigChanged = false
        if !changedFileNames.isEmpty {
            self.configService.applyScannedConfigs(scan.0)
            self.configFileSignatureSnapshot = scan.1
            let nextSelectedPath = self.syncSelectedConfigStateForMonitoring()
            self.syncConfigDisplayState()

            let involvedSelectedFileNames = Set([
                self.configFileName(fromPath: previousSelectedPath),
                self.configFileName(fromPath: nextSelectedPath),
            ].compactMap(\.self))
            selectedConfigChanged = !involvedSelectedFileNames.isDisjoint(with: changedFileNames)
        }

        guard !self.isRemoteTarget else {
            self.pendingConfigChangeRestart = false
            return
        }
        guard self.pendingConfigChangeRestart || selectedConfigChanged else { return }
        guard self.isRuntimeRunning else {
            self.pendingConfigChangeRestart = false
            return
        }

        if self.isCoreActionProcessing {
            if selectedConfigChanged, !self.isTunSyncing {
                self.pendingConfigChangeRestart = true
            }
            self.scheduleConfigDirectoryRefresh(delayNanoseconds: 500_000_000)
            return
        }

        self.pendingConfigChangeRestart = false
        self.appendLog(level: "info", message: self.tr("log.config.changed_restart"))
        await self.restartCore(trigger: .configSwitch)
    }

    func acknowledgeQuickRuleConfigWrite(_ config: URL) {
        self.configDirectoryMutationGeneration &+= 1
        if FileManager.default.fileExists(atPath: config.path) {
            let signature = Self.configFileSignatureSnapshot(for: [config])
            self.configFileSignatureSnapshot[config.lastPathComponent] = signature[config.lastPathComponent]
        } else {
            self.configFileSignatureSnapshot.removeValue(forKey: config.lastPathComponent)
        }
        self.configDirectoryMonitor?.updateSelectedFile(self.configService.selectedConfig)
    }

    private nonisolated static func configFileSignatureSnapshot(for files: [URL]) -> [String: String] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        var snapshot: [String: String] = [:]

        for fileURL in files {
            let resolved = fileURL.resolvingSymlinksInPath()
            let values = try? resolved.resourceValues(forKeys: keys)
            let modifiedAt = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            let size = values?.fileSize ?? -1
            snapshot[fileURL.lastPathComponent] = "\(modifiedAt)-\(size)"
        }

        return snapshot
    }

    private func changedConfigFileNames(
        previous: [String: String],
        current: [String: String]) -> Set<String>
    {
        let allNames = Set(previous.keys).union(current.keys)
        return Set(allNames.filter { previous[$0] != current[$0] })
    }

    private func configFileName(fromPath path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    @discardableResult
    private func syncSelectedConfigStateForMonitoring() -> String? {
        guard let path = self.syncSelectedConfigSelection(self.configService.selectedConfig) else {
            self.selectedConfigName = "-"
            self.defaults.removeObject(forKey: self.selectedConfigKey)
            return nil
        }
        return path
    }
}
