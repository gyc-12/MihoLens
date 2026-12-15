import Foundation

@MainActor
extension AppViewModel {
    func ensureLogFileExists() {
        self.flushPendingMihomoLogsIfNeeded()
        miholensLogStore?.ensureLogFileExists()
        mihomoLogStore?.ensureLogFileExists()
    }

    /// A controller change ends the presentation, not the on-disk log history.
    func resetLogsForTargetChange() {
        flushPendingMihomoLogsIfNeeded()
        errorLogs.removeAll(keepingCapacity: false)
    }

    func clearAllLogs() {
        mihomoLogFlushTask?.cancel()
        mihomoLogFlushTask = nil
        pendingMihomoLogs.removeAll(keepingCapacity: true)
        errorLogs.removeAll(keepingCapacity: false)
        miholensLogStore?.clear()
        mihomoLogStore?.clear()
    }

    func appendLog(level: String, message: String) {
        self.appendLog(source: .miholens, level: level, message: message)
    }

    nonisolated static func processLogLevel(_ line: String) -> String {
        if line.hasPrefix("[mihomo error]") || line.hasPrefix("[mihomo config test] timeout") { return "error" }
        if line.hasPrefix("[mihomo log] dropped") { return "warning" }
        // Inspect only the structured prefix. Text in a URL or the message itself is not a level.
        let prefix = line.prefix(128).split(separator: " ", maxSplits: 2)
        let tag = prefix.first?.hasPrefix("time=") == true ? prefix.dropFirst().first : prefix.first
        switch tag {
        case "level=error", "level=fatal", "level=panic": return "error"
        case "level=warning", "level=warn": return "warning"
        case "level=debug": return "debug"
        default: return "info"
        }
    }

    func appendMihomoLog(level: String, message: String) {
        self.appendLog(source: .mihomo, level: level, message: message)
    }

    func appendLog(source: AppLogSource, level: String, message: String) {
        guard !message.isEmpty else { return }

        let entry = AppErrorLogEntry(source: source, level: level, message: message)
        if source == .mihomo {
            self.enqueueBufferedMihomoLog(entry)
            return
        }

        self.appendLogEntries([entry])
        self.persistLogEntriesToFile([entry])
    }

    func flushPendingMihomoLogsIfNeeded() {
        mihomoLogFlushTask?.cancel()
        mihomoLogFlushTask = nil

        guard !pendingMihomoLogs.isEmpty else { return }
        let entries = pendingMihomoLogs
        pendingMihomoLogs.removeAll(keepingCapacity: true)
        pendingMihomoLogs.reserveCapacity(maxBufferedMihomoLogEntries)
        self.appendLogEntries(entries)
        self.persistLogEntriesToFile(entries)
    }

    func trimInMemoryLogsForCurrentVisibility() {
        self.flushPendingMihomoLogsIfNeeded()
        let maxEntries = isPanelPresented ? maxInMemoryLogEntries : hiddenPanelMaxInMemoryLogEntries
        guard errorLogs.count > maxEntries else { return }
        errorLogs.removeLast(errorLogs.count - maxEntries)
    }

    func tr(_ key: String) -> String {
        L10n.t(key, language: uiLanguage)
    }

    func tr(_ key: String, _ args: CVarArg...) -> String {
        L10n.t(key, language: uiLanguage, args: args)
    }

    private func enqueueBufferedMihomoLog(_ entry: AppErrorLogEntry) {
        pendingMihomoLogs.append(entry)

        if pendingMihomoLogs.count >= maxBufferedMihomoLogEntries {
            self.flushPendingMihomoLogsIfNeeded()
            return
        }

        guard mihomoLogFlushTask == nil else { return }
        mihomoLogFlushTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: self?.mihomoLogFlushIntervalNanoseconds ?? 150_000_000)
            } catch {
                return
            }

            self?.flushPendingMihomoLogsIfNeeded()
        }
    }

    private func appendLogEntries(_ entries: [AppErrorLogEntry]) {
        guard !entries.isEmpty else { return }

        let maxEntries = isPanelPresented ? maxInMemoryLogEntries : hiddenPanelMaxInMemoryLogEntries
        let combined = entries.reversed() + errorLogs
        errorLogs = Array(combined.prefix(maxEntries))
    }

    private func persistLogEntriesToFile(_ entries: [AppErrorLogEntry]) {
        guard !entries.isEmpty else { return }

        let miholensEntries = entries.filter { $0.source == .miholens }
        if !miholensEntries.isEmpty {
            miholensLogStore?.append(entries: miholensEntries)
        }

        let mihomoEntries = entries.filter { $0.source == .mihomo }
        if !mihomoEntries.isEmpty {
            mihomoLogStore?.append(entries: mihomoEntries)
        }
    }
}
