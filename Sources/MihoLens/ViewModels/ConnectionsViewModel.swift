import Foundation
import SwiftUI

enum ConnectionsTransportFilter: String, CaseIterable, Identifiable {
    case all
    case tcp
    case udp
    case other

    var id: String {
        rawValue
    }

    var titleKey: String {
        switch self {
        case .all:
            "ui.network.filter.transport.all"
        case .tcp:
            "ui.network.filter.transport.tcp"
        case .udp:
            "ui.network.filter.transport.udp"
        case .other:
            "ui.network.filter.transport.other"
        }
    }

    var compactTitleKey: String {
        switch self {
        case .all:
            "ui.network.filter.transport.all.short"
        case .tcp:
            "ui.network.filter.transport.tcp.short"
        case .udp:
            "ui.network.filter.transport.udp.short"
        case .other:
            "ui.network.filter.transport.other.short"
        }
    }

    func matches(_ network: String?) -> Bool {
        let normalized = network.trimmedOrEmpty.lowercased()

        switch self {
        case .all:
            return true
        case .tcp:
            return normalized == "tcp"
        case .udp:
            return normalized == "udp"
        case .other:
            return !normalized.isEmpty && normalized != "tcp" && normalized != "udp"
        }
    }
}

enum ConnectionsSortOption: String, CaseIterable, Identifiable {
    case `default`
    case newest
    case oldest
    case uploadDesc
    case downloadDesc
    case totalDesc

    var id: String {
        rawValue
    }

    var titleKey: String {
        switch self {
        case .default:
            "ui.network.sort.default"
        case .newest:
            "ui.network.sort.newest"
        case .oldest:
            "ui.network.sort.oldest"
        case .uploadDesc:
            "ui.network.sort.upload_desc"
        case .downloadDesc:
            "ui.network.sort.download_desc"
        case .totalDesc:
            "ui.network.sort.total_desc"
        }
    }

    var compactTitleKey: String {
        switch self {
        case .default:
            "ui.network.sort.default.short"
        case .newest:
            "ui.network.sort.newest.short"
        case .oldest:
            "ui.network.sort.oldest.short"
        case .uploadDesc:
            "ui.network.sort.upload_desc.short"
        case .downloadDesc:
            "ui.network.sort.download_desc.short"
        case .totalDesc:
            "ui.network.sort.total_desc.short"
        }
    }
}

enum ConnectionListSection { case active, closed }

struct ConnectionListRow: Identifiable, Equatable {
    let id: String
    let connection: ConnectionSummary
    let closedAt: Date?

    init(active: ConnectionSummary) {
        self.id = active.id
        self.connection = active
        self.closedAt = nil
    }

    init(closed: ClosedConnectionRecord) {
        self.id = closed.id.uuidString
        self.connection = closed.summary
        self.closedAt = closed.closedAt
    }

    var timestamp: TimeInterval? { self.closedAt?.timeIntervalSince1970 ?? self.connection.startTimestamp }
}

@MainActor
final class ConnectionsViewModel: ObservableObject {
    @Published var filterText: String = ""
    @Published var transportFilter: ConnectionsTransportFilter = .all
    @Published var sortOption: ConnectionsSortOption = .default
    @Published var hoveredConnectionID: String?
    @Published private(set) var isPaused: Bool = false
    nonisolated static let activeDisplayLimit = 120
    @Published var section: ConnectionListSection = .active
    @Published private(set) var visibleRows: [ConnectionListRow] = []
    @Published private(set) var filteredActiveIDs: [String] = []
    var visibleConnections: [ConnectionSummary] { self.visibleRows.map(\.connection) }
    private var pausedConnections: [ConnectionSummary]? {
        didSet {
            pauseGeneration &+= 1
            pausedResult = nil
            refreshTask?.cancel()
        }
    }
    // Removing a confirmed row invalidates the filter cache, not other in-flight closes.
    private var pauseSession: UInt64 = 0
    private var pauseGeneration: UInt64 = 0
    private var pausedResult: (query: Query, result: ResultRows)?
    private var refreshTask: Task<Void, Never>?

    init() {}

    var hasActiveFilters: Bool {
        !self.filterText.trimmed.isEmpty || self.transportFilter != .all
    }

    var pausedTotalCount: Int? {
        self.isPaused ? self.pausedConnections?.count : nil
    }

    func togglePause(currentConnections: [ConnectionSummary]) {
        self.pauseSession &+= 1
        if self.isPaused {
            self.isPaused = false
            self.pausedConnections = nil
        } else {
            self.isPaused = true
            self.pausedConnections = currentConnections
        }
    }

    enum CloseRequest {
        case all, one(String), selection([String])
    }

    /// Only update the same paused list, and only for rows the controller acknowledged.
    func disconnect(_ request: CloseRequest, using app: AppViewModel) async {
        let session = app.connectionsStore.sessionID
        let pause = self.pauseSession
        switch request {
        case .all:
            guard await app.closeAllConnections(), app.connectionsStore.sessionID == session,
                  self.pauseSession == pause else { return }
            self.clearPausedSnapshot()
        case let .one(id):
            guard await app.closeConnection(id: id), app.connectionsStore.sessionID == session,
                  self.pauseSession == pause else { return }
            self.removePausedConnections(ids: [id])
        case let .selection(ids):
            let closed = await app.closeConnections(ids: ids)
            guard app.connectionsStore.sessionID == session, self.pauseSession == pause else { return }
            self.removePausedConnections(ids: closed)
        }
    }

