import Foundation
import OSLog

// Enqueue frames and lifecycle events in receive order. All mutable state is confined to the queue.
final class TrafficStatisticsCollector: @unchecked Sendable {
    private struct Snapshot: Decodable {
        let connections: [Connection]

        private enum CodingKeys: CodingKey { case connections }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.contains(.connections) else {
                throw DecodingError.keyNotFound(CodingKeys.connections, .init(codingPath: decoder.codingPath, debugDescription: "Missing connections"))
            }
            self.connections = try container.decodeIfPresent([Connection].self, forKey: .connections) ?? []
        }
    }

    private struct Connection: Decodable {
        struct Metadata: Decodable, Hashable {
            let host: String?
            let sniffHost: String?
            let destinationIP: String?
            let process: String?
            let processPath: String?
        }

        let id: String
        let upload: Int64?
        let download: Int64?
        let chains: [String]?
        let metadata: Metadata?

        let start: String?

        init(from summary: ConnectionSummary) {
            id = summary.id
            upload = summary.upload
            download = summary.download
            start = summary.start
            chains = summary.chains
            metadata = summary.metadata.map {
                Metadata(host: $0.host, sniffHost: $0.sniffHost, destinationIP: $0.destinationIP,
                         process: $0.process, processPath: $0.processPath)
            }
        }

    }

    private struct AttributionSource: Hashable {
        let firstHop: String?
        let metadata: Connection.Metadata?
    }

    private struct Attribution {
        let app: String
        let path: String
        let domain: String
        let outbound: TrafficOutboundKind

        init?(_ source: AttributionSource, appNamesByPath: inout [String: String]) {
            switch source.firstHop?.trimmed.uppercased() {
            case "DIRECT", "PASS": self.outbound = .direct
            case "REJECT", "REJECT-DROP": return nil
            default: self.outbound = .proxy
            }
            let metadata = source.metadata
            self.path = metadata?.processPath?.trimmed ?? ""
            if let process = metadata?.process.trimmedNonEmpty {
                self.app = process
            } else if self.path.isEmpty {
                self.app = ""
            } else if let cached = appNamesByPath[self.path] {
                self.app = cached
            } else {
                let name = URL(fileURLWithPath: self.path).lastPathComponent
                self.app = name
                if appNamesByPath.count < 128 { appNamesByPath[self.path] = name }
            }
            let host = metadata?.host.trimmedNonEmpty ?? metadata?.sniffHost.trimmedNonEmpty ?? metadata?.destinationIP.trimmedNonEmpty ?? ""
            self.domain = host.lowercased()
        }
    }

    private let queue = DispatchQueue(label: "miholens.traffic-statistics.collector", qos: .utility)
    private let logger = Logger(subsystem: "io.github.gyc-12.MihoLens", category: "traffic-statistics")
    private let decoder = JSONDecoder()
    private let databaseURL: URL
    private let calendar: Calendar
    private let flushInterval: TimeInterval
    private var store: TrafficStatisticsStore?
    private var activeTargetID: String?
    private struct Counters {
        let start: String?
        let upload: Int64
        let download: Int64
    }
    private struct Baseline {
        let observed: Date
        let counters: [String: Counters]
    }
    private var baselines: [String: Baseline] = [:]
    private var rebaseTargets: Set<String> = []
    private var pending: [TrafficUsageEntry.Key: TrafficUsageEntry] = [:]
    private var flushTimer: DispatchSourceTimer?
    private var lastFlush = DispatchTime.now()
    private var retryAfter = DispatchTime.now()

    init(databaseURL: URL, calendar: Calendar = .current, flushInterval: TimeInterval = 30) {
        self.databaseURL = databaseURL
        self.calendar = calendar
        self.flushInterval = flushInterval
    }

    func enqueue(_ payload: Data, targetID: String, now: Date = Date()) {
        self.queue.async { self.ingest(payload, targetID: targetID, now: now) }
    }

    func recordAndWait(_ payload: Data, targetID: String, now: Date = Date()) async {
        await withCheckedContinuation { continuation in
            self.queue.async {
                self.ingest(payload, targetID: targetID, now: now)
                continuation.resume()
            }
        }
    }

    func processFrame(_ payload: Data, targetID: String, now: Date, record: Bool,
                      previous: [ConnectionSummary], completion: @escaping @MainActor @Sendable (ConnectionFrame?) -> Void) {
        queue.async {
            let snapshot = try? self.decoder.decode(ConnectionsSnapshot.self, from: payload)
            if record, let snapshot {
                self.ingest(snapshot.connections.lazy.map(Connection.init(from:)), targetID: targetID, now: now)
            } else if record {
                self.ingest(payload, targetID: targetID, now: now)
            }
            let frame = snapshot.map { ConnectionFrame($0.connections, previous: previous, at: now) }
            Task { @MainActor in completion(frame) }
        }
    }

    func switchTarget() {
        queue.async { self.flushAndReset() }
    }

    func pause(targetID: String) {
        queue.async {
            self.rebaseTargets.insert(targetID)
            self.rebaseTargets.formUnion(self.baselines.keys)
            self.baselines.removeAll()
            self.flushAndReset()
        }
    }

    func reset(targetID: String) {
        queue.async {
            self.baselines[targetID] = nil
            self.rebaseTargets.remove(targetID)
            self.flushAndReset()
        }
    }

    func flushSynchronously() {
        self.queue.sync {
            self.flushAndReset()
            self.baselines.removeAll()
        }
    }

    func queryReport(targetID: String, range: TrafficStatisticsRange, filter: TrafficOutboundFilter,
                     now: Date = Date()) async throws -> TrafficStatisticsReport {
        try await self.perform { collector in
            try collector.flush(now: now)
            return try collector.openStore(now: now).queryReport(targetID: targetID, range: range, filter: filter, now: now)
        }
    }

    func queryDrilldown(targetID: String, dimension: TrafficRankingDimension, name: String, range: TrafficStatisticsRange,
                        policyApps: Bool = false,
                        filter: TrafficOutboundFilter, now: Date = Date()) async throws -> [TrafficDrilldownEntry] {
        try await self.perform { collector in
            try collector.flush(now: now)
            let store = try collector.openStore(now: now)
            switch dimension {
            case .policies:
                return try store.queryPolicy(targetID: targetID, policy: name, apps: policyApps,
                                             range: range, filter: filter, now: now)
            case .apps: return try store.queryDomainsForApp(targetID: targetID, appName: name, range: range, filter: filter, now: now)
            case .domains: return try store.queryAppsForDomain(targetID: targetID, domain: name, range: range, filter: filter, now: now)
            }
        }
    }

    func clear(targetID: String) async throws {
        try await self.perform { collector in
            try collector.openStore(now: Date()).clear(targetID: targetID)
            collector.pending = collector.pending.filter { $0.key.targetID != targetID }
            // Keep the last counters so an already active connection only contributes new bytes after the clear.
        }
    }

    private func ingest(_ payload: Data, targetID: String, now: Date) {
        guard let snapshot = try? self.decoder.decode(Snapshot.self, from: payload) else { return }
        self.ingest(snapshot.connections, targetID: targetID, now: now)
    }

    private func ingest(_ connections: some Collection<Connection>, targetID: String, now: Date) {
        if activeTargetID != targetID {
            flushAndReset(now: now)
            activeTargetID = targetID
        }
        for (id, baseline) in baselines where now.timeIntervalSince(baseline.observed) > 3600 {
            baselines[id] = nil
            rebaseTargets.insert(id)
        }
        if baselines[targetID] == nil, baselines.count >= 8,
           let oldest = baselines.min(by: { $0.value.observed < $1.value.observed })?.key {
            baselines[oldest] = nil
            rebaseTargets.insert(oldest)
        }
        let rebase = rebaseTargets.remove(targetID) != nil
        let prior = baselines[targetID]?.counters
        let wasEmpty = self.pending.isEmpty
        let bucket = Int64(TrafficStatisticsRange.day.bucketStart(for: now, calendar: self.calendar).timeIntervalSince1970)
        var next: [String: Counters] = [:]
        next.reserveCapacity(connections.count)
        // Reuse attribution only within the frame for identical input. Sniffed
        // host, process or outbound changes take effect in the very next sample.
        var attributionCache: [AttributionSource: Attribution?] = [:]
        var appNamesByPath: [String: String] = [:]
        for connection in connections where next[connection.id] == nil {
            var previous = prior?[connection.id]
            if let start = connection.start, let known = previous?.start, start != known { previous = nil }
            let upload = max(0, connection.upload ?? previous?.upload ?? 0)
            let download = max(0, connection.download ?? previous?.download ?? 0)
            next[connection.id] = Counters(start: connection.start ?? previous?.start, upload: upload, download: download)
            if rebase { continue }
            let deltaUp = upload >= (previous?.upload ?? 0) ? upload - (previous?.upload ?? 0) : upload
            let deltaDown = download >= (previous?.download ?? 0) ? download - (previous?.download ?? 0) : download
            guard deltaUp > 0 || deltaDown > 0 || previous == nil else { continue }

            let source = AttributionSource(firstHop: connection.chains?.first, metadata: connection.metadata)
            let attribution: Attribution?
            if let cached = attributionCache[source] {
                attribution = cached
            } else {
                attribution = Attribution(source, appNamesByPath: &appNamesByPath)
                if attributionCache.count < 256 { attributionCache.updateValue(attribution, forKey: source) }
            }
            guard let attribution else { continue }
            // mihomo lists the leaf first. Charge the delta once to the outermost policy.
            let policy = connection.chains?.last.trimmedNonEmpty ?? ""
            let key = TrafficUsageEntry.Key(targetID: targetID, bucketTimestamp: bucket, appName: attribution.app,
                                           domain: attribution.domain, outbound: attribution.outbound, policy: policy)
            var entry = self.pending[key] ?? TrafficUsageEntry(key: key, appPath: "", upload: 0, download: 0, connHits: 0)
            if !attribution.path.isEmpty { entry.appPath = attribution.path }
            entry.upload += deltaUp
            entry.download += deltaDown
            if previous == nil { entry.connHits += 1 }
            self.pending[key] = entry
        }
        baselines[targetID] = Baseline(observed: now, counters: next)
        guard !self.pending.isEmpty else { return }
        let monotonicNow = DispatchTime.now()
        if monotonicNow >= self.retryAfter,
           self.pending.count >= 200 || monotonicNow >= self.lastFlush + self.flushInterval {
            self.flushInBackground(now: now)
        } else if wasEmpty {
            self.scheduleFlush()
        }
    }

    private func scheduleFlush() {
        if self.flushTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.setEventHandler { [weak self] in self?.flushInBackground(now: Date()) }
            timer.resume()
            self.flushTimer = timer
        }
        let deadline = self.pending.isEmpty ? DispatchTime.now() + 3600 : self.lastFlush + self.flushInterval
        self.flushTimer?.schedule(deadline: max(deadline, self.retryAfter), leeway: .milliseconds(100))
    }

    private func flushAndReset(now: Date = Date()) {
        if !self.pending.isEmpty { self.flushInBackground(now: now) }
        self.activeTargetID = nil
    }

    private func flushInBackground(now: Date) {
        do {
            try self.flush(now: now)
        } catch {
            self.logger.error("Traffic statistics could not be saved: \(error.localizedDescription, privacy: .private)")
            self.retryAfter = .now() + self.flushInterval
            self.scheduleFlush()
        }
    }

    private func flush(now: Date) throws {
        if self.pending.isEmpty {
            try self.store?.upsert(entries: [], now: now)
        } else {
            try self.openStore(now: now).upsert(entries: Array(self.pending.values), now: now)
            self.pending.removeAll(keepingCapacity: true)
            self.lastFlush = .now()
        }
        self.retryAfter = .now()
        if self.store != nil { self.scheduleFlush() }
    }

    private func openStore(now: Date) throws -> TrafficStatisticsStore {
        if let store = self.store { return store }
        let store = try TrafficStatisticsStore(databaseURL: self.databaseURL, now: now, calendar: self.calendar)
        self.store = store
        self.scheduleFlush()
        return store
    }

    private func perform<Value: Sendable>(_ operation: @escaping @Sendable (TrafficStatisticsCollector) throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            self.queue.async {
                continuation.resume(with: Result { try operation(self) })
            }
        }
    }
}
