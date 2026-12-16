import Foundation

struct ConnectionFrame: Sendable {
    let connections: [ConnectionSummary]
    let disappeared: [ClosedConnectionRecord]
    let changed: Bool

    init(_ connections: [ConnectionSummary], previous: [ConnectionSummary], at date: Date) {
        self.connections = connections
        changed = connections != previous
        guard changed, !previous.isEmpty else {
            disappeared = []
            return
        }
        let liveIDs = Set(connections.lazy.map(\.id))
        disappeared = Array(previous.lazy.filter { !liveIDs.contains($0.id) }.prefix(ConnectionsStore.historyLimit)
            .map { ClosedConnectionRecord(summary: $0, closedAt: date) })
    }
}

/// Keep at most one waiting presentation frame. Decoding and accounting share the collector's ordered queue.
@MainActor
final class DataAcquisitionCoordinator {
    private struct Pending {
        let data: Data
        let target: String
        let record: Bool
        let date: Date
    }
    private var generation = 0
    private var pending: Pending?
    private(set) var decoding = false
    var mediumFrequencyTask: Task<Void, Never>?
    var lowFrequencyTask: Task<Void, Never>?
    var activatedTabTask: Task<Void, Never>?

    private var policy: DataAcquisitionPolicy?

    func updatePolling(policy: DataAcquisitionPolicy, presented: Bool,
                       medium: @escaping @MainActor () async -> Void,
                       low: @escaping @MainActor () async -> Void) {
        guard presented else { return stopPolling() }
        self.policy = policy
        if mediumFrequencyTask == nil {
            mediumFrequencyTask = periodic(\.mediumFrequencyIntervalNanoseconds, operation: medium)
        }
        if lowFrequencyTask == nil {
            lowFrequencyTask = periodic(\.lowFrequencyIntervalNanoseconds, operation: low)
        }
    }

    private func periodic(_ interval: KeyPath<DataAcquisitionPolicy, UInt64>,
                          operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled, let delay = self?.policy?[keyPath: interval] {
                do { try await Task.sleep(nanoseconds: max(1_000_000_000, delay)) }
                catch { return }
                guard !Task.isCancelled else { return }
                await operation()
            }
        }
    }

    func stopPolling() {
        policy = nil
        mediumFrequencyTask?.cancel()
        lowFrequencyTask?.cancel()
        activatedTabTask?.cancel()
        mediumFrequencyTask = nil
        lowFrequencyTask = nil
        activatedTabTask = nil
    }

    func invalidateFrames(collector: TrafficStatisticsCollector) {
        generation += 1
        if let pending, pending.record { collector.enqueue(pending.data, targetID: pending.target, now: pending.date) }
        pending = nil
        decoding = false
    }

    func submit(_ data: Data, target: String, record: Bool, collector: TrafficStatisticsCollector, store: ConnectionsStore) {
        // A coalesced presentation frame can still contain a short-lived connection.
        if let pending, pending.record { collector.enqueue(pending.data, targetID: pending.target, now: pending.date) }
        pending = Pending(data: data, target: target, record: record, date: Date())
        if !decoding { decodeNext(collector: collector, store: store) }
    }

    private func decodeNext(collector: TrafficStatisticsCollector, store: ConnectionsStore) {
        guard let frame = pending else { return }
        pending = nil
        decoding = true
        let generation = self.generation
        let revision = store.revision
        let storeGeneration = store.generation
        collector.processFrame(frame.data, targetID: frame.target, now: frame.date, record: frame.record,
                               previous: store.connections) { [weak self, weak store] result in
            guard let self, let store, self.generation == generation else { return }
            self.decoding = false
            if store.revision == revision, store.generation == storeGeneration {
                if let result { store.publish(result) } else { store.invalidateStreamSnapshot() }
            }
            self.decodeNext(collector: collector, store: store)
        }
    }
}
