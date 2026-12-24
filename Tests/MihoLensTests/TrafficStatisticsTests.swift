import Foundation
import SQLite3
import Testing

@testable import MihoLens

struct TrafficStatisticsTests {
    private let now = Date(timeIntervalSince1970: 1_794_787_200)

    private func withDatabase<T>(_ operation: (URL) async throws -> T) async rethrows -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("traffic-stats-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await operation(directory.appendingPathComponent("traffic-stats.sqlite"))
    }

    private func frame(_ connections: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["connections": connections])
    }

    private func connection(_ id: String, _ up: Int, _ down: Int, chains: [String] = ["HK", "GLOBAL"],
                            metadata: [String: String] = ["process": "curl", "host": "example.com"]) -> [String: Any] {
        ["id": id, "upload": up, "download": down, "chains": chains, "metadata": metadata]
    }

    private func calendar(_ zone: String = "Asia/Shanghai") throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return calendar
    }

    private func usage(_ date: Date, target: String = "local", app: String, path: String = "",
                       domain: String, outbound: TrafficOutboundKind, up: Int64, down: Int64) -> TrafficUsageEntry {
        TrafficUsageEntry(key: .init(targetID: target, bucketTimestamp: Int64(date.timeIntervalSince1970),
                                     appName: app, domain: domain, outbound: outbound),
                          appPath: path, upload: up, download: down, connHits: 1)
    }

    @Test func policyDrilldownCountsEachDeltaOnceEvenAcrossChains() async throws {
        try await withDatabase { url in
            let collector = TrafficStatisticsCollector(databaseURL: url)
            for (policy, bytes) in [("Work", 50), ("Media", 70)] {
                let frame = try self.frame([connection("a", bytes, 0, chains: ["Leaf", "Sub", policy]),
                                            connection("b", 25, 0, chains: ["Leaf", "Sub", "Work"])])
                collector.enqueue(frame, targetID: "local", now: now)
            }
            let report = try await collector.queryReport(targetID: "local", range: .day, filter: .all, now: now)
            #expect(report.totalUpload == 95)
            #expect(report.topPolicies.map(\.name) == ["Work", "Media"])
            #expect(report.topPolicies.map(\.upload) == [75, 20])
            for apps in [true, false] {
                let details = try await collector.queryDrilldown(targetID: "local", dimension: .policies, name: "Work",
                                                                range: .day, policyApps: apps, filter: .proxy, now: now)
                #expect(details.first?.name == (apps ? "curl" : "example.com"))
                #expect(details.first?.upload == 75)
            }
        }
    }

    @Test func legacyRowsRemainUnknownAfterMigrationAndRollup() async throws {
        try await withDatabase { url in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var db: OpaquePointer?
            try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
            let old = now.addingTimeInterval(-9 * 86400)
            let schema = """
            CREATE TABLE traffic_usage_buckets (target_id TEXT, granularity INTEGER, bucket_ts INTEGER,
                app_name TEXT, app_path TEXT, domain TEXT, outbound INTEGER, upload INTEGER, download INTEGER,
                conn_hits INTEGER, PRIMARY KEY(target_id,granularity,bucket_ts,app_name,domain,outbound)) WITHOUT ROWID;
            CREATE INDEX idx_traffic_target_gran_ts ON traffic_usage_buckets(target_id,granularity,bucket_ts);
            INSERT INTO traffic_usage_buckets VALUES ('local',0,\(Int64(old.timeIntervalSince1970)),'curl','','a.test',1,10,50,1);
            """
            let status = sqlite3_exec(db, schema, nil, nil, nil)
            sqlite3_close(db)
            try #require(status == SQLITE_OK)
            do {
                let store = try TrafficStatisticsStore(databaseURL: url, now: old)
                let key = TrafficUsageEntry.Key(targetID: "local", bucketTimestamp: Int64(old.timeIntervalSince1970),
                                                appName: "curl", domain: "a.test", outbound: .proxy, policy: "Work")
                try store.upsert(entries: [.init(key: key, appPath: "", upload: 8, download: 2, connHits: 1)], now: old)
            }
            let reopened = try TrafficStatisticsStore(databaseURL: url, now: now)
            let report = try reopened.queryReport(targetID: "local", range: .month, filter: .proxy, now: now)
            #expect(report.topPolicies.map(\.name) == ["", "Work"])
            #expect(report.topPolicies.map(\.totalBytes) == [60, 10])
            #expect(report.topApps.first?.totalBytes == 70)
        }
    }

    @Test func storeUses512KiBPageCacheAcrossMaintenanceAndQueries() async throws {
        try await self.withDatabase { url in
            let store = try TrafficStatisticsStore(databaseURL: url, now: self.now)
            #expect(try store.pageCacheSizeSetting() == -512)
            try store.runMaintenance(now: self.now)
            let report = try store.queryReport(targetID: "local", range: .day, filter: .all, now: self.now)
            #expect(report.totalUpload == 0 && report.totalDownload == 0)
            #expect(try store.pageCacheSizeSetting() == -512)
        }
    }

    @Test func differentialCountersAndDisappearingConnections() async throws {
        try await self.withDatabase { url in
            let collector = TrafficStatisticsCollector(databaseURL: url)
            for (up, down) in [(100, 200), (150, 280), (150, 280), (15, 310), (21, 5), (-4, -8), (3, 4)] {
                collector.enqueue(try self.frame([self.connection("one", up, down)]), targetID: "local", now: self.now)
            }
            collector.enqueue(Data("{}".utf8), targetID: "local", now: self.now)
            collector.enqueue(try self.frame([self.connection("one", 3, 4)]), targetID: "local", now: self.now)
            var report = try await collector.queryReport(targetID: "local", range: .day, filter: .all, now: self.now)
            #expect(report.totalUpload == 174 && report.totalDownload == 319)
            #expect(report.topApps.first?.connHits == 1)

            collector.enqueue(Data(#"{"connections":null}"#.utf8), targetID: "local", now: self.now)
            collector.enqueue(try self.frame([self.connection("one", 7, 9)]), targetID: "local", now: self.now)
            report = try await collector.queryReport(targetID: "local", range: .day, filter: .all, now: self.now)
            #expect(report.totalUpload == 181 && report.totalDownload == 328)
            #expect(report.topApps.first?.connHits == 2)
        }
    }

    @Test func fullPayloadAndOutboundAndMetadataNormalization() async throws {
        try await self.withDatabase { url in
            let collector = TrafficStatisticsCollector(databaseURL: url)
            var connections = (0..<150).map { self.connection("proxy-\($0)", 1, 2, chains: ["Node", "DIRECT"],
                metadata: ["host": " Example.COM \n", "sniffHost": "ignored", "process": " Chrome ", "processPath": " /Applications/Chrome "]) }
            connections.append(self.connection("direct", 10, 20, chains: ["DIRECT", "PROXY"],
                metadata: ["host": " \n", "sniffHost": " SNI.Test ", "destinationIP": "127.0.0.1", "processPath": "/usr/bin/curl"]))
            connections.append(self.connection("pass", 30, 40, chains: ["PASS"],
                metadata: ["destinationIP": " 2001:DB8::1 ", "process": "  "]))
            connections.append(self.connection("unknown", 1, 1, chains: [], metadata: [:]))
            for (index, rule) in ["REJECT", "REJECT-DROP"].enumerated() {
                connections.append(self.connection("reject-\(index)", 500, 500, chains: [rule, "Node"]))
            }
            let payload = try self.frame(connections)
            let uiSnapshot = try JSONDecoder().decode(ConnectionsSnapshot.self, from: payload)
            #expect(uiSnapshot.totalCount == 155 && uiSnapshot.connections.last?.id == "reject-1")
            collector.enqueue(payload, targetID: "local", now: self.now)
            collector.enqueue(payload, targetID: "local", now: self.now)
            let report = try await collector.queryReport(targetID: "local", range: .day, filter: .all, now: self.now)
            #expect(report.proxyTotal == 452 && report.directTotal == 100)
            #expect(report.topApps.map(\.appName) == ["Chrome", "", "curl"])
            #expect(report.topApps.first?.appPath == "/Applications/Chrome")
            #expect(report.topApps.first?.connHits == 150)
            #expect(report.topDomains.map(\.domain) == ["example.com", "2001:db8::1", "sni.test", ""])
        }
    }

    @Test func storeReopenRollupAndRetention() async throws {
        try await self.withDatabase { url in
            let calendar = try self.calendar()
            let openingDate = try #require(calendar.date(byAdding: .day, value: -91, to: self.now))
            let oldDate = try #require(calendar.date(byAdding: .day, value: -8, to: self.now))
            let partialDay = try #require(calendar.date(byAdding: .day, value: -7, to: self.now))
            let partialHour = TrafficStatisticsRange.day.bucketStart(for: partialDay, calendar: calendar)
            let oldDay = calendar.startOfDay(for: oldDate)
            let oldHour = oldDay.addingTimeInterval(3 * 3600)
            do {
                let first = try TrafficStatisticsStore(databaseURL: url, now: openingDate, calendar: calendar)
                try first.upsert(entries: [
                    self.usage(openingDate, app: "Expired", domain: "expired.test", outbound: .proxy, up: 500, down: 2),
                    self.usage(oldHour, app: "A", path: "/usr/bin/A", domain: "a.test", outbound: .proxy, up: 12, down: 20),
                    self.usage(oldHour.addingTimeInterval(3600), app: "A", domain: "a.test", outbound: .proxy, up: 18, down: 30),
                    self.usage(partialHour.addingTimeInterval(-3600), app: "A", domain: "split.test", outbound: .direct, up: 8, down: 2),
                    self.usage(partialHour, app: "A", domain: "split.test", outbound: .direct, up: 12, down: 4),
                    self.usage(self.now, app: "A", domain: "a.test", outbound: .direct, up: 5, down: 7),
                    self.usage(self.now, target: "remote:B", app: "A", domain: "a.test", outbound: .proxy, up: 2, down: 4),
                ], now: openingDate)
            }
            let reopened = try TrafficStatisticsStore(databaseURL: url, now: self.now, calendar: calendar)
            let ts = Int64(oldDay.timeIntervalSince1970)
            #expect(try self.count(in: url, where: "granularity = 1 AND bucket_ts = \(ts) AND upload = 30 AND download = 50 AND conn_hits = 2") == 1)
            #expect(try self.count(in: url, where: "granularity = 0 AND bucket_ts < \(Int64(partialHour.timeIntervalSince1970))") == 0)
            #expect(try self.count(in: url, where: "app_name = 'Expired'") == 0)
            try reopened.runMaintenance(now: self.now)
            let report = try reopened.queryReport(targetID: "local", range: .month, filter: .all, now: self.now)
            #expect(report.totalUpload == 55 && report.totalDownload == 63)
            #expect(report.topApps.first?.appPath == "/usr/bin/A" && report.topApps.first?.connHits == 5)
            #expect(report.series.first { $0.timestamp == oldDay }?.proxyBytes == 80)
            #expect(report.series.first { $0.timestamp == calendar.startOfDay(for: partialDay) }?.directBytes == 26)
            let later = try #require(calendar.date(byAdding: .day, value: 1, to: self.now))
            _ = try reopened.queryReport(targetID: "local", range: .month, filter: .all, now: later)
            #expect(try self.count(in: url, where: "granularity = 1 AND domain = 'split.test' AND upload = 20 AND conn_hits = 2") == 1)
            try reopened.clear(targetID: "local")
            #expect(try self.count(in: url, where: "target_id = 'local'") == 0)
            #expect(try reopened.queryReport(targetID: "remote:B", range: .day, filter: .all, now: later).proxyTotal == 0)
            #expect(try reopened.queryReport(targetID: "remote:B", range: .week, filter: .all, now: later).proxyTotal == 6)
        }
    }

    @Test func reportWindowsOutboundRankingAndBothDrilldowns() async throws {
        try await self.withDatabase { url in
            let calendar = try self.calendar("Asia/Kathmandu")
            let now = self.now.addingTimeInterval(1800)
            let hour = TrafficStatisticsRange.day.bucketStart(for: now, calendar: calendar)
            let store = try TrafficStatisticsStore(databaseURL: url, now: now, calendar: calendar)
            try store.upsert(entries: [
                self.usage(hour, app: "A's App", path: "/Applications/A", domain: "common.test", outbound: .proxy, up: 10, down: 50),
                self.usage(hour, app: "A's App", domain: "other.test", outbound: .direct, up: 10, down: 30),
                self.usage(hour, app: "B", domain: "common.test", outbound: .direct, up: 4, down: 16),
                self.usage(hour.addingTimeInterval(-48 * 3600), app: "C", domain: "week.test", outbound: .proxy, up: 5, down: 1),
                self.usage(hour.addingTimeInterval(-200 * 3600), app: "D", domain: "month.test", outbound: .proxy, up: 4, down: 1),
            ], now: now)
            for (range, count, upload, download) in [(TrafficStatisticsRange.day, 24, 24, 96), (.week, 7, 29, 97), (.month, 30, 33, 98)] {
                let report = try store.queryReport(targetID: "local", range: range, filter: .all, now: now)
                #expect(report.series.count == count && report.series.first?.upload == 0)
                #expect(report.totalUpload == upload && report.totalDownload == download)
                #expect(report.topApps.map(\.appName).prefix(2) == ["A's App", "B"])
                #expect(report.topDomains.map(\.domain).prefix(2) == ["common.test", "other.test"])
            }
            let proxy = try store.queryReport(targetID: "local", range: .day, filter: .proxy, now: now)
            let direct = try store.queryReport(targetID: "local", range: .day, filter: .direct, now: now)
            #expect(proxy.proxyTotal == 60 && proxy.directTotal == 0 && proxy.topApps.map(\.appName) == ["A's App"])
            #expect(direct.proxyTotal == 0 && direct.directTotal == 60 && direct.topDomains.map(\.domain) == ["other.test", "common.test"])
            let domains = try store.queryDomainsForApp(targetID: "local", appName: "A's App", range: .day, filter: .all, now: now, limit: 1)
            #expect(domains.map(\.name) == ["common.test"] && domains.first?.proxyBytes == 60)
            let apps = try store.queryAppsForDomain(targetID: "local", domain: "common.test", range: .day, filter: .direct, now: now)
            #expect(apps.map(\.name) == ["B"] && apps.first?.directBytes == 20)
            #expect(try store.queryAppsForDomain(targetID: "local", domain: "common.test", range: .day, filter: .all, now: now).first?.path == "/Applications/A")
        }
    }

    @Test func fractionalDSTKeepsBothSidesOfTheClockChange() async throws {
        try await self.withDatabase { url in
            let calendar = try self.calendar("Australia/Lord_Howe")
            let formatter = ISO8601DateFormatter()
            let start = try #require(formatter.date(from: "2026-10-03T15:20:00Z"))
            let now = start.addingTimeInterval(6 * 3600)
            let collector = TrafficStatisticsCollector(databaseURL: url, calendar: calendar)
            collector.enqueue(try self.frame([self.connection("before", 3, 40)]), targetID: "local", now: start)
            collector.enqueue(try self.frame([self.connection("after", 8, 20)]), targetID: "local", now: start.addingTimeInterval(15 * 60))
            let report = try await collector.queryReport(targetID: "local", range: .day, filter: .all, now: now)
            #expect(Set(report.series.map(\.timestamp)).count == 24)
            #expect(report.series.filter { $0.upload > 0 }.map(\.upload) == [3, 8])
            #expect(report.totalDownload == 60)
        }
    }

    @Test func clearPreservesInFlightBaselineAndTargetSwitchFlushes() async throws {
        try await self.withDatabase { url in
            let now = Date()
            let collector = TrafficStatisticsCollector(databaseURL: url)
            let initial = try self.frame([self.connection("one", 50, 60)])
            collector.enqueue(initial, targetID: "remote:A", now: now)
            collector.enqueue(initial, targetID: "local", now: now)
            try await collector.clear(targetID: "local")
            collector.enqueue(initial, targetID: "local", now: now)
            collector.enqueue(try self.frame([self.connection("one", 53, 66)]), targetID: "local", now: now)
            collector.flushSynchronously()
            let store = try TrafficStatisticsStore(databaseURL: url, now: now)
            let local = try store.queryReport(targetID: "local", range: .day, filter: .all, now: now)
            #expect(local.totalUpload == 3 && local.totalDownload == 6 && local.topApps.first?.connHits == 0)
            #expect(try store.queryReport(targetID: "remote:A", range: .day, filter: .all, now: now).proxyTotal == 110)
            collector.enqueue(initial, targetID: "local", now: now)
            let afterReset = try await collector.queryReport(targetID: "local", range: .day, filter: .all, now: now)
            #expect(afterReset.proxyTotal == 119 && afterReset.topApps.first?.connHits == 1)
        }
    }

    @Test(arguments: [true, false])
    func automaticFlushByThresholdOrTime(threshold: Bool) async throws {
        try await self.withDatabase { url in
            let now = Date()
            let collector = TrafficStatisticsCollector(databaseURL: url, flushInterval: threshold ? 3600 : 0.05)
            let count = threshold ? 200 : 1
            collector.enqueue(try self.frame((0..<count).map { self.connection("\($0)", 1, $0,
                metadata: ["process": "App\($0)", "host": "\($0).test"]) }), targetID: "local", now: now)
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while ContinuousClock.now < deadline {
                if let countOnDisk = try? self.count(in: url, where: "1"), countOnDisk == count { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(try self.count(in: url, where: "1") == count)
            let report = try await collector.queryReport(targetID: "local", range: .day, filter: .all, now: now)
            #expect(report.topApps.count == min(50, count) && report.topDomains.count == min(50, count))
            #expect(report.topApps.first?.totalBytes == Int64(count))
        }
    }

    @MainActor @Test func panelGuardAndForegroundAndBackgroundPolicies() async throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        #expect(model.trafficStatisticsEnabled && !model.hasPresentedSheetContext)
        model.showsTrafficStatistics = true
        #expect(model.hasPresentedSheetContext)
        model.clearProxyPresentation()
        #expect(!model.showsTrafficStatistics && !model.hasPresentedSheetContext)
        for enabled in [true, false] {
            model.trafficStatisticsEnabled = enabled
            for tab in RootTab.allCases {
                let hidden = model.desiredDataAcquisitionPolicy(panelPresented: false, activeTab: tab)
                let shown = model.desiredDataAcquisitionPolicy(panelPresented: true, activeTab: tab)
                let foreground = tab == .proxy || tab == .connections
                #expect(hidden.enableConnectionsStream == enabled)
                #expect(hidden.connectionsIntervalMilliseconds == (enabled ? 2500 : nil))
                #expect(shown.enableConnectionsStream == (foreground || enabled))
                #expect(shown.connectionsIntervalMilliseconds == (foreground ? 1000 : (enabled ? 2500 : nil)))
            }
        }
        #expect(environment.defaults.object(forKey: "miholens.traffic_statistics.enabled") as? Bool == false)
        let payload = try self.frame([self.connection("one", 1, 2)])
        model.trafficStatisticsEnabled = true
        await model.handleConnectionsPayload(payload, targetID: model.currentTrafficStatsTargetID)
        while model.acquisition.decoding { await Task.yield() }
        #expect(model.connectionsStore.connections.isEmpty && model.connectionsStore.connectionsCount == 0)
        let report = try await model.trafficStatisticsCollector.queryReport(targetID: "local", range: .day, filter: .all)
        #expect(report.proxyTotal == 0)
        let next = try frame([connection("one", 2, 4)])
        await model.handleConnectionsPayload(next, targetID: model.currentTrafficStatsTargetID)
        let delta = try await model.trafficStatisticsCollector.queryReport(targetID: "local", range: .day, filter: .all)
        #expect(delta.proxyTotal == 3)
        model.isPanelPresented = true
        model.activeMenuTab = .logs
        await model.handleConnectionsPayload(payload, targetID: model.currentTrafficStatsTargetID)
        while model.acquisition.decoding { await Task.yield() }
        #expect(model.connectionsStore.connectionsCount == 0)
        model.activeMenuTab = .connections
        await model.handleConnectionsPayload(payload, targetID: model.currentTrafficStatsTargetID)
        while model.acquisition.decoding { await Task.yield() }
        #expect(model.connectionsStore.connectionsCount == 1)

        let machine = RemoteMachine(name: "Test", host: "127.0.0.1", port: 1)
        model.remoteMachineStore.addMachine(machine)
        model.remoteMachineStore.selectTarget(.remote(machine))
        #expect(model.currentTrafficStatsTargetID == "remote:\(machine.id.uuidString)")
    }

    private func count(in databaseURL: URL, where condition: String) throws -> Int {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let open = sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY, nil)
        guard open == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let prepare = sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM traffic_usage_buckets WHERE \(condition)", -1, &statement, nil)
        guard prepare == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW else { throw CocoaError(.fileReadCorruptFile) }
        return Int(sqlite3_column_int64(statement, 0))
    }
}

extension TrafficStatisticsTests {
    @Test func resumedTargetUsesConnectionStartAndRebasesAfterPauseOrExpiry() async throws {
        try await withDatabase { url in
            let collector = TrafficStatisticsCollector(databaseURL: url)
            let time = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
            func record(_ target: String, _ bytes: Int, start: String = "first", offset: TimeInterval = 0) throws {
                var value = connection("same-id", bytes, 0)
                value["start"] = start
                collector.enqueue(try frame([value]), targetID: target, now: time.addingTimeInterval(offset))
            }
            try record("A", 100)
            collector.switchTarget()
            try record("B", 500)
            collector.switchTarget()
            try record("A", 125)
            try record("A", 200, start: "second")
            let first = try await collector.queryReport(targetID: "A", range: .day, filter: .all, now: time)
            #expect(first.totalUpload == 325 && first.topApps.first?.connHits == 2)
            collector.pause(targetID: "A")
            try record("A", 800)
            try record("A", 805)
            try record("B", 600)
            try record("A", 1000, offset: 3601)
            try record("A", 1010, offset: 3602)
            let later = time.addingTimeInterval(3602)
            let resumed = try await collector.queryReport(targetID: "A", range: .day, filter: .all, now: later)
            let other = try await collector.queryReport(targetID: "B", range: .day, filter: .all, now: later)
            #expect(resumed.totalUpload == 340 && other.totalUpload == 500)
        }
    }

    @MainActor @Test(arguments: [120, 1000, 5000])
    func sharedFramePreservesAllIDsAndPausedRows(count: Int) async throws {
        let env = try NativeRuleTestEnvironment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        model.isPanelPresented = true
        model.activeMenuTab = .connections
        let payload = try frame((0..<count).map { connection("id-\($0)", $0, 1) })
        await model.handleConnectionsPayload(payload, targetID: "local")
        while model.acquisition.decoding { await Task.yield() }
        let live = model.connectionsStore.connections
        #expect(live.count == count)
        let report = try await model.trafficStatisticsCollector.queryReport(targetID: "local", range: .day, filter: .all)
        #expect(report.proxyTotal == Int64(count * (count + 1) / 2))
        let list = ConnectionsViewModel()
        list.sortOption = .uploadDesc
        list.filterText = "id-"
        list.togglePause(currentConnections: live)
        await list.updateVisibleConnections(from: live) { $0.id }.value
        #expect(list.filteredActiveIDs.count == count && list.visibleRows.count == 120)
        #expect(list.visibleRows.first?.id == "id-\(count - 1)")
        await list.updateVisibleConnections(from: Array(live.prefix(1))) { _ in
            Issue.record("Paused filters ran again")
            return ""
        }.value
        #expect(list.filteredActiveIDs == ["id-0"] && list.visibleRows.count == 120)
    }
}
