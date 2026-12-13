import Foundation
import SwiftUI

@MainActor
final class LogsViewModel: ObservableObject {
    @Published var selectedSources: Set<AppLogSource> = []
    @Published var selectedLevels: Set<LogLevelFilter> = []
    @Published var searchText: String = ""
    @Published private(set) var isPaused: Bool = false
    static let displayLimit = 120
    @Published private(set) var matchingLogs: [AppErrorLogEntry] = []
    var visibleLogs: [AppErrorLogEntry] { Array(matchingLogs.prefix(Self.displayLimit)) }

    // Entries are immutable. Cache only the predicate for the active filter, never their text.
    private struct FilterKey: Equatable {
        let sources: Set<AppLogSource>
        let levels: Set<LogLevelFilter>
        let keyword: String
        let language: AppLanguage?
    }

    private var previousFilter: FilterKey?
    private var matchCache: [UUID: Bool] = [:]
    private var pausedLogs: [AppErrorLogEntry]?

    init() {}

    var hasActiveFilters: Bool {
        !self.searchText.trimmed.isEmpty || !self.selectedSources.isEmpty || !self.selectedLevels.isEmpty
    }

    var pausedTotalCount: Int? {
        self.isPaused ? self.pausedLogs?.count : nil
    }

    func togglePause(currentLogs: [AppErrorLogEntry]) {
        if self.isPaused {
            self.isPaused = false
            self.pausedLogs = nil
        } else {
            self.isPaused = true
            self.pausedLogs = currentLogs
        }
    }

    func clearPausedSnapshot() {
        guard self.isPaused else { return }
        self.pausedLogs = []
    }

    func resetFilters() {
        self.searchText = ""
        self.selectedSources = []
        self.selectedLevels = []
    }

    func toggleSource(_ source: AppLogSource) {
        self.toggleSelection(source, selection: &self.selectedSources)
    }

    func toggleLevel(_ level: LogLevelFilter) {
        self.toggleSelection(level, selection: &self.selectedLevels)
    }

    func updateVisibleLogs(
        from logs: [AppErrorLogEntry],
        language: AppLanguage? = nil,
        searchTextContent: @escaping (AppErrorLogEntry) -> String,
        normalizedLevel: @escaping (String) -> String,
        levelFilter: @escaping (String) -> LogLevelFilter)
    {
        let activeSource = self.isPaused ? (self.pausedLogs ?? []) : logs
        let trimmedKeyword = self.searchText.trimmed
        let isShowingAllSources = self.selectedSources.isEmpty
        let isShowingAllLevels = self.selectedLevels.isEmpty

        let key = FilterKey(sources: selectedSources, levels: selectedLevels, keyword: trimmedKeyword, language: language)
        if previousFilter != key || matchCache.count > max(256, activeSource.count * 2) {
            matchCache.removeAll()
            previousFilter = key
        }
        let nextLogs: [AppErrorLogEntry] = if trimmedKeyword.isEmpty, isShowingAllSources, isShowingAllLevels {
            activeSource
        } else {
            activeSource.filter { log in
                if let cached = matchCache[log.id] { return cached }
                let matches = (isShowingAllSources || selectedSources.contains(log.source))
                    && (isShowingAllLevels || selectedLevels.contains(levelFilter(normalizedLevel(log.level))))
                    && (trimmedKeyword.isEmpty || searchTextContent(log).localizedStandardContains(trimmedKeyword))
                matchCache[log.id] = matches
                return matches
            }
        }

        if nextLogs != matchingLogs { matchingLogs = nextLogs }
    }

    private func toggleSelection<Value: Hashable>(
        _ value: Value,
        selection: inout Set<Value>)
    {
        if selection.contains(value) {
            selection.remove(value)
        } else {
            selection.insert(value)
        }
    }
}
