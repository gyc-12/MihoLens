import Foundation
import SQLite3

// The connection and its statements are opened, used and closed on this queue.
final class TrafficStatisticsStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "miholens.traffic-statistics.sqlite")
    private let calendar: Calendar
    private var database: OpaquePointer?
    private var lastMaintenance: Date?

    init(
        databaseURL: URL = WorkingDirectoryManager().rootDirectoryURL.appendingPathComponent("traffic-stats.sqlite"),
        now: Date = Date(), calendar: Calendar = .current) throws
    {
        self.calendar = calendar
        try self.queue.sync {
            try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try self.check(sqlite3_open_v2(databaseURL.path, &self.database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil))
                try self.execute("PRAGMA busy_timeout=5000; PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA cache_size = -512;")
                try self.prepareSchema()
                try self.maintain(now: now)
            } catch {
                sqlite3_close(self.database)
                self.database = nil
                throw error
            }
        }
    }

    private func prepareSchema() throws {
        try transaction {
            let legacy = try withStatement("""
            SELECT 1 FROM pragma_table_info('traffic_usage_buckets')
            WHERE name = 'target_id' AND NOT EXISTS
              (SELECT 1 FROM pragma_table_info('traffic_usage_buckets') WHERE name = 'policy')
            """) { try nextRow($0) }
            if legacy {
                try execute("ALTER TABLE traffic_usage_buckets RENAME TO traffic_before_policy")
            }
            try execute("""
            CREATE TABLE IF NOT EXISTS traffic_usage_buckets (
                target_id TEXT NOT NULL, granularity INTEGER NOT NULL, bucket_ts INTEGER NOT NULL,
                app_name TEXT NOT NULL, app_path TEXT NOT NULL, domain TEXT NOT NULL, outbound INTEGER NOT NULL,
                upload INTEGER NOT NULL, download INTEGER NOT NULL, conn_hits INTEGER NOT NULL, policy TEXT NOT NULL,
                PRIMARY KEY (target_id, granularity, bucket_ts, app_name, domain, outbound, policy)
            ) WITHOUT ROWID;
            """)
            if legacy {
                // The old schema did not record chains. Never infer historical routing from today's selection.
                try execute("""
                INSERT INTO traffic_usage_buckets
                SELECT target_id, granularity, bucket_ts, app_name, app_path, domain, outbound,
                       upload, download, conn_hits, '' FROM traffic_before_policy;
                DROP TABLE traffic_before_policy;
                """)
            }
            try execute("""
            CREATE INDEX IF NOT EXISTS idx_traffic_target_gran_ts
                ON traffic_usage_buckets(target_id, granularity, bucket_ts);
            """)
        }
    }

    deinit {
        self.queue.sync { _ = sqlite3_close(self.database) }
    }

    func upsert(entries: [TrafficUsageEntry], now: Date = Date()) throws {
        try self.queue.sync {
            // Keep the maintenance transaction separate from the batch so a failed batch can be retried safely.
            try self.maintainIfDue(now: now)
            guard !entries.isEmpty else { return }
            try self.transaction {
                try self.withStatement("""
                INSERT INTO traffic_usage_buckets VALUES (?, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                \(Self.mergeClause)
                """) { statement in
                    for entry in entries {
                        let key = entry.key
                        try self.bind([.text(key.targetID), .integer(key.bucketTimestamp), .text(key.appName),
                                       .text(entry.appPath), .text(key.domain), .integer(Int64(key.outbound.rawValue)),
                                       .integer(entry.upload), .integer(entry.download), .integer(entry.connHits),
                                       .text(key.policy)], to: statement)
                        try self.done(statement)
                        try self.check(sqlite3_reset(statement))
                    }
                }
            }
        }
    }

    func runMaintenance(now: Date) throws {
        try self.queue.sync { try self.maintain(now: now) }
    }

    func pageCacheSizeSetting() throws -> Int {
        try self.queue.sync {
            try self.withStatement("PRAGMA cache_size") { statement in
                guard try self.nextRow(statement) else { throw DatabaseError(message: "Missing SQLite cache_size") }
                return Int(sqlite3_column_int(statement, 0))
            }
        }
    }

    func queryReport(targetID: String, range: TrafficStatisticsRange, filter: TrafficOutboundFilter,
                     now: Date = Date()) throws -> TrafficStatisticsReport {
        try self.queue.sync {
            defer { _ = sqlite3_db_release_memory(self.database) }
            try self.maintainIfDue(now: now)
            // Read all report sections from the same SQLite snapshot.
            return try self.transaction(begin: "BEGIN") {
                let window = self.window(targetID: targetID, range: range, filter: filter, now: now)
                let series = try self.series(range: range, window: window)
                let apps = try self.ranking(.apps, window: window, limit: 50).map { row in
                    TrafficAppRanking(appName: row.entry.name, appPath: row.entry.path, upload: row.entry.upload,
                                      download: row.entry.download, proxyBytes: row.entry.proxyBytes,
                                      directBytes: row.entry.directBytes, connHits: row.hits)
                }
                let domains = try self.ranking(.domains, window: window, limit: 50).map { row in
                    TrafficDomainRanking(domain: row.entry.name, upload: row.entry.upload, download: row.entry.download,
                                         proxyBytes: row.entry.proxyBytes, directBytes: row.entry.directBytes, connHits: row.hits)
                }
                return TrafficStatisticsReport(range: range, filter: filter,
                    totalUpload: series.reduce(0) { $0 + $1.upload }, totalDownload: series.reduce(0) { $0 + $1.download },
                    proxyTotal: series.reduce(0) { $0 + $1.proxyBytes }, directTotal: series.reduce(0) { $0 + $1.directBytes },
                    series: series, topApps: apps, topDomains: domains,
                    topPolicies: try self.ranking(.policies, window: window, limit: 50).map(\.entry))
            }
        }
    }

    func queryDomainsForApp(targetID: String, appName: String, range: TrafficStatisticsRange,
                            filter: TrafficOutboundFilter, now: Date = Date(), limit: Int = 5) throws -> [TrafficDrilldownEntry] {
        try self.drilldown(.domains, targetID: targetID, name: appName, range: range, filter: filter, now: now, limit: limit)
    }

    func queryAppsForDomain(targetID: String, domain: String, range: TrafficStatisticsRange,
                            filter: TrafficOutboundFilter, now: Date = Date(), limit: Int = 5) throws -> [TrafficDrilldownEntry] {
        try self.drilldown(.apps, targetID: targetID, name: domain, range: range, filter: filter, now: now, limit: limit)
    }

    func queryPolicy(targetID: String, policy: String, apps: Bool, range: TrafficStatisticsRange,
                     filter: TrafficOutboundFilter, now: Date) throws -> [TrafficDrilldownEntry] {
        try queue.sync {
            try maintainIfDue(now: now)
            let window = window(targetID: targetID, range: range, filter: filter, now: now)
            return try ranking(apps ? .apps : .domains, window: window, name: policy,
                               filterByPolicy: true, limit: 5).map(\.entry)
        }
    }

    func clear(targetID: String) throws {
        try self.queue.sync {
            try self.execute("DELETE FROM traffic_usage_buckets WHERE target_id = ?", [.text(targetID)])
        }
    }

    private static let mergeClause = """
    ON CONFLICT(target_id, granularity, bucket_ts, app_name, domain, outbound, policy) DO UPDATE SET
        app_path = COALESCE(NULLIF(excluded.app_path, ''), traffic_usage_buckets.app_path),
        upload = upload + excluded.upload,
        download = download + excluded.download,
        conn_hits = conn_hits + excluded.conn_hits
    """

    private func maintainIfDue(now: Date) throws {
        if self.lastMaintenance.map({ now.timeIntervalSince($0) >= 3600 }) ?? true {
            try self.maintain(now: now)
        }
    }

    private func maintain(now: Date) throws {
        defer { _ = sqlite3_db_release_memory(self.database) }
        guard let weekAgo = self.calendar.date(byAdding: .day, value: -7, to: now),
              let retention = self.calendar.date(byAdding: .day, value: -90, to: now) else { return }
        let cutoff = Int64(TrafficStatisticsRange.day.bucketStart(for: weekAgo, calendar: self.calendar).timeIntervalSince1970)
        let expiry = Int64(retention.timeIntervalSince1970.rounded(.up))
        try self.transaction {
            try self.execute("DELETE FROM traffic_usage_buckets WHERE bucket_ts < ?", [.integer(expiry)])
            try self.withStatement("""
            INSERT INTO traffic_usage_buckets
            SELECT target_id, 1, ?, app_name, MAX(app_path), domain, outbound, SUM(upload), SUM(download), SUM(conn_hits), policy
            FROM traffic_usage_buckets
            WHERE granularity = 0 AND bucket_ts >= ? AND bucket_ts < ?
            GROUP BY target_id, app_name, domain, outbound, policy
            \(Self.mergeClause)
            """) { rollup in
                let oldest = try self.withStatement("SELECT MIN(bucket_ts) FROM traffic_usage_buckets WHERE granularity = 0 AND bucket_ts < ?") { statement in
                    try self.bind([.integer(cutoff)], to: statement)
                    guard try self.nextRow(statement), sqlite3_column_type(statement, 0) != SQLITE_NULL else { return cutoff }
                    return sqlite3_column_int64(statement, 0)
                }
                var day = self.calendar.startOfDay(for: Date(timeIntervalSince1970: Double(oldest)))
                while Int64(day.timeIntervalSince1970) < cutoff,
                      let next = self.calendar.dateInterval(of: .day, for: day)?.end, next > day {
                    let start = Int64(day.timeIntervalSince1970)
                    if start >= expiry {
                        try self.bind([.integer(start), .integer(start), .integer(min(cutoff, Int64(next.timeIntervalSince1970)))], to: rollup)
                        try self.done(rollup)
                        try self.check(sqlite3_reset(rollup))
                    }
                    day = next
                }
            }
            try self.execute("DELETE FROM traffic_usage_buckets WHERE granularity = 0 AND bucket_ts < ?", [.integer(cutoff)])
        }
        self.lastMaintenance = now
    }

    private enum Binding {
        case text(String), integer(Int64)
    }

    private struct Window {
        let starts: [Int64]
        let sql: String
        let bindings: [Binding]
    }

    private func window(targetID: String, range: TrafficStatisticsRange, filter: TrafficOutboundFilter, now: Date) -> Window {
        let starts = range.bucketStarts(now: now, calendar: self.calendar)
        let bindings: [Binding] = [.text(targetID), .integer(starts[0]), .integer(Int64(now.timeIntervalSince1970.rounded(.down)))]
        let condition = "target_id = ? AND granularity IN (0, 1) AND bucket_ts BETWEEN ? AND ?"
        guard let outbound = filter.outbound else { return Window(starts: starts, sql: condition, bindings: bindings) }
        return Window(starts: starts, sql: condition + " AND outbound = ?", bindings: bindings + [.integer(Int64(outbound.rawValue))])
    }

    private func series(range: TrafficStatisticsRange, window: Window) throws -> [TrafficTimeBucket] {
        var buckets = window.starts.map { TrafficTimeBucket(timestamp: Date(timeIntervalSince1970: Double($0))) }
        let indices = Dictionary(uniqueKeysWithValues: window.starts.enumerated().map { ($0.element, $0.offset) })
        try self.withStatement("""
        SELECT bucket_ts, outbound, SUM(upload), SUM(download) FROM traffic_usage_buckets
        WHERE \(window.sql) GROUP BY bucket_ts, outbound
        """) { statement in
            try self.bind(window.bindings, to: statement)
            while try self.nextRow(statement) {
                let timestamp = Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0)))
                let bucketStart = range.bucketStart(for: timestamp, calendar: self.calendar)
                guard let index = indices[Int64(bucketStart.timeIntervalSince1970)] else { continue }
                let upload = sqlite3_column_int64(statement, 2)
                let download = sqlite3_column_int64(statement, 3)
                buckets[index].upload += upload
                buckets[index].download += download
                if sqlite3_column_int(statement, 1) == TrafficOutboundKind.proxy.rawValue {
                    buckets[index].proxyBytes += upload + download
                } else {
                    buckets[index].directBytes += upload + download
                }
            }
        }
        return buckets
    }

    private func drilldown(_ dimension: TrafficRankingDimension, targetID: String, name: String, range: TrafficStatisticsRange,
                           filter: TrafficOutboundFilter, now: Date, limit: Int) throws -> [TrafficDrilldownEntry] {
        try self.queue.sync {
            try self.maintainIfDue(now: now)
            let window = self.window(targetID: targetID, range: range, filter: filter, now: now)
            return try self.ranking(dimension, window: window, name: name, limit: limit).map(\.entry)
        }
    }

    private func ranking(_ dimension: TrafficRankingDimension, window: Window, name: String? = nil,
                         filterByPolicy: Bool = false, limit: Int) throws -> [(entry: TrafficDrilldownEntry, hits: Int64)] {
        guard limit > 0 else { return [] }
        let isApp = dimension == .apps
        let column = isApp ? "app_name" : dimension == .policies ? "policy" : "domain"
        let path = isApp ? "MAX(app_path)" : "''"
        let filterColumn = filterByPolicy ? "policy" : isApp ? "domain" : "app_name"
        let constraint = name == nil ? "" : " AND \(filterColumn) = ?"
        var bindings = window.bindings
        if let name { bindings.append(.text(name)) }
        bindings.append(.integer(Int64(limit)))
        return try self.withStatement("""
        SELECT \(column), \(path), SUM(upload), SUM(download),
            SUM(CASE WHEN outbound = 1 THEN upload + download ELSE 0 END),
            SUM(CASE WHEN outbound = 0 THEN upload + download ELSE 0 END), SUM(conn_hits)
        FROM traffic_usage_buckets WHERE \(window.sql)\(constraint)
        GROUP BY \(column) ORDER BY SUM(upload) + SUM(download) DESC, \(column) ASC LIMIT ?
        """) { statement in
            try self.bind(bindings, to: statement)
            var rows: [(TrafficDrilldownEntry, Int64)] = []
            while try self.nextRow(statement) {
                let entry = TrafficDrilldownEntry(name: self.text(statement, 0), path: self.text(statement, 1),
                    upload: sqlite3_column_int64(statement, 2), download: sqlite3_column_int64(statement, 3),
                    proxyBytes: sqlite3_column_int64(statement, 4), directBytes: sqlite3_column_int64(statement, 5))
                rows.append((entry, sqlite3_column_int64(statement, 6)))
            }
            return rows
        }
    }

    private struct DatabaseError: LocalizedError {
        let message: String
        var errorDescription: String? { self.message }
    }

    private func check(_ status: Int32, expecting: Int32 = SQLITE_OK) throws {
        guard status == expecting else {
            throw DatabaseError(message: String(cString: sqlite3_errmsg(self.database)))
        }
    }

    private func withStatement<T>(_ sql: String, _ operation: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        try self.check(sqlite3_prepare_v2(self.database, sql, -1, &statement, nil))
        guard let statement else { throw DatabaseError(message: "Missing SQLite statement") }
        defer { sqlite3_finalize(statement) }
        return try operation(statement)
    }

    private func bind(_ bindings: [Binding], to statement: OpaquePointer) throws {
        for (offset, binding) in bindings.enumerated() {
            let index = Int32(offset + 1)
            switch binding {
            case let .text(value):
                let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                try self.check(value.withCString { sqlite3_bind_text(statement, index, $0, Int32(value.utf8.count), copy) })
            case let .integer(value):
                try self.check(sqlite3_bind_int64(statement, index, value))
            }
        }
    }

    private func text(_ statement: OpaquePointer, _ index: Int32) -> String {
        guard let bytes = sqlite3_column_text(statement, index) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, index))), as: UTF8.self)
    }

    private func nextRow(_ statement: OpaquePointer) throws -> Bool {
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return false }
        try self.check(status, expecting: SQLITE_ROW)
        return true
    }

    private func done(_ statement: OpaquePointer) throws {
        try self.check(sqlite3_step(statement), expecting: SQLITE_DONE)
    }

    private func execute(_ sql: String, _ bindings: [Binding] = []) throws {
        if bindings.isEmpty {
            try self.check(sqlite3_exec(self.database, sql, nil, nil, nil))
        } else {
            try self.withStatement(sql) { statement in
                try self.bind(bindings, to: statement)
                try self.done(statement)
            }
        }
    }

    private func transaction<T>(begin: String = "BEGIN IMMEDIATE", _ operation: () throws -> T) throws -> T {
        try self.execute(begin)
        do {
            let value = try operation()
            try self.execute("COMMIT")
            return value
        } catch {
            try? self.execute("ROLLBACK")
            throw error
        }
    }
}