    func removePausedConnections(ids: Set<String>) {
        guard !ids.isEmpty, self.isPaused, var snapshot = self.pausedConnections else { return }
        snapshot.removeAll { ids.contains($0.id) }
        self.pausedConnections = snapshot
    }

    func clearPausedSnapshot() {
        guard self.isPaused else { return }
        self.pausedConnections = []
    }

    func resetFilters() {
        self.filterText = ""
        self.transportFilter = .all
    }

    @discardableResult
    func updateVisibleConnections(from connections: [ConnectionSummary], closed: [ClosedConnectionRecord] = [],
                                  searchText: @escaping @Sendable (ConnectionSummary) -> String) -> Task<Void, Never> {
        refreshTask?.cancel()
        let pauseGen = pauseGeneration
        let query = Query(keyword: filterText.trimmed, transport: transportFilter, sort: sortOption, section: section)
        let paused = section == .active ? pausedConnections : nil
        let cached = paused != nil && pausedResult?.query == query ? pausedResult?.result : nil
        let task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let (result, liveIDs) = await Task.detached(priority: .userInitiated) {
                let result = cached ?? query.evaluate(paused ?? connections, closed: closed, searchText: searchText)
                guard paused != nil, !result.ids.isEmpty else { return (result, result.ids) }
                let live = Set(connections.lazy.map(\.id))
                return (result, result.ids.filter(live.contains))
            }.value
            guard let self, !Task.isCancelled, self.pauseGeneration == pauseGen else { return }
            if paused != nil, self.pausedConnections != nil { self.pausedResult = (query, result) }
            if self.filteredActiveIDs != liveIDs { self.filteredActiveIDs = liveIDs }
            if self.visibleRows != result.rows { self.visibleRows = result.rows }
        }
        refreshTask = task
        return task
    }

    private struct ResultRows {
        let rows: [ConnectionListRow]
        let ids: [String]
    }

    private struct Query: Equatable {
        let keyword: String
        let transport: ConnectionsTransportFilter
        let sort: ConnectionsSortOption
        let section: ConnectionListSection

        func evaluate(_ connections: [ConnectionSummary], closed: [ClosedConnectionRecord],
                      searchText: (ConnectionSummary) -> String) -> ResultRows {
            let filtered = !keyword.isEmpty || transport != .all
            func matches(_ connection: ConnectionSummary) -> Bool {
                transport.matches(connection.metadata?.network)
                    && (keyword.isEmpty || searchText(connection).localizedStandardContains(keyword))
            }
            if section == .closed {
                let matched = filtered ? closed.filter { matches($0.summary) } : closed
                return ResultRows(rows: sortedConnections(matched.map(ConnectionListRow.init(closed:)), sortOption: sort), ids: [])
            }
            let matched = filtered ? connections.filter(matches) : connections
            let limit = ConnectionsViewModel.activeDisplayLimit
            let rows: [ConnectionListRow]
            if sort == .default {
                rows = matched.prefix(limit).map(ConnectionListRow.init(active:))
            } else {
                rows = Array(sortedConnections(matched.map(ConnectionListRow.init(active:)), sortOption: sort).prefix(limit))
            }
            return ResultRows(rows: rows, ids: filtered ? matched.map(\.id) : [])
        }

        private func sortedConnections(
            _ source: [ConnectionListRow],
            sortOption: ConnectionsSortOption) -> [ConnectionListRow]
        {
            switch sortOption {
            case .default:
                source
            case .newest:
                self.connectionsSortedByTimestamp(source, descending: true)
            case .oldest:
                self.connectionsSortedByTimestamp(source, descending: false)
            case .uploadDesc:
                self.connectionsSortedByTraffic(source) { $0.upload ?? 0 }
            case .downloadDesc:
                self.connectionsSortedByTraffic(source) { $0.download ?? 0 }
            case .totalDesc:
                self.connectionsSortedByTraffic(source) { ($0.upload ?? 0) + ($0.download ?? 0) }
            }
        }

        private func connectionsSortedByTimestamp(
            _ source: [ConnectionListRow],
            descending: Bool) -> [ConnectionListRow]
        {
            let fallback: TimeInterval = descending ? -1 : .greatestFiniteMagnitude
            return source.sorted { lhs, rhs in
                let left = lhs.timestamp ?? fallback
                let right = rhs.timestamp ?? fallback
                if left != right {
                    return descending ? (left > right) : (left < right)
                }
                return lhs.connection.id.localizedStandardCompare(rhs.connection.id) == .orderedAscending
            }
        }

        private func connectionsSortedByTraffic(
            _ source: [ConnectionListRow],
            _ metric: (ConnectionSummary) -> Int64) -> [ConnectionListRow]
        {
            source.sorted { lhs, rhs in
                let left = metric(lhs.connection)
                let right = metric(rhs.connection)
                if left != right {
                    return left > right
                }
                return (lhs.timestamp ?? -1) > (rhs.timestamp ?? -1)
            }
        }
    }
}
