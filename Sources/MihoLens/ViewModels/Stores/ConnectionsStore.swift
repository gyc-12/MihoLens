import Foundation

@MainActor
final class ConnectionsStore: ObservableObject {
    nonisolated static let historyLimit = 200
    private(set) var generation = 0
    @Published private(set) var revision = 0
    @Published private(set) var connections: [ConnectionSummary] = []
    @Published private(set) var closedConnections: [ClosedConnectionRecord] = []
    @Published private(set) var sessionID = UUID()
    var connectionsCount: Int { self.connections.count }
    private var hasHistoryBaseline = false
    private(set) var hasLiveSnapshot = false

    func applySnapshot(_ next: [ConnectionSummary], at observedAt: Date = Date()) {
        publish(ConnectionFrame(next, previous: connections, at: observedAt))
    }

    func publish(_ frame: ConnectionFrame) {
        hasLiveSnapshot = true
        defer { hasHistoryBaseline = true }
        guard frame.changed else { return }
        if hasHistoryBaseline, !frame.disappeared.isEmpty {
            closedConnections = frame.disappeared + closedConnections.prefix(Self.historyLimit - frame.disappeared.count)
        }
        connections = frame.connections
        revision += 1
    }

    func invalidateStreamSnapshot() {
        hasLiveSnapshot = false
        generation += 1
    }

    func releaseActiveSnapshot() {
        self.invalidateStreamSnapshot()
        self.hasHistoryBaseline = false
        if !connections.isEmpty {
            connections = []
            revision += 1
        }
    }

    func clearHistory() {
        self.hasHistoryBaseline = false
        if !self.closedConnections.isEmpty { self.closedConnections = [] }
    }

    func resetSession() {
        self.releaseActiveSnapshot()
        self.clearHistory()
        self.sessionID = UUID()
    }
}
