import Foundation
import SwiftUI

@MainActor
final class LogsViewModel: ObservableObject {
    @Published var selectedSources: Set<AppLogSource> = []
    @Published var selectedLevels: Set<LogLevelFilter> = []
    @Published var searchText: String = ""
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var isSearchPending: Bool = false
    static let displayLimit = 120
    @Published private(set) var matchingLogs: [AppErrorLogEntry] = []
    var visibleLogs: [AppErrorLogEntry] { Array(matchingLogs.prefix(Self.displayLimit)) }

    private let search = LatestSearchJob<LogSearchResult>()
    private var searchState = LogSearchState()
    private var pausedLogs: [AppErrorLogEntry]?

    init() {}

    var hasActiveFilters: Bool {
        !self.searchText.trimmed.isEmpty || !self.selectedSources.isEmpty || !self.selectedLevels.isEmpty
    }

    var pausedTotalCount: Int? {
        self.isPaused ? self.pausedLogs?.count : nil
    }

    func togglePause(currentLogs: [AppErrorLogEntry]) {
        self.cancelSearch()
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
        self.cancelSearch()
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

    func updateVisibleLogs(from logs: [AppErrorLogEntry], language: AppLanguage) {
        let format = LogSearchFormatting(language: language)
        self.updateVisibleLogs(
            from: logs, language: language, searchTextContent: format.text,
            normalizedLevel: LogSearchFormatting.normalizedLevel, levelFilter: LogSearchFormatting.levelFilter)
    }

    func updateVisibleLogs(
        from logs: [AppErrorLogEntry],
        language: AppLanguage? = nil,
        searchTextContent: @escaping (AppErrorLogEntry) -> String,
        normalizedLevel: @escaping (String) -> String,
        levelFilter: @escaping (String) -> LogLevelFilter)
    {
        self.cancelSearch()
        let activeSource = self.activeLogs(from: logs)
        let filter = self.filter(language: language)
        if let matches = self.searchState.evaluate(from: activeSource, filter: filter, searchTextContent: searchTextContent,
                                                  normalizedLevel: normalizedLevel, levelFilter: levelFilter) {
            self.publish(matches)
        }
    }

    @discardableResult
    func scheduleVisibleLogs(from logs: [AppErrorLogEntry], language: AppLanguage,
                             isCurrentSource: @escaping @MainActor () -> Bool = { true }) -> Task<Void, Never>? {
        let activeSource = self.activeLogs(from: logs)
        let filter = self.filter(language: language)
        guard activeSource.count >= 1_000, !filter.keyword.isEmpty else {
            self.updateVisibleLogs(from: logs, language: language)
            return nil
        }

        let originalState = self.searchState
        let format = LogSearchFormatting(language: language)
        if !self.isSearchPending { self.isSearchPending = true }
        return self.search.submit({
            var state = originalState
            guard let matches = state.evaluate(from: activeSource, filter: filter, searchTextContent: format.text,
                                               normalizedLevel: LogSearchFormatting.normalizedLevel,
                                               levelFilter: LogSearchFormatting.levelFilter) else { return nil }
            return LogSearchResult(state: state, matches: matches)
        }, publish: { [weak self] result in
            guard let self else { return }
            self.isSearchPending = false
            guard self.filter(language: language) == filter, isCurrentSource() else { return }
            self.searchState = result.state
            self.publish(result.matches)
        })
    }

    func cancelSearch() {
        self.search.cancel()
        if self.isSearchPending { self.isSearchPending = false }
    }

    private func publish(_ logs: [AppErrorLogEntry]) {
        if logs != self.matchingLogs { self.matchingLogs = logs }
    }

    private func activeLogs(from logs: [AppErrorLogEntry]) -> [AppErrorLogEntry] {
        self.isPaused ? (self.pausedLogs ?? []) : logs
    }

    private func filter(language: AppLanguage?) -> LogSearchFilter {
        LogSearchFilter(sources: self.selectedSources, levels: self.selectedLevels,
                        keyword: self.searchText.trimmed, language: language)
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

struct LogSearchFormatting: Sendable {
    private let sourceLabels: [AppLogSource: String]

    init(language: AppLanguage) {
        self.sourceLabels = Dictionary(uniqueKeysWithValues: AppLogSource.allCases.map { source in
            (source, L10n.t("ui.log_source.\(source.rawValue)", language: language))
        })
    }

    func text(_ log: AppErrorLogEntry) -> String {
        let label = self.sourceLabels[log.source] ?? log.source.rawValue
        return "\(label) \(Self.normalizedLevel(log.level)) \(ValueFormatter.dateTime(log.timestamp)) \(log.message)"
    }

    static func normalizedLevel(_ raw: String) -> String {
        let lower = raw.trimmed.lowercased()
        if lower.contains("error") || lower.contains("err") { return "ERROR" }
        if lower.contains("warn") { return "WARNING" }
        return "INFO"
    }

    static func levelFilter(_ normalizedLevel: String) -> LogLevelFilter {
        switch normalizedLevel {
        case "ERROR": .error
        case "WARNING": .warning
        default: .info
        }
    }
}

private struct LogSearchFilter: Equatable, Sendable {
    let sources: Set<AppLogSource>
    let levels: Set<LogLevelFilter>
    let keyword: String
    let language: AppLanguage?
}

private struct LogSearchResult: Sendable {
    let state: LogSearchState
    let matches: [AppErrorLogEntry]
}

private struct LogSearchState: Sendable {
    private var previousFilter: LogSearchFilter?
    private var matchCache: [UUID: Bool] = [:]
    private var textCache = LogSearchTextCache()

    mutating func evaluate(from logs: [AppErrorLogEntry], filter: LogSearchFilter,
                           searchTextContent: (AppErrorLogEntry) -> String, normalizedLevel: (String) -> String,
                           levelFilter: (String) -> LogLevelFilter) -> [AppErrorLogEntry]? {
        let keyword = filter.keyword
        let isShowingAllSources = filter.sources.isEmpty
        let isShowingAllLevels = filter.levels.isEmpty
        if !keyword.isEmpty || logs.isEmpty { self.textCache.prepare(logs, language: filter.language) }
        if self.previousFilter != filter || logs.isEmpty || self.matchCache.count > max(256, logs.count * 2) {
            self.matchCache.removeAll()
            self.previousFilter = filter
        }
        if keyword.isEmpty, isShowingAllSources, isShowingAllLevels { return logs }

        var matching: [AppErrorLogEntry] = []
        for (offset, log) in logs.enumerated() {
            if offset.isMultiple(of: 128), Task.isCancelled { return nil }
            let matches: Bool
            if let cached = self.matchCache[log.id] {
                matches = cached
            } else {
                matches = (isShowingAllSources || filter.sources.contains(log.source))
                    && (isShowingAllLevels || filter.levels.contains(levelFilter(normalizedLevel(log.level))))
                    && (keyword.isEmpty || self.textCache.text(for: log, format: searchTextContent).localizedStandardContains(keyword))
                self.matchCache[log.id] = matches
            }
            if matches { matching.append(log) }
        }
        return matching
    }
}

private struct LogSearchTextCache: Sendable {
    private struct Window: Equatable {
        let first: UUID?
        let last: UUID?
        let count: Int
    }
    private struct Entry {
        let text: String
        let bytes: Int
    }

    private static let byteLimit = 2 * 1024 * 1024
    private static let entryLimit = 5_000
    private var language: AppLanguage?
    private var window: Window?
    private var entries: [UUID: Entry] = [:]
    private var bytes = 0

    mutating func prepare(_ logs: [AppErrorLogEntry], language: AppLanguage?) {
        if self.language != language || logs.isEmpty {
            self.language = language
            self.entries.removeAll(keepingCapacity: false)
            self.bytes = 0
            self.window = nil
        }
        let next = Window(first: logs.first?.id, last: logs.last?.id, count: logs.count)
        guard self.window != next else { return }
        self.window = next
        guard !self.entries.isEmpty else { return }
        let live = Set(logs.lazy.map(\.id))
        for (id, entry) in self.entries where !live.contains(id) {
            self.entries[id] = nil
            self.bytes -= entry.bytes
        }
    }

    mutating func text(for log: AppErrorLogEntry, format: (AppErrorLogEntry) -> String) -> String {
        if let entry = self.entries[log.id] { return entry.text }
        let text = format(log)
        let cost = text.utf8.count
        // Oversize records still participate in the full search.
        if self.entries.count < Self.entryLimit, cost <= Self.byteLimit - self.bytes {
            self.entries[log.id] = Entry(text: text, bytes: cost)
            self.bytes += cost
        }
        return text
    }
}
