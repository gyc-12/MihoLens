import Foundation
import Testing
import Yams

@testable import MihoLens

struct BatchIPQualityTests {
    @Test func purityTierSplitsFourBandsAccurately() {
        #expect(NodeIPPurityTier.from(score: nil) == .unknown)
        #expect(NodeIPPurityTier.from(score: -1) == .unknown)
        #expect(NodeIPPurityTier.from(score: 101) == .unknown)
        #expect(NodeIPPurityTier.from(score: 0) == .veryClean)
        #expect(NodeIPPurityTier.from(score: 15) == .veryClean)
        #expect(NodeIPPurityTier.from(score: 16) == .low)
        #expect(NodeIPPurityTier.from(score: 39) == .low)
        #expect(NodeIPPurityTier.from(score: 40) == .moderate)
        #expect(NodeIPPurityTier.from(score: 69) == .moderate)
        #expect(NodeIPPurityTier.from(score: 70) == .high)
        #expect(NodeIPPurityTier.from(score: 100) == .high)
        #expect(NodeIPPurityTier.veryClean.isLowRisk && NodeIPPurityTier.low.isLowRisk)
        #expect(!NodeIPPurityTier.moderate.isLowRisk && NodeIPPurityTier.moderate.isElevatedOrHighRisk)
        #expect(NodeIPPurityTier.high.isElevatedOrHighRisk)
        #expect(!NodeIPPurityTier.unknown.isLowRisk && !NodeIPPurityTier.unknown.isElevatedOrHighRisk)
    }

    @Test func parseIPPureAndIPQueryHandleFieldsAndRejectInvalidPayloads() throws {
        let pureNative = try #require(BatchIPQualityProbe.parseIPPure(Data(
            #"{"ip":"192.0.2.10","asn":2527,"asOrganization":"Sony Network Communications Inc.","country":"Japan","countryCode":"JP","region":"Tokyo","city":"Tokyo","fraudScore":12,"isResidential":true,"isBroadcast":false}"#.utf8)))
        #expect(pureNative.primaryIP == "192.0.2.10")
        #expect(pureNative.ipv4 == "192.0.2.10" && pureNative.ipv6 == nil)
        #expect(pureNative.countryCode == "JP" && pureNative.city == "Tokyo")
        #expect(pureNative.asnNumber == "AS2527" && pureNative.asnOrg == "Sony Network Communications Inc.")
        #expect(pureNative.fraudScore == 12 && pureNative.purityTier == .veryClean)
        #expect(pureNative.ipType == .residential && pureNative.ipOrigin == .native(country: "JP"))
        #expect(pureNative.riskFlags.isEmpty && pureNative.source == .ipPure)

        let pureBroadcast = try #require(BatchIPQualityProbe.parseIPPure(Data(
            #"{"ip":"198.51.100.7","asn":13335,"asOrganization":"Cloudflare, Inc.","countryCode":"SG","fraudScore":74.6,"isResidential":false,"isBroadcast":true}"#.utf8)))
        #expect(pureBroadcast.fraudScore == 75 && pureBroadcast.purityTier == .high)
        #expect(pureBroadcast.ipType == .hosting && pureBroadcast.riskFlags == [.datacenter])
        #expect(pureBroadcast.ipOrigin == .broadcast(asnCountry: nil, locationCountry: "SG"))

        // Reject missing quality fields, error payloads, invalid IP, or boolean-typed score.
        #expect(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.10"}"#.utf8)) == nil)
        #expect(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"not-an-ip","fraudScore":10}"#.utf8)) == nil)
        #expect(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.10","error":"rate limited","fraudScore":10}"#.utf8)) == nil)
        #expect(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.10","fraudScore":true}"#.utf8)) == nil)

        let queryReport = try #require(BatchIPQualityProbe.parseIPQuery(Data(
            #"{"ip":"203.0.113.5","isp":{"asn":"AS24940","org":"Hetzner Online GmbH"},"location":{"country":"Germany","country_code":"DE","city":"Falkenstein"},"risk":{"is_mobile":false,"is_vpn":true,"is_tor":false,"is_proxy":true,"is_datacenter":true,"risk_score":45}}"#.utf8),
            fallbackReason: .rateLimited))
        #expect(queryReport.primaryIP == "203.0.113.5" && queryReport.countryCode == "DE")
        #expect(queryReport.asnNumber == "AS24940" && queryReport.fraudScore == 45 && queryReport.purityTier == .moderate)
        #expect(queryReport.ipType == .hosting && queryReport.ipOrigin == .unknown)
        #expect(Set(queryReport.riskFlags) == [.vpn, .proxy, .datacenter])
        #expect(queryReport.source == .ipQuery && queryReport.fallbackReason == .rateLimited)
    }

    @Test func invalidExternalScoresStayUnknownWithoutTrapping() throws {
        for score in ["1e100", "-1e100", "-1", "-0.1", "100.01", "101", "true", "\"7\"", "null"] {
            let pureData = Data("""
                {"ip":"192.0.2.80","isResidential":true,"fraudScore":\(score)}
                """.utf8)
            let pure = try #require(BatchIPQualityProbe.parseIPPure(pureData))
            #expect(pure.fraudScore == nil && pure.purityTier == .unknown)
            let queryData = Data("""
                {"ip":"192.0.2.80","risk":{"risk_score":\(score)}}
                """.utf8)
            let query = try #require(BatchIPQualityProbe.parseIPQuery(queryData))
            #expect(query.fraudScore == nil && query.purityTier == .unknown)
        }
    }

    @Test func IPQueryNonDatacenterDoesNotInventResidentialEvidence() throws {
        let mobile = try #require(BatchIPQualityProbe.parseIPQuery(Data(
            #"{"ip":"192.0.2.70","risk":{"is_mobile":true,"is_datacenter":false,"risk_score":4}}"#.utf8)))
        #expect(mobile.ipType == .mobile)
        #expect(!BatchIPQualityFilter.residential.matches(.completed(report: mobile, elapsedMs: 1)))
        let missing = try #require(BatchIPQualityProbe.parseIPQuery(Data(
            #"{"ip":"192.0.2.70","isp":{"org":"Example enterprise"},"risk":{"risk_score":4}}"#.utf8)))
        #expect(missing.ipType == .unknown)
        let hosting = try #require(BatchIPQualityProbe.parseIPQuery(Data(
            #"{"ip":"192.0.2.70","risk":{"is_datacenter":true,"risk_score":4}}"#.utf8)))
        #expect(hosting.ipType == .hosting && hosting.riskFlags.contains(.datacenter))
    }

    @Test func IPv6TextVariantsShareCacheAndExitCount() async throws {
        let expanded = "2001:0DB8:0000:0000:0000:0000:0000:000A"
        let compressed = "2001:db8::a"
        let primary = try #require(BatchIPQualityProbe.parseIPPure(Data("""
            {"ip":"\(expanded)","isResidential":true,"fraudScore":10}
            """.utf8)))
        let fallback = try #require(BatchIPQualityProbe.parseIPQuery(Data("""
            {"ip":"\(compressed)","risk":{"risk_score":10}}
            """.utf8), fallbackReason: .blocked))
        #expect(primary.primaryIP == compressed && primary.ipv6 == compressed)
        #expect(fallback.primaryIP == compressed)
        #expect(BatchIPQualityProbe.parseEchoIP(Data(expanded.utf8)) == compressed)
        let cache = BatchIPQualityCache()
        await cache.store(primary)
        #expect(await cache.cachedReport(for: expanded)?.fraudScore == 10)
        #expect(await cache.cachedReport(for: compressed)?.source == .ipPure)
        let items = [BatchIPQualityNodeItem(nodeName: "A", orderIndex: 0, status: .completed(report: primary, elapsedMs: 1)),
                     BatchIPQualityNodeItem(nodeName: "B", orderIndex: 1, status: .completed(report: fallback, elapsedMs: 1))]
        #expect(BatchIPQualityCandidateBuilder.sharedIPCounts(from: items) == [compressed: 2])
    }

    @Test func resultsCannotMixIPv6SettingsOrChangedDependencyRoutes() {
        let original = [
            ProxyGroup(name: "Nested", type: "Selector", now: "B", all: ["A", "B"]),
            ProxyGroup(name: "Outer", type: "Selector", now: "Nested", all: ["Nested"]),
            ProxyGroup(name: "Unrelated", type: "Selector", now: "C", all: ["C", "D"]),
        ]
        let dialers = ["DialerNode": "Nested"]
        let nodes = ["Outer", "DialerNode", "DirectNode"]
        let scope = BatchIPQualityResultScope.capture(includeIPv6: true, nodes: nodes, groups: original, dialers: dialers)
        #expect(scope.selectedRoutes == ["Outer": "Nested", "Nested": "B"])
        #expect(scope.matchesRuntimeSelections(Dictionary(uniqueKeysWithValues: original.map { ($0.name, $0) })))
        #expect(scope != BatchIPQualityResultScope.capture(includeIPv6: false, nodes: nodes, groups: original, dialers: dialers))
        var changed = original
        changed[2] = ProxyGroup(name: "Unrelated", type: "Selector", now: "D", all: ["C", "D"])
        #expect(scope == BatchIPQualityResultScope.capture(includeIPv6: true, nodes: nodes, groups: changed, dialers: dialers))
        changed[0] = ProxyGroup(name: "Nested", type: "Selector", now: "A", all: ["A", "B"])
        #expect(scope != BatchIPQualityResultScope.capture(includeIPv6: true, nodes: nodes, groups: changed, dialers: dialers))
        #expect(!scope.matchesRuntimeSelections(Dictionary(uniqueKeysWithValues: changed.map { ($0.name, $0) })))
        #expect(IsolatedBatchProbeRunner.expectedRoute(from: "Outer",
            selections: ["Outer": "Nested", "Nested": "B"], observed: [:]) == scope.selectedRoutes)
    }

    @Test func isolatedConfigurationPreservesProviderSelectedMember() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ipq-provider-selection-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = """
        proxy-providers:
          Provider:
            type: inline
            payload:
              - {name: A, type: direct}
              - {name: B, type: direct}
        proxy-groups:
          - {name: Nested, type: select, use: [Provider]}
          - {name: Outer, type: select, proxies: [Nested]}
        rules: ['MATCH,Outer']
        """
        let prepared = try IsolatedBatchProbeRunner.buildProbeConfig(configData: Data(fixture.utf8),
            home: directory, tempDirectory: directory, selectedNodes: ["Nested": "B", "Outer": "Nested"],
            workerCount: 1, secret: "fixture")
        let parsed = try #require(try Yams.compose(yaml: prepared.yaml))
        let groups = try #require(parsed["proxy-groups"]?.array())
        let nested = try #require(groups.first { $0["name"]?.string == "Nested" })
        #expect(nested["default-selected"]?.string == "B")
        #expect(nested["use"]?.array().compactMap(\.string) == ["Provider"])
        #expect(nested["proxies"] == nil)
        #expect(prepared.selectedSelectors == ["Nested": "B", "Outer": "Nested"])
    }

    @Test func restorationUsesOnlyTheIsolatedSelectorAndRejectsAnIgnoredSelection() async throws {
        actor Fixture {
            var current = "A"
            var writes: [String] = []
            let ignoresWrite: Bool
            init(ignoresWrite: Bool = false) { self.ignoresWrite = ignoresWrite }
            func response() -> Data {
                Data("""
                    {"proxies":{"Nested":{"name":"Nested","type":"Selector","now":"\(current)","all":["A","B"]}}}
                    """.utf8)
            }
            func write(_ name: String, _ target: String) throws {
                guard name == "Nested" else { throw APIError.invalidURL }
                self.writes.append(target)
                if !self.ignoresWrite { self.current = target }
            }
        }
        struct Controller: MihomoAPITransporting {
            let fixture: Fixture
            func request<T: Decodable>(_ endpoint: Endpoint) async throws -> T {
                guard case .proxies = endpoint else { throw APIError.invalidURL }
                return try JSONDecoder().decode(T.self, from: await self.fixture.response())
            }
            func requestNoResponse(_ endpoint: Endpoint) async throws {
                guard case let .switchProxy(group, target) = endpoint else { throw APIError.invalidURL }
                try await self.fixture.write(group, target)
            }
        }
        let working = Fixture()
        let restored = try await IsolatedBatchProbeRunner.restoreSelectedSelectors(["Nested": "B"], client: Controller(fixture: working))
        #expect(restored["Nested"]?.now == "B")
        #expect(await working.writes == ["B"])
        let ignored = Fixture(ignoresWrite: true)
        await #expect(throws: BatchAIUnlockError.routeSelectionMismatch) {
            try await IsolatedBatchProbeRunner.restoreSelectedSelectors(["Nested": "B"], client: Controller(fixture: ignored))
        }
        #expect(await ignored.writes == ["B"])
    }

    @Test func mixedReportRetainsActualScoreSourceAndCurrentFallbackContext() async throws {
        let pure = try #require(BatchIPQualityProbe.parseIPPure(Data(
            #"{"ip":"192.0.2.50","isResidential":true}"#.utf8)))
        let query = try #require(BatchIPQualityProbe.parseIPQuery(Data(
            #"{"ip":"192.0.2.50","risk":{"is_datacenter":false,"risk_score":25}}"#.utf8), fallbackReason: .blocked))
        let merged = pure.merged(withFallback: query).withCacheLookup(.ipQuery, primaryFailure: .blocked)
        #expect(merged.source == .ipPure && merged.actualScoreSource == .ipQuery)
        #expect(merged.fraudScore == 25 && merged.fallbackReason == .blocked && merged.cacheLookup == .ipQuery)
        let cache = BatchIPQualityCache()
        await cache.store(merged)
        let cached = try #require(await cache.cachedReport(for: "192.0.2.50"))
        #expect(cached.actualScoreSource == .ipQuery && cached.fallbackReason == nil && cached.cacheLookup == nil)
        let current = cached.withCacheLookup(.ipv4Echo, primaryFailure: .rateLimited, secondaryFailure: .timeout)
        #expect(current.fallbackReason == .rateLimited && current.secondaryFailure == .timeout && current.cacheLookup == .ipv4Echo)
    }

    @Test func concurrencyDefaultsAndBounds() throws {
        #expect(BatchIPQualityProbe.defaultConcurrency == 4)
        #expect(BatchIPQualityProbe.maxConcurrency == 8)
        let dir = FileManager.default.temporaryDirectory
        for (requested, expected) in [(0, 1), (6, 6), (20, 8)] {
            let config = try IsolatedBatchProbeRunner.buildProbeConfig(
                configData: Data("proxies: [{name: A, type: direct}]".utf8), home: dir, tempDirectory: dir,
                selectedNodes: [:], workerCount: requested, secret: "test", forceIPv6: false)
            #expect(config.workerSpecs.count == expected)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func actualNestedProviderSelectionIsVerifiedBeforeTheProbe() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ipq-verified-route-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Data("""
        proxy-providers:
          Provider:
            type: inline
            payload:
              - {name: A, type: direct}
              - {name: B, type: direct}
        proxy-groups:
          - {name: Nested, type: select, use: [Provider]}
          - {name: Outer, type: select, proxies: [Nested]}
        rules: ['MATCH,Outer']
        """.utf8)
        let probe = BatchIPQualityProbe(binary: binary, home: directory)
        actor Recorder {
            var calls = 0
            var success = 0
            func called() { self.calls += 1 }
            func event(_ event: BatchIPQualityEvent) {
                if case .nodeCompleted("Outer", .succeeded, _) = event { self.success += 1 }
            }
        }
        let accepted = Recorder()
        try await probe.run(configData: fixture, nodes: ["Outer"], selectedNodes: ["Outer": "Nested", "Nested": "B"],
            includeIPv6: false, stabilityIntervalMilliseconds: 0, fetch: { _, target, _ in
                if target == BatchIPQualityProbe.ipv4EchoURL || target == BatchIPQualityProbe.ipPureURL {
                    await accepted.called()
                }
                if target == BatchIPQualityProbe.ipv4EchoURL {
                    return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json",
                        html: #"{"ip":"192.0.2.80"}"#)
                }
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json",
                    html: #"{"ip":"192.0.2.80","isResidential":true,"fraudScore":5}"#)
            }, pageFetch: { _, _ in
                throw URLError(.cannotConnectToHost)
            }, onEvent: { await accepted.event($0) })
        // 1 ipify + 1 IPPure + 3 stability ipv4 echo samples.
        #expect(await accepted.calls == 5)
        #expect(await accepted.success == 1)

        let rejected = Recorder()
        await #expect(throws: BatchAIUnlockError.routeSelectionMismatch) {
            try await probe.run(configData: fixture, nodes: ["Outer"],
                selectedNodes: ["Outer": "Nested", "Nested": "Missing"], includeIPv6: false,
                stabilityIntervalMilliseconds: 0,
                fetch: { _, _, _ in
                    await rejected.called()
                    throw URLError(.badURL)
                }, pageFetch: { _, _ in
                    throw URLError(.badURL)
                }, onEvent: { await rejected.event($0) })
        }
        #expect(await rejected.calls == 0)
        #expect(await rejected.success == 0)
    }

    @Test func checkNodeUsesIPPureAndOptionalIPv6WithoutExtraCalls() async throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:59100"))
        actor Recorder {
            var targets: [(String, Int)] = []
            func add(_ url: String, _ timeout: Int) { self.targets.append((url, timeout)) }
        }

        let withV6Recorder = Recorder()
        let withV6 = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: true) { usedProxy, target, timeout in
            #expect(usedProxy == proxy)
            await withV6Recorder.add(target, timeout)
            switch target {
            case BatchIPQualityProbe.ipPureURL:
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"192.0.2.1","asn":2527,"asOrganization":"Sony","countryCode":"JP","fraudScore":8,"isResidential":true,"isBroadcast":false}"#)
            case BatchIPQualityProbe.ipv4EchoURL:
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"192.0.2.1"}"#)
            case BatchIPQualityProbe.ipv6EchoURL:
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"2001:db8::1"}"#)
            default:
                Issue.record("Unexpected target: \(target)")
                throw URLError(.badURL)
            }
        }
        guard case let .succeeded(report) = withV6 else {
            Issue.record("Expected succeeded report")
            return
        }
        #expect(report.primaryIP == "192.0.2.1")
        #expect(report.ipv4 == "192.0.2.1")
        #expect(report.ipv6 == "2001:db8::1")
        #expect(report.alternateEgressIP == nil)
        #expect(report.source == .ipPure && report.purityTier == .veryClean)
        let calledWithV6 = await withV6Recorder.targets
        #expect(Set(calledWithV6.map(\.0)) == [
            BatchIPQualityProbe.ipPureURL,
            BatchIPQualityProbe.ipv4EchoURL,
            BatchIPQualityProbe.ipv6EchoURL,
        ])
        #expect(calledWithV6.first(where: { $0.0 == BatchIPQualityProbe.ipv6EchoURL })?.1 == BatchIPQualityProbe.ipEchoTimeoutSeconds)

        let noV6Recorder = Recorder()
        let withoutV6 = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: false) { _, target, timeout in
            await noV6Recorder.add(target, timeout)
            if target == BatchIPQualityProbe.ipv4EchoURL {
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"192.0.2.2"}"#)
            }
            return GeminiPage(
                url: URL(string: target)!,
                status: 200,
                contentType: "application/json",
                html: #"{"ip":"192.0.2.2","countryCode":"US","fraudScore":25,"isResidential":false,"isBroadcast":false}"#)
        }
        guard case let .succeeded(v4Only) = withoutV6 else {
            Issue.record("Expected IPv4-only succeeded report")
            return
        }
        #expect(v4Only.ipv4 == "192.0.2.2" && v4Only.ipv6 == nil)
        #expect(Set((await noV6Recorder.targets).map(\.0)) == [BatchIPQualityProbe.ipPureURL, BatchIPQualityProbe.ipv4EchoURL])
    }

    @Test func checkNodeDetectsResidentialSplitEgressAndQueriesLandingIP() async throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:59105"))
        let cache = BatchIPQualityCache()
        actor URLRecorder {
            var urls: [String] = []
            func add(_ url: String) { self.urls.append(url) }
        }
        let recorder = URLRecorder()

        // Node 1 (like 799 US-slow): api.ipify.org returns residential IP, while my.ippure.com exits via Cloudflare WARP.
        let splitNode = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: false, cache: cache) { _, target, _ in
            await recorder.add(target)
            switch target {
            case BatchIPQualityProbe.ipv4EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"72.226.98.90"}"#)
            case BatchIPQualityProbe.ipPureURL:
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"104.28.192.153","asn":13335,"asOrganization":"Cloudflare, Inc.","countryCode":"US","fraudScore":51,"isResidential":false,"isBroadcast":false}"#)
            case BatchIPQualityProbe.ipQueryURL(for: "72.226.98.90"):
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"72.226.98.90","isp":{"asn":"AS12271","org":"Charter Communications Inc"},"location":{"country":"United States","country_code":"US","city":"New York"},"risk":{"is_mobile":false,"is_vpn":false,"is_tor":false,"is_proxy":false,"is_datacenter":false,"risk_score":0}}"#)
            case BatchIPQualityProbe.ipWhoIsURL(for: "72.226.98.90"):
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"72.226.98.90","success":true,"connection":{"asn":12271,"org":"Charter Communications Inc","type":"isp"}}"#)
            default:
                Issue.record("Unexpected target: \(target)")
                throw URLError(.badURL)
            }
        }
        guard case let .succeeded(splitReport) = splitNode else {
            Issue.record("Split-egress node should resolve via IPQuery for landing IP")
            return
        }
        #expect(splitReport.primaryIP == "72.226.98.90" && splitReport.ipv4 == "72.226.98.90")
        #expect(splitReport.alternateEgressIP == "104.28.192.153")
        #expect(splitReport.asnNumber == "AS12271" && splitReport.asnOrg == "Charter Communications Inc")
        #expect(splitReport.fraudScore == 0 && splitReport.purityTier == .veryClean)
        #expect(splitReport.ipType == .isp)
        #expect(!BatchIPQualityFilter.residential.matches(.completed(report: splitReport, elapsedMs: 100)))
        #expect(splitReport.source == .ipQuery && splitReport.fallbackReason == nil)
        #expect(await recorder.urls.contains(BatchIPQualityProbe.ipQueryURL(for: "72.226.98.90")))
        #expect(await recorder.urls.contains(BatchIPQualityProbe.ipWhoIsURL(for: "72.226.98.90")))
        #expect(!(await recorder.urls.contains(BatchIPQualityProbe.ipQuerySelfURL)))

        // Node 2 (like 799 US-F02): IPPure times out, api.ipify.org returns the same 72.226.98.90 -> hits batch cache without leaking alternateEgressIP or re-querying ipwho.is.
        let siblingRecorder = URLRecorder()
        let sibling = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: false, cache: cache) { _, target, _ in
            await siblingRecorder.add(target)
            switch target {
            case BatchIPQualityProbe.ipv4EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"72.226.98.90"}"#)
            case BatchIPQualityProbe.ipPureURL:
                throw URLError(.timedOut)
            default:
                Issue.record("Should hit cache instead of calling \(target)")
                throw URLError(.badURL)
            }
        }
        guard case let .succeeded(siblingReport) = sibling else {
            Issue.record("Sibling node sharing landing IP should reuse batch cache")
            return
        }
        #expect(siblingReport.primaryIP == "72.226.98.90" && siblingReport.asnNumber == "AS12271")
        #expect(siblingReport.ipType == .isp)
        #expect(siblingReport.alternateEgressIP == nil)
        #expect(siblingReport.cacheLookup == .ipv4Echo && siblingReport.fallbackReason == .timeout)

        // Node 3: split-egress where IPQuery by-IP times out or returns mismatched IP -> never adopts WARP IPPure result; keeps landing IP on failure.
        let splitFailure = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: false, cache: BatchIPQualityCache()) { _, target, _ in
            switch target {
            case BatchIPQualityProbe.ipv4EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"76.183.157.164"}"#)
            case BatchIPQualityProbe.ipPureURL:
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"104.28.192.155","asn":13335,"asOrganization":"Cloudflare, Inc.","countryCode":"US","fraudScore":49,"isResidential":false,"isBroadcast":false}"#)
            case BatchIPQualityProbe.ipQueryURL(for: "76.183.157.164"):
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"104.28.192.155","risk":{"risk_score":0}}"#)
            default:
                throw URLError(.badURL)
            }
        }
        #expect(splitFailure == .failed(reason: .invalidResponse, detectedIP: "76.183.157.164", ipv6: nil))

        // Search matches both alternateEgressIP on completed rows and detectedIP on failed rows.
        let splitItem = BatchIPQualityNodeItem(nodeName: "US-slow", orderIndex: 0, status: .completed(report: splitReport, elapsedMs: 100))
        let failedItem = BatchIPQualityNodeItem(nodeName: "US-F03", orderIndex: 1, status: .failed(reason: .timeout, detectedIP: "76.183.157.164", ipv6: nil, elapsedMs: 100))
        #expect(BatchIPQualityCandidateBuilder.matchesSearch(splitItem, query: "104.28.192.153"))
        #expect(BatchIPQualityCandidateBuilder.matchesSearch(splitItem, query: "72.226.98.90"))
        #expect(BatchIPQualityCandidateBuilder.matchesSearch(failedItem, query: "76.183.157.164"))
    }

    @Test func parseIPWhoIsTypeAndEnrichmentHandleTypesAndFallback() async throws {
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"172.248.44.135","success":true,"connection":{"type":"isp"}}"#.utf8),
            expectedIP: "172.248.44.135") == .isp)
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"172.248.44.135","success":true,"connection":{"type":"residential"}}"#.utf8),
            expectedIP: "172.248.44.135") == .residential)
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"34.94.145.30","success":true,"connection":{"type":"hosting"}}"#.utf8),
            expectedIP: "34.94.145.30") == .hosting)
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"17.253.144.10","success":true,"connection":{"type":"business"}}"#.utf8),
            expectedIP: "17.253.144.10") == .business)
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"18.9.22.69","success":true,"connection":{"type":"education"}}"#.utf8),
            expectedIP: "18.9.22.69") == .education)
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"2001:0DB8::1","success":true,"connection":{"type":"isp"}}"#.utf8),
            expectedIP: "2001:db8::1") == .isp)
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"172.248.44.135","success":true,"connection":{"type":"government"}}"#.utf8),
            expectedIP: "172.248.44.135") == nil)
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"172.248.44.135","success":false,"message":"rate limited"}"#.utf8),
            expectedIP: "172.248.44.135") == nil)
        #expect(BatchIPQualityProbe.parseIPWhoIsType(
            Data(#"{"ip":"104.28.192.153","success":true,"connection":{"type":"isp"}}"#.utf8),
            expectedIP: "172.248.44.135") == nil)

        let proxy = try #require(URL(string: "http://127.0.0.1:59106"))

        // Hosting from IPQuery skips ipwho.is completely.
        let hostingOutcome = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: false) { _, target, _ in
            switch target {
            case BatchIPQualityProbe.ipv4EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"34.94.145.30"}"#)
            case BatchIPQualityProbe.ipPureURL:
                return GeminiPage(url: URL(string: target)!, status: 429, contentType: "text/plain", html: "429")
            case BatchIPQualityProbe.ipQueryURL(for: "34.94.145.30"):
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"34.94.145.30","isp":{"asn":"AS396982","org":"Google LLC"},"location":{"country_code":"US"},"risk":{"is_datacenter":true,"risk_score":0}}"#)
            default:
                Issue.record("Should not call \(target) when IPQuery already classified hosting")
                throw URLError(.badURL)
            }
        }
        guard case let .succeeded(hostingReport) = hostingOutcome else {
            Issue.record("Expected hosting report")
            return
        }
        #expect(hostingReport.ipType == .hosting && hostingReport.riskFlags.contains(.datacenter))

        // ipwho.is failure degrades silently to .unknown without failing the node; hosting enrichment adds .datacenter.
        let timeoutOutcome = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: false) { _, target, _ in
            switch target {
            case BatchIPQualityProbe.ipv4EchoURL:
                throw URLError(.timedOut)
            case BatchIPQualityProbe.ipPureURL:
                return GeminiPage(url: URL(string: target)!, status: 429, contentType: "text/plain", html: "429")
            case BatchIPQualityProbe.ipQuerySelfURL:
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"198.51.100.21","isp":{"asn":"AS64501","org":"Example Corp"},"location":{"country_code":"US"},"risk":{"is_datacenter":false,"risk_score":5}}"#)
            case BatchIPQualityProbe.ipWhoIsURL(for: "198.51.100.21"):
                throw URLError(.timedOut)
            default:
                throw URLError(.badURL)
            }
        }
        guard case let .succeeded(timeoutReport) = timeoutOutcome else {
            Issue.record("ipwho.is timeout should not fail IPQuery report")
            return
        }
        #expect(timeoutReport.primaryIP == "198.51.100.21" && timeoutReport.ipType == .unknown)

        let businessOutcome = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: false) { _, target, _ in
            switch target {
            case BatchIPQualityProbe.ipv4EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"17.253.144.10"}"#)
            case BatchIPQualityProbe.ipPureURL:
                return GeminiPage(url: URL(string: target)!, status: 429, contentType: "text/plain", html: "429")
            case BatchIPQualityProbe.ipQueryURL(for: "17.253.144.10"):
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"17.253.144.10","isp":{"asn":"AS714","org":"Apple Inc."},"location":{"country_code":"US"},"risk":{"is_datacenter":false,"risk_score":0}}"#)
            case BatchIPQualityProbe.ipWhoIsURL(for: "17.253.144.10"):
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"17.253.144.10","success":true,"connection":{"type":"business"}}"#)
            default:
                throw URLError(.badURL)
            }
        }
        guard case let .succeeded(businessReport) = businessOutcome else {
            Issue.record("Expected business report")
            return
        }
        #expect(businessReport.ipType == .business)
        #expect(!BatchIPQualityFilter.residential.matches(.completed(report: businessReport, elapsedMs: 10)))

        // Cache preserves enriched IPQuery type against a later un-enriched IPQuery write for the same IP.
        let cache = BatchIPQualityCache()
        let plain = try #require(BatchIPQualityProbe.parseIPQuery(Data(
            #"{"ip":"172.248.44.135","risk":{"is_datacenter":false,"risk_score":0}}"#.utf8)))
        let enriched = plain.withEnrichedIPType(.residential)
        await cache.store(enriched)
        await cache.store(plain)
        #expect(await cache.cachedReport(for: "172.248.44.135")?.ipType == .residential)
    }

    @Test func checkNodeFallsBackToIPQueryAndReusesBatchIPPureCacheWithoutBleedingIPv6() async throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:59101"))
        let cache = BatchIPQualityCache()

        // Node 1 succeeds on IPPure with IPv6.
        let node1 = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: true, cache: cache) { _, target, _ in
            switch target {
            case BatchIPQualityProbe.ipPureURL:
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"192.0.2.50","asn":64500,"asOrganization":"Example ISP","countryCode":"JP","fraudScore":10,"isResidential":true,"isBroadcast":false}"#)
            case BatchIPQualityProbe.ipv4EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"192.0.2.50"}"#)
            default:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"2001:db8::a"}"#)
            }
        }
        guard case let .succeeded(report1) = node1 else {
            Issue.record("Node 1 should succeed")
            return
        }
        #expect(report1.ipv6 == "2001:db8::a")

        // Node 2 gets 429 on IPPure and timeout on api.ipify.org, falls back to self IPQuery with the same IP and no IPv6;
        // should reuse cached IPPure and merge VPN flag without inheriting Node 1's IPv6.
        let node2 = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: true, cache: cache) { _, target, _ in
            switch target {
            case BatchIPQualityProbe.ipPureURL:
                return GeminiPage(url: URL(string: target)!, status: 429, contentType: "text/plain", html: "Too Many Requests")
            case BatchIPQualityProbe.ipv4EchoURL:
                throw URLError(.timedOut)
            case BatchIPQualityProbe.ipQuerySelfURL:
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"192.0.2.50","isp":{"asn":"AS64500","org":"Example ISP"},"location":{"country_code":"JP"},"risk":{"is_vpn":true,"is_proxy":false,"is_tor":false,"is_datacenter":false,"risk_score":20}}"#)
            case BatchIPQualityProbe.ipv6EchoURL:
                throw URLError(.timedOut)
            default:
                throw URLError(.badURL)
            }
        }
        guard case let .succeeded(report2) = node2 else {
            Issue.record("Node 2 should reuse cached IPPure report")
            return
        }
        #expect(report2.source == .ipPure)
        #expect(report2.cacheLookup == .ipQuery && report2.fallbackReason == .rateLimited)
        #expect(report2.secondaryFailure == nil)
        #expect(report2.fraudScore == 10 && report2.ipOrigin == .native(country: "JP"))
        #expect(report2.riskFlags.contains(.vpn))
        #expect(report2.ipv6 == nil)

        // Node 3 gets 429 on IPPure, resolves shared IP via api.ipify.org and hits batch cache immediately without calling IPQuery.
        let node3 = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: false, cache: cache) { _, target, _ in
            switch target {
            case BatchIPQualityProbe.ipPureURL:
                return GeminiPage(url: URL(string: target)!, status: 429, contentType: "text/plain", html: "Rate limited")
            case BatchIPQualityProbe.ipv4EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"192.0.2.50"}"#)
            default:
                Issue.record("Should not call \(target) when cache hits")
                throw URLError(.badURL)
            }
        }
        guard case let .succeeded(report3) = node3 else {
            Issue.record("Node 3 should hit batch cache via ipify")
            return
        }
        #expect(report3.primaryIP == "192.0.2.50" && report3.source == .ipPure && report3.fraudScore == 10)
        #expect(report3.cacheLookup == .ipv4Echo && report3.fallbackReason == .rateLimited)
        #expect(report3.secondaryFailure == nil)
        let persistentCache = await cache.cachedReport(for: "192.0.2.50")
        #expect(persistentCache?.fallbackReason == nil && persistentCache?.cacheLookup == nil)
        #expect(persistentCache?.secondaryFailure == nil && persistentCache?.ipv6 == nil)

        // Node 4 gets 403 Cloudflare block on IPPure and queries IPQuery by api.ipify.org IP for a brand-new IP.
        let node4 = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: false, cache: cache) { _, target, _ in
            switch target {
            case BatchIPQualityProbe.ipPureURL:
                return GeminiPage(url: URL(string: target)!, status: 403, contentType: "text/html", html: "<html>Just a moment...</html>")
            case BatchIPQualityProbe.ipv4EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"198.51.100.88"}"#)
            case BatchIPQualityProbe.ipQueryURL(for: "198.51.100.88"):
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"198.51.100.88","isp":{"asn":"AS13335","org":"Cloudflare"},"location":{"country_code":"US"},"risk":{"is_vpn":false,"is_proxy":false,"is_tor":false,"is_datacenter":true,"risk_score":52}}"#)
            default:
                throw URLError(.badURL)
            }
        }
        guard case let .succeeded(report4) = node4 else {
            Issue.record("Node 4 should fall back to IPQuery")
            return
        }
        #expect(report4.source == .ipQuery && report4.fallbackReason == .challenge)
        #expect(report4.primaryHTTPStatus == 403 && report4.primaryRequestAttempted)
        #expect(report4.fraudScore == 52 && report4.purityTier == .moderate && report4.ipOrigin == .unknown)

        // Node 5 fails on both IPPure (429) and IPQuery by-IP (429) with an unseen IP -> reports rateLimited and keeps both landing IP and IPv6.
        let node5 = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: true, cache: cache) { _, target, _ in
            switch target {
            case BatchIPQualityProbe.ipPureURL, BatchIPQualityProbe.ipQueryURL(for: "203.0.113.99"):
                return GeminiPage(url: URL(string: target)!, status: 429, contentType: "text/plain", html: "429")
            case BatchIPQualityProbe.ipv4EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"203.0.113.99"}"#)
            case BatchIPQualityProbe.ipv6EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"2001:db8::99"}"#)
            default:
                throw URLError(.badURL)
            }
        }
        #expect(node5 == .failed(reason: .rateLimited, detectedIP: "203.0.113.99", ipv6: "2001:db8::99"))
    }

    @Test func checkNodeHandlesIPv6PrimaryAndProxyFatalFailFast() async throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:59102"))

        // Dual-stack node where IPPure sees IPv6 and parallel api.ipify.org returns IPv4 -> keeps IPPure IPv6 report and populates IPv4.
        let dualV6Primary = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: true) { _, target, _ in
            switch target {
            case BatchIPQualityProbe.ipPureURL:
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"2001:db8::42","countryCode":"US","fraudScore":14,"isResidential":true,"isBroadcast":false}"#)
            case BatchIPQualityProbe.ipv4EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"192.0.2.42"}"#)
            case BatchIPQualityProbe.ipv6EchoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"2001:db8::42"}"#)
            default:
                throw URLError(.badURL)
            }
        }
        guard case let .succeeded(dualReport) = dualV6Primary else {
            Issue.record("Expected dual-stack report")
            return
        }
        #expect(dualReport.primaryIP == "2001:db8::42")
        #expect(dualReport.ipv6 == "2001:db8::42")
        #expect(dualReport.ipv4 == "192.0.2.42")
        #expect(dualReport.alternateEgressIP == nil)

        // Proxy fatal error skips IPQuery fallback immediately.
        actor TargetTracker {
            var targets: [String] = []
            func add(_ url: String) { self.targets.append(url) }
        }
        let tracker = TargetTracker()
        let fatal = await BatchIPQualityProbe.checkNode(proxy: proxy, includeIPv6: false) { _, target, _ in
            await tracker.add(target)
            throw URLError(.userAuthenticationRequired)
        }
        #expect(fatal == .failed(reason: .proxyAuthRequired, detectedIP: nil, ipv6: nil))
        let fatalTargets = await tracker.targets
        #expect(!fatalTargets.contains { $0.contains("ipquery.io") })
    }

    @Test func sortingFilteringSearchAndSharedIPCountsWorkAsExpected() {
        func makeReport(
            ip: String,
            score: Int?,
            type: EgressIPType = .hosting,
            origin: EgressIPOrigin = .unknown,
            ipv6: String? = nil,
            country: String? = "US",
            asn: String? = "AS15169",
            org: String? = "Google LLC",
            source: NodeIPQualitySource = .ipPure) -> NodeIPQualityReport
        {
            NodeIPQualityReport(
                primaryIP: ip,
                ipv4: ip,
                ipv6: ipv6,
                countryCode: country,
                country: nil,
                region: nil,
                city: nil,
                asnNumber: asn,
                asnOrg: org,
                fraudScore: score,
                purityTier: NodeIPPurityTier.from(score: score),
                ipType: type,
                ipOrigin: origin,
                riskFlags: type == .hosting ? [.datacenter] : [],
                source: source,
                fallbackReason: nil)
        }

        let items: [BatchIPQualityNodeItem] = [
            .init(nodeName: "Pending", orderIndex: 0, status: .pending),
            .init(nodeName: "Failed", orderIndex: 1, status: .failed(reason: .rateLimited, ipv6: nil, elapsedMs: 900)),
            .init(nodeName: "HighRisk", orderIndex: 2, status: .completed(report: makeReport(ip: "198.51.100.9", score: 85), elapsedMs: 120)),
            .init(nodeName: "HostLow", orderIndex: 3, status: .completed(report: makeReport(ip: "192.0.2.1", score: 12, type: .hosting, origin: .native(country: "JP")), elapsedMs: 150)),
            .init(nodeName: "ResLow", orderIndex: 4, status: .completed(report: makeReport(ip: "192.0.2.1", score: 12, type: .residential, origin: .native(country: "JP"), ipv6: "2001:db8::1", country: "JP", asn: "AS2527", org: "Sony"), elapsedMs: 300)),
            .init(nodeName: "Checking", orderIndex: 5, status: .checking),
            .init(nodeName: "NoScore", orderIndex: 6, status: .completed(report: makeReport(ip: "203.0.113.2", score: nil), elapsedMs: 100)),
        ]

        let sorted = BatchIPQualityCandidateBuilder.sortedItems(items)
        #expect(sorted.map(\.nodeName) == [
            "ResLow",
            "HostLow",
            "HighRisk",
            "NoScore",
            "Checking",
            "Failed",
            "Pending",
        ])

        let shared = BatchIPQualityCandidateBuilder.sharedIPCounts(from: items)
        #expect(shared["192.0.2.1"] == 2)
        #expect(shared["198.51.100.9"] == 1)

        #expect(BatchIPQualityCandidateBuilder.lowRiskNodeNames(from: items) == ["ResLow", "HostLow"])
        #expect(BatchIPQualityCandidateBuilder.retryNodes(from: items, candidates: items.map(\.nodeName)) == ["Failed"])

        #expect(items.filter { BatchIPQualityFilter.lowRisk.matches($0.status) }.count == 2)
        #expect(items.filter { BatchIPQualityFilter.residential.matches($0.status) }.count == 1)
        #expect(items.filter { BatchIPQualityFilter.native.matches($0.status) }.count == 2)
        #expect(items.filter { BatchIPQualityFilter.elevatedRisk.matches($0.status) }.count == 1)
        #expect(items.filter { BatchIPQualityFilter.hasIPv6.matches($0.status) }.count == 1)
        #expect(items.filter { BatchIPQualityFilter.failed.matches($0.status) }.count == 1)

        let resItem = items.first { $0.nodeName == "ResLow" }!
        #expect(BatchIPQualityCandidateBuilder.matchesSearch(resItem, query: "AS2527"))
        #expect(BatchIPQualityCandidateBuilder.matchesSearch(resItem, query: "2001:db8"))
        #expect(BatchIPQualityCandidateBuilder.matchesSearch(resItem, query: "Sony"))
        #expect(!BatchIPQualityCandidateBuilder.matchesSearch(resItem, query: "Hetzner"))
    }

    @Test func buildProbeConfigForcesIPv6OnlyWhenRequested() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("miholens-ipq-cfg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let yaml = """
        ipv6: false
        proxies:
          - name: Stub
            type: direct
        rules:
          - MATCH,DIRECT
        """
        let withV6 = try IsolatedBatchProbeRunner.buildProbeConfig(
            configData: Data(yaml.utf8),
            home: dir,
            tempDirectory: dir,
            selectedNodes: [:],
            workerCount: 2,
            secret: "sec",
            forceIPv6: true)
        let composedWithV6 = try Yams.compose(yaml: withV6.yaml)
        let parsedWithV6 = try #require(composedWithV6)
        #expect(parsedWithV6["ipv6"]?.bool == true)

        let withoutV6 = try IsolatedBatchProbeRunner.buildProbeConfig(
            configData: Data(yaml.utf8),
            home: dir,
            tempDirectory: dir,
            selectedNodes: [:],
            workerCount: 2,
            secret: "sec",
            forceIPv6: false)
        let composedWithoutV6 = try Yams.compose(yaml: withoutV6.yaml)
        let parsedWithoutV6 = try #require(composedWithoutV6)
        #expect(parsedWithoutV6["ipv6"]?.bool == false)
    }

    @MainActor
    @Test func reopensCompletedResultsWithoutRecheckingOrReplacingThemWithPartialRuns() throws {
        let env = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { env.clean() }
        let model = env.model
        let source = BatchUnlockSource.group("Home")
        let nodes = ["A", "B", "Timeout"]
        model.proxyGroups = [ProxyGroup(name: "Home", type: "Selector", now: "B", all: nodes)]
        let selection = BatchUnlockCandidateBuilder.candidates(from: nodes, timedOutNodes: ["Timeout"], skipTimedOut: true)
        let run = BatchIPQualityRun(model: model, source: source, selection: selection, skipTimedOut: true, includeIPv6: false)
        let report = try #require(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.5","fraudScore":9}"#.utf8)))
        let rows = [
            BatchIPQualityNodeItem(nodeName: "A", orderIndex: 0, status: .completed(report: report, elapsedMs: 12)),
            BatchIPQualityNodeItem(nodeName: "B", orderIndex: 1, status: .failed(reason: .timeout, elapsedMs: 6000)),
        ]
        model.networkCheckContext = .ipQuality(source)
        model.ipQualityHistory.save(rows, for: run)
        model.networkCheckContext = nil
        var partial = rows
        partial[1].status = .checking
        model.ipQualityHistory.save(partial, for: run)
        model.ipQualityHistory.save([rows[0]], for: run)
        model.networkCheckContext = .ipQuality(nil)
        #expect(model.ipQualityHistory.lastSource == source)
        #expect(model.ipQualityHistory.lastCompleted(for: .provider("Home"), in: model) == nil)
        let restored = try #require(model.ipQualityHistory.lastCompleted(for: source, in: model))
        #expect(restored.run == run)
        #expect(restored.run.skippedCount == 1 && !restored.run.scope.includeIPv6)
        #expect(restored.items == rows)
        #expect(BatchIPQualityCandidateBuilder.lowRiskNodeNames(from: restored.items) == ["A"])
        #expect(BatchIPQualityCandidateBuilder.retryNodes(from: restored.items, candidates: nodes) == ["B"])
        let choices = BatchUnlockDestination.choices(groups: model.proxyGroups, source: source, providers: [:],
                                                     eligibleNodeNames: Set(restored.items.filter { $0.status.isSucceeded }.map(\.nodeName)))
        #expect(choices.first?.eligible == ["A"])
        model.proxyGroups = [ProxyGroup(name: "Home", type: "Selector", now: "A", all: nodes)]
        #expect(run.isCurrent(in: model))
        model.proxyGroups = [ProxyGroup(name: "Home", type: "Selector", now: "A", all: ["A"])]
        #expect(model.ipQualityHistory.lastCompleted(for: source, in: model)?.run.isCurrent(in: model) == false)
        model.clearProxyPresentation()
        #expect(model.ipQualityHistory.lastSource == nil)
    }

    @MainActor
    @Test func reopenGroupAfterUnrelatedProviderRefresh() throws {
        let env = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { env.clean() }
        let model = env.model
        let source = BatchUnlockSource.group("AI-799-US")
        let members = ["A", "B", "Timeout"]
        model.proxyGroups = [ProxyGroup(name: source.name, type: "Selector", now: "A", all: members)]
        func provider(_ node: String, version: String) -> ProviderDetail {
            ProviderDetail(name: node, vehicleType: "HTTP", testUrl: nil, timeout: nil, updatedAt: version,
                           ruleCount: nil, subscriptionInfo: nil, proxies: [ProviderProxyNode(name: node)])
        }
        model.proxyProvidersDetail = ["US": provider("A", version: "1"), "Other": provider("C", version: "1")]
        let selection = BatchUnlockCandidateBuilder.candidates(from: members, timedOutNodes: ["Timeout"], skipTimedOut: true)
        let batch = BatchIPQualityRun(model: model, source: source, selection: selection, skipTimedOut: true, includeIPv6: true)
        let report = try #require(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.5","fraudScore":9}"#.utf8)))
        let rows = [
            BatchIPQualityNodeItem(nodeName: "A", orderIndex: 0, status: .completed(report: report, elapsedMs: 123)),
            BatchIPQualityNodeItem(nodeName: "B", orderIndex: 1, status: .failed(reason: .timeout, elapsedMs: 6000)),
        ]
        model.networkCheckContext = .ipQuality(source)
        model.ipQualityHistory.save(rows, for: batch)
        model.networkCheckContext = nil
        model.proxyProvidersDetail["Other"] = provider("C", version: "2")
        model.proxyStore.timedOutNodes = ["B"]
        model.networkCheckContext = .ipQuality(nil)
        let history = model.ipQualityHistory
        #expect(history.lastCompleted(for: .group("Other"), in: model) == nil)
        let restored = try #require(history.lastCompleted(for: source, in: model))
        #expect(restored.items == rows)
        #expect(restored.run.startedAt == batch.startedAt)
        #expect(restored.run.skippedCount == 1)
        #expect(restored.run.isCurrent(in: model))
        model.proxyProvidersDetail["US"] = provider("A", version: "2")
        #expect(!restored.run.isCurrent(in: model))
        #expect(history.lastCompleted(for: source, in: model)?.items == rows)
    }

    @MainActor
    @Test func lastRowSavesBeforeDismissalAndOnlyFinishedRetestsReplaceHistory() throws {
        let env = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { env.clean() }
        let model = env.model
        let source = BatchUnlockSource.group("Test")
        let nodes = ["A", "B"]
        model.proxyGroups = [ProxyGroup(name: source.name, type: "Selector", now: "A", all: nodes)]
        let selection = BatchUnlockCandidateBuilder.candidates(from: nodes, timedOutNodes: [], skipTimedOut: true)
        let original = BatchIPQualityRun(model: model, source: source, selection: selection, skipTimedOut: true, includeIPv6: false)
        let report = try #require(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.5","fraudScore":9}"#.utf8)))
        let pending = nodes.enumerated().map { BatchIPQualityNodeItem(nodeName: $0.element, orderIndex: $0.offset) }
        var progress = BatchIPQualityProgress(pending)
        model.networkCheckContext = .ipQuality(source)
        progress.checking("A")
        progress.complete("B", outcome: .failed(reason: .timeout), elapsedMs: 5000, run: original, in: model)
        #expect(model.ipQualityHistory.lastSource == nil)
        progress.complete("A", outcome: .succeeded(report), elapsedMs: 30, run: original, in: model)
        model.networkCheckContext = nil
        progress.cancel()
        model.networkCheckContext = .ipQuality(source)
        func saved() -> BatchIPQualityHistory.Result? { model.ipQualityHistory.lastCompleted(for: source, in: model) }
        let first = try #require(saved())
        #expect(first.run == original)
        #expect(first.items.map(\.nodeName) == nodes)
        #expect(first.items.map(\.status.elapsedMs) == [30, 5000])

        var retryRows = first.items
        retryRows[1].status = .pending
        var retry = BatchIPQualityProgress(retryRows)
        retry.complete("B", outcome: .succeeded(report), elapsedMs: 20, run: first.run, in: model)
        #expect(saved()?.run.startedAt == original.startedAt)
        #expect(saved()?.items.map(\.status.elapsedMs) == [30, 20])

        let next = BatchIPQualityRun(model: model, source: source, selection: selection, skipTimedOut: true, includeIPv6: true)
        var interrupted = BatchIPQualityProgress(pending)
        interrupted.complete("A", outcome: .succeeded(report), elapsedMs: 1, run: next, in: model)
        interrupted.cancel()
        interrupted.complete("B", outcome: .succeeded(report), elapsedMs: 2, run: next, in: model)
        #expect(saved()?.run == original)
        #expect(saved()?.items.map(\.status.elapsedMs) == [30, 20])

        var retest = BatchIPQualityProgress(pending)
        retest.complete("A", outcome: .succeeded(report), elapsedMs: 11, run: next, in: model)
        retest.complete("B", outcome: .succeeded(report), elapsedMs: 22, run: next, in: model)
        #expect(saved()?.run == next)
        #expect(saved()?.items.map(\.status.elapsedMs) == [11, 22])
        model.invalidateControllerSession()
        #expect(saved() == nil)
    }

    @MainActor
    @Test func historySeparatesSourcesAndRejectsProviderAndRouteChanges() throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.clean() }
        let model = env.model
        let selection = BatchUnlockCandidateBuilder.candidates(from: ["Node"], timedOutNodes: [], skipTimedOut: false)
        func provider(_ version: String) -> ProviderDetail {
            ProviderDetail(name: "US", vehicleType: "HTTP", testUrl: nil, timeout: nil, updatedAt: version,
                           ruleCount: nil, subscriptionInfo: nil, proxies: [ProviderProxyNode(name: "Node")])
        }
        model.proxyProvidersDetail = ["US": provider("v1")]
        model.proxyGroups = [ProxyGroup(name: "US", all: ["Node"]), ProxyGroup(name: "Via", now: "A", all: ["A", "B"])]
        model.proxyStore.proxyDialerProxies = ["Node": "Via"]
        let group = BatchIPQualityRun(model: model, source: .group("US"), selection: selection, skipTimedOut: false, includeIPv6: true)
        let feed = BatchIPQualityRun(model: model, source: .provider("US"), selection: selection, skipTimedOut: false, includeIPv6: false)
        let rows = [BatchIPQualityNodeItem(nodeName: "Node", orderIndex: 0, status: .failed(reason: .timeout, elapsedMs: 3))]
        model.ipQualityHistory.save(rows, for: group)
        model.ipQualityHistory.save(rows, for: feed)
        #expect(model.ipQualityHistory.lastSource == .provider("US"))
        #expect(model.ipQualityHistory.lastCompleted(for: .group("US"), in: model)?.run == group)
        #expect(model.ipQualityHistory.lastCompleted(for: .provider("US"), in: model)?.run == feed)
        model.proxyGroups[1] = ProxyGroup(name: "Via", now: "B", all: ["A", "B"])
        #expect(model.ipQualityHistory.lastCompleted(for: .group("US"), in: model)?.run.isCurrent(in: model) == false)
        model.proxyGroups[1] = ProxyGroup(name: "Via", now: "A", all: ["A", "B"])
        model.proxyProvidersDetail = ["US": provider("v2")]
        #expect(model.ipQualityHistory.lastCompleted(for: .provider("US"), in: model)?.run.isCurrent(in: model) == false)
        model.proxyProviderPresentationGeneration &+= 1
        #expect(model.ipQualityHistory.lastSource == nil)
        #expect(!feed.isCurrent(in: model))
    }

    @MainActor
    @Test func networkCheckSessionAndSheetGuardSupportIPQualityPage() throws {
        var session = NetworkCheckSession(context: .ipQuality(.group("US-Group")))
        #expect(session.initialSource == .group("US-Group"))
        #expect(!session.isAnyBatchRunning)

        session.isIPQualityRunning = true
        #expect(session.isAnyBatchRunning)
        let lastSourceSession = NetworkCheckSession(context: .ipQuality(nil))
        #expect(lastSourceSession.initialSource == nil)

        let env = try NativeRuleTestEnvironment()
        defer { env.clean() }
        let model = env.model
        model.networkCheckContext = .ipQuality(.provider("ProviderA"))
        #expect(model.hasPresentedSheetContext)
        model.clearProxyPresentation()
        #expect(model.networkCheckContext == nil)
        #expect(!model.hasPresentedSheetContext)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil), arguments: [1, 2, 8, 12])
    func realCoreBatchIPQualityStreamsResultsAndCleansUp(concurrency: Int) async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("miholens-ipq-real-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let nodes = (1...(concurrency == 12 ? 3 : 8)).map { "Node-\($0)" }
        let yaml = """
        mixed-port: 7890
        external-controller: 127.0.0.1:9090
        ipv6: false
        proxies:
        \(nodes.map { "  - {name: \($0), type: direct}" }.joined(separator: "\n"))
        proxy-groups:
          - name: manual-us
            type: select
            proxies: [\(nodes.joined(separator: ", "))]
        rules:
          - MATCH,DIRECT
        """

        let probe = BatchIPQualityProbe(binary: binary, home: home)
        actor Collector {
            var events: [BatchIPQualityEvent] = []
            var ports: Set<Int> = []
            func append(_ event: BatchIPQualityEvent) { self.events.append(event) }
            func recordPort(_ port: Int) { self.ports.insert(port) }
        }
        let collector = Collector()

        try await probe.run(
            configData: Data(yaml.utf8),
            nodes: nodes,
            selectedNodes: ["manual-us": nodes[0]],
            includeIPv6: true,
            concurrency: concurrency,
            stabilityIntervalMilliseconds: 0,
            fetch: { proxy, target, _ in
                if let port = proxy.port {
                    await collector.recordPort(port)
                }
                if target == BatchIPQualityProbe.ipPureURL {
                    return GeminiPage(
                        url: URL(string: target)!,
                        status: 200,
                        contentType: "application/json",
                        html: #"{"ip":"192.0.2.77","asn":2527,"asOrganization":"Sony","countryCode":"JP","fraudScore":9,"isResidential":true,"isBroadcast":false}"#)
                }
                if target == BatchIPQualityProbe.ipv4EchoURL {
                    return GeminiPage(
                        url: URL(string: target)!,
                        status: 200,
                        contentType: "application/json",
                        html: #"{"ip":"192.0.2.77"}"#)
                }
                return GeminiPage(
                    url: URL(string: target)!,
                    status: 200,
                    contentType: "application/json",
                    html: #"{"ip":"2001:db8::77"}"#)
            },
            pageFetch: { _, target in
                GeminiPage(url: URL(string: target)!, status: 503, contentType: "text/html", html: "")
            },
            onEvent: { event in
                await collector.append(event)
            })

        let events = await collector.events
        let ports = await collector.ports
        #expect(events.contains(.startingCore))
        #expect(events.contains(.running(workerCount: min(concurrency, nodes.count))))
        let completed = events.compactMap { event -> (String, NodeIPQualityReport)? in
            if case let .nodeCompleted(name, .succeeded(report), _) = event {
                return (name, report)
            }
            return nil
        }
        #expect(Set(completed.map(\.0)) == Set(nodes))
        #expect(completed.allSatisfy { $0.1.fraudScore == 9 && $0.1.ipv6 == "2001:db8::77" && $0.1.source == .ipPure })
        #expect(!ports.isEmpty && !ports.contains(7890))
    }

    @Test func mergedWorkerRecordsOneTargetTimeoutAndStillCompletesNode() async throws {
        let proxyTimeout = try #require(URL(string: "http://127.0.0.1:59201"))
        let proxyHealthy = try #require(URL(string: "http://127.0.0.1:59202"))
        let cache = BatchIPQualityCache()
        let coordinator = BatchIPQualityFetchCoordinator()

        let profileFetch: @Sendable (URL, String, Int) async throws -> GeminiPage = { _, target, _ in
            let url = URL(string: target)!
            if target == BatchIPQualityProbe.ipv4EchoURL {
                return GeminiPage(url: url, status: 200, contentType: "application/json", html: #"{"ip":"192.0.2.70"}"#)
            }
            if target == BatchIPQualityProbe.ipPureURL {
                return GeminiPage(url: url, status: 200, contentType: "application/json",
                    html: #"{"ip":"192.0.2.70","asn":2527,"asOrganization":"Sony","countryCode":"JP","fraudScore":9,"isResidential":true,"isBroadcast":false}"#)
            }
            return GeminiPage(url: url, status: 503, contentType: "application/json", html: "{}")
        }
        let pageFetch: @Sendable (URL, String) async throws -> GeminiPage = { proxy, target in
            let url = URL(string: target)!
            if proxy.port == 59201, target == GeminiRegionProbe.chatGPTTraceURL || target == GeminiRegionProbe.chatGPTURL {
                throw URLError(.timedOut)
            }
            switch target {
            case GeminiRegionProbe.url:
                return GeminiPage(url: url, status: 200, contentType: "text/html; charset=utf-8",
                    html: #"<script>window.WIZ_global_data={"45631641":true,"x":[4,2,1,200,"USA"]};</script>"#)
            case GeminiRegionProbe.googleLocationURL:
                return GeminiPage(url: url, status: 200, contentType: "text/html; charset=utf-8",
                    html: #"<html>{"INNERTUBE_CONTEXT_GL":"US"}</html>"#)
            case GeminiRegionProbe.chatGPTTraceURL, NetworkDiagnosticsProbe.claudeTraceURL:
                return GeminiPage(url: url, status: 200, contentType: "text/plain", html: "fl=1\nloc=US\nip=192.0.2.70\n")
            case GeminiRegionProbe.chatGPTURL:
                return GeminiPage(url: url, status: 200, contentType: "text/html; charset=utf-8",
                    html: #"<html class="chatgpt-theme"><title>ChatGPT</title></html>"#)
            case NetworkDiagnosticsProbe.claudeURL:
                return GeminiPage(url: url, status: 200, contentType: "text/html; charset=utf-8", html: "<html>Claude</html>")
            default:
                Issue.record("Unexpected HTML channel URL: \(target)")
                return GeminiPage(url: url, status: 500, contentType: "text/html", html: "")
            }
        }

        actor Collector {
            var events: [BatchIPQualityEvent] = []
            func append(_ event: BatchIPQualityEvent) { self.events.append(event) }
            func snapshot() -> [BatchIPQualityEvent] { self.events }
        }
        let eventsA = Collector()
        let eventsB = Collector()
        async let outcomeA: BatchIPQualityOutcome = BatchIPQualityProbe.checkNodeMerged(
            nodeName: "NodeA", proxy: proxyTimeout, includeIPv6: false, cache: cache, coordinator: coordinator,
            stabilityIntervalMilliseconds: 0, profileFetch: profileFetch, pageFetch: pageFetch,
            onEvent: { await eventsA.append($0) })
        async let outcomeB: BatchIPQualityOutcome = BatchIPQualityProbe.checkNodeMerged(
            nodeName: "NodeB", proxy: proxyHealthy, includeIPv6: false, cache: cache, coordinator: coordinator,
            stabilityIntervalMilliseconds: 0, profileFetch: profileFetch, pageFetch: pageFetch,
            onEvent: { await eventsB.append($0) })

        let valueA = try await outcomeA
        let valueB = try await outcomeB
        guard case .succeeded = valueA, case .succeeded = valueB else {
            Issue.record("A timed-out target must not fail the node or block the other node")
            return
        }

        func chatGPTRecord(in events: [BatchIPQualityEvent]) -> NodeTargetCheckRecord? {
            events.compactMap { event -> (BatchAIUnlockTarget, NodeTargetCheckRecord)? in
                if case let .nodeTargetCompleted(_, target, record) = event { return (target, record) }
                return nil
            }.first { $0.0 == .chatGPT }?.1
        }
        let recordsA = await eventsA.snapshot()
        let recordsB = await eventsB.snapshot()
        #expect(chatGPTRecord(in: recordsA)?.result == .timeout)
        #expect(chatGPTRecord(in: recordsB)?.result == .regionSupported("US"))
        #expect(recordsA.compactMap { event -> NodeDeepInspectionReport? in
            if case let .nodeInspectionCompleted(_, report) = event { return report }
            return nil
        }.count == 1)
        #expect(recordsB.compactMap { event -> NodeDeepInspectionReport? in
            if case let .nodeInspectionCompleted(_, report) = event { return report }
            return nil
        }.count == 1)
        #expect(BatchIPQualityAIAutoTrigger.shouldAutoGenerate(
            aiConfigured: true,
            isCancelled: false,
            validNodeCount: 2,
            environmentValid: true))
    }

    @Test func mergedWorkerEmitsSubResultsAndCoalescesOwnershipQueries() async throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:59200"))
        let cache = BatchIPQualityCache()
        let coordinator = BatchIPQualityFetchCoordinator()
        actor Counter {
            var counts: [String: Int] = [:]
            func hit(_ url: String) { self.counts[url, default: 0] += 1 }
            func count(_ url: String) -> Int { self.counts[url] ?? 0 }
            func snapshot() -> [String: Int] { self.counts }
        }
        let profileCounter = Counter()
        let pageCounter = Counter()

        // Exit profile and ownership queries use the JSON channel (256 KiB limit).
        let profileFetch: @Sendable (URL, String, Int) async throws -> GeminiPage = { _, target, _ in
            await profileCounter.hit(target)
            let url = URL(string: target)!
            if target == BatchIPQualityProbe.ipv4EchoURL {
                return GeminiPage(url: url, status: 200, contentType: "application/json", html: #"{"ip":"192.0.2.50"}"#)
            }
            if target == BatchIPQualityProbe.ipPureURL {
                return GeminiPage(url: url, status: 200, contentType: "application/json",
                    html: #"{"ip":"192.0.2.50","asn":2527,"asOrganization":"Sony","countryCode":"JP","fraudScore":12,"isResidential":true,"isBroadcast":false}"#)
            }
            if target == BatchIPQualityProbe.ipQueryURL(for: "192.0.2.50") {
                return GeminiPage(url: url, status: 200, contentType: "application/json",
                    html: #"{"ip":"192.0.2.50","isp":{"asn":"AS2527","org":"Sony"},"location":{"country_code":"JP"},"risk":{"is_datacenter":false,"is_mobile":false,"is_vpn":false,"is_tor":false,"is_proxy":false,"risk_score":12}}"#)
            }
            if target == BatchIPQualityProbe.ipWhoIsURL(for: "192.0.2.50") {
                return GeminiPage(url: url, status: 200, contentType: "application/json",
                    html: #"{"ip":"192.0.2.50","success":true,"country_code":"JP","connection":{"type":"isp","asn":2527,"org":"Sony"}}"#)
            }
            if target == NodeDeepInspectionProbe.ripeNetworkInfoURL(for: "192.0.2.50") {
                return GeminiPage(url: url, status: 200, contentType: "application/json",
                    html: #"{"data":{"prefix":"192.0.2.0/24","asns":[2527]}}"#)
            }
            if target == NodeDeepInspectionProbe.ripeRIRCountryURL(for: "192.0.2.50") {
                return GeminiPage(url: url, status: 200, contentType: "application/json",
                    html: #"{"data":{"rir":"APNIC","located_resources":[{"location":"JP"}]}}"#)
            }
            if target == NodeDeepInspectionProbe.ripePrefixOverviewURL(for: "192.0.2.0/24") {
                return GeminiPage(url: url, status: 200, contentType: "application/json",
                    html: #"{"data":{"resource":"192.0.2.0/24","asns":[{"asn":2527,"holder":"Sony"}]}}"#)
            }
            if target == NodeDeepInspectionProbe.dnsGooglePTRURL(for: "50.2.0.192.in-addr.arpa") {
                return GeminiPage(url: url, status: 200, contentType: "application/json",
                    html: #"{"Status":0,"Answer":[{"type":12,"data":"host.example."}]}"#)
            }
            Issue.record("Unexpected JSON channel URL: \(target)")
            return GeminiPage(url: url, status: 500, contentType: "application/json", html: "{}")
        }

        // Unlock probes use the HTML page channel (8 MiB limit); this fixture exceeds the JSON 256 KiB limit.
        let largeGeminiHTML = #"<script>window.WIZ_global_data={"45631641":true,"x":[4,2,1,200,"USA"]};</script>"#
            + String(repeating: " ", count: 300_000)
        let pageFetch: @Sendable (URL, String) async throws -> GeminiPage = { _, target in
            await pageCounter.hit(target)
            let url = URL(string: target)!
            switch target {
            case GeminiRegionProbe.url:
                return GeminiPage(url: url, status: 200, contentType: "text/html; charset=utf-8", html: largeGeminiHTML)
            case GeminiRegionProbe.googleLocationURL:
                return GeminiPage(url: url, status: 200, contentType: "text/html; charset=utf-8",
                    html: #"<html>{"INNERTUBE_CONTEXT_GL":"US"}</html>"#)
            case GeminiRegionProbe.chatGPTTraceURL:
                return GeminiPage(url: url, status: 200, contentType: "text/plain", html: "fl=1\nloc=US\nip=192.0.2.50\n")
            case GeminiRegionProbe.chatGPTURL:
                return GeminiPage(url: url, status: 200, contentType: "text/html; charset=utf-8",
                    html: #"<html class="chatgpt-theme"><title>ChatGPT</title></html>"#)
            case NetworkDiagnosticsProbe.claudeTraceURL:
                return GeminiPage(url: url, status: 200, contentType: "text/plain", html: "fl=1\nloc=US\nip=192.0.2.50\n")
            case NetworkDiagnosticsProbe.claudeURL:
                return GeminiPage(url: url, status: 200, contentType: "text/html; charset=utf-8",
                    html: "<html>Claude</html>")
            default:
                Issue.record("Unexpected HTML channel URL: \(target)")
                return GeminiPage(url: url, status: 500, contentType: "text/html", html: "")
            }
        }

        actor EventCollector {
            var events: [BatchIPQualityEvent] = []
            func append(_ event: BatchIPQualityEvent) { self.events.append(event) }
            func snapshot() -> [BatchIPQualityEvent] { self.events }
        }
        let eventsA = EventCollector()
        let eventsB = EventCollector()
        async let outcomeA: BatchIPQualityOutcome = BatchIPQualityProbe.checkNodeMerged(
            nodeName: "NodeA", proxy: proxy, includeIPv6: false, cache: cache, coordinator: coordinator,
            stabilityIntervalMilliseconds: 0,
            profileFetch: profileFetch, pageFetch: pageFetch,
            onEvent: { await eventsA.append($0) })
        async let outcomeB: BatchIPQualityOutcome = BatchIPQualityProbe.checkNodeMerged(
            nodeName: "NodeB", proxy: proxy, includeIPv6: false, cache: cache, coordinator: coordinator,
            stabilityIntervalMilliseconds: 0,
            profileFetch: profileFetch, pageFetch: pageFetch,
            onEvent: { await eventsB.append($0) })
        let outcomeAValue = try await outcomeA
        let outcomeBValue = try await outcomeB
        let outcomes = [outcomeAValue, outcomeBValue]
        for outcome in outcomes {
            guard case let .succeeded(report) = outcome else {
                Issue.record("Expected merged worker success")
                continue
            }
            #expect(report.fraudScore == 12 && report.ipType == .residential)
        }
        for collector in [eventsA, eventsB] {
            let events = await collector.snapshot()
            let profileIndex = events.firstIndex { if case .nodeProfileCompleted = $0 { return true }; return false }
            let inspectionIndex = events.firstIndex { if case .nodeInspectionCompleted = $0 { return true }; return false }
            let targetRecords = events.compactMap { event -> (BatchAIUnlockTarget, NodeTargetCheckRecord)? in
                if case let .nodeTargetCompleted(_, target, record) = event { return (target, record) }
                return nil
            }
            #expect(targetRecords.count == 4)
            let googleRecord = targetRecords.first { $0.0 == .googleLocation }?.1
            let geminiRecord = targetRecords.first { $0.0 == .geminiAndGoogle }?.1
            #expect(googleRecord?.result == .regionSupported("US"))
            #expect(geminiRecord?.result == .regionSupported("USA"))
            #expect(geminiRecord?.googleLocation == googleRecord?.result)
            #expect(googleRecord?.observedIP == nil)
            #expect(targetRecords.first { $0.0 == .chatGPT }?.1.observedIP == "192.0.2.50")
            #expect(targetRecords.first { $0.0 == .claude }?.1.observedIP == "192.0.2.50")
            #expect(profileIndex != nil && inspectionIndex != nil && profileIndex! < inspectionIndex!)
            #expect(!events.contains { if case .nodeCompleted = $0 { return true }; return false })
        }
        #expect(await profileCounter.count(BatchIPQualityProbe.ipQueryURL(for: "192.0.2.50")) == 1)
        // 2 nodes × (1 profile echo + 3 stability echoes); stability reuses profile metadata and adds no IPQuery.
        #expect(await profileCounter.count(BatchIPQualityProbe.ipv4EchoURL) == 8)
        #expect(await profileCounter.count(BatchIPQualityProbe.ipPureURL) == 2)
        #expect(await profileCounter.count(BatchIPQualityProbe.ipv6EchoURL) == 0)
        #expect(await profileCounter.count(BatchIPQualityProbe.ipWhoIsURL(for: "192.0.2.50")) == 1)
        #expect(await profileCounter.count(NodeDeepInspectionProbe.ripeNetworkInfoURL(for: "192.0.2.50")) == 1)
        #expect(await profileCounter.count(NodeDeepInspectionProbe.ripeRIRCountryURL(for: "192.0.2.50")) == 1)
        #expect(await profileCounter.count(NodeDeepInspectionProbe.ripePrefixOverviewURL(for: "192.0.2.0/24")) == 1)
        #expect(await profileCounter.count(NodeDeepInspectionProbe.dnsGooglePTRURL(for: "50.2.0.192.in-addr.arpa")) == 1)
        let profileURLs = await profileCounter.snapshot().keys
        let pageURLs = await pageCounter.snapshot().keys
        #expect(!profileURLs.contains { $0.contains("gemini.google.com") || $0.contains("youtube.com") || $0.contains("chatgpt.com") || $0.contains("claude.ai") })
        #expect(pageURLs.allSatisfy { $0.contains("gemini.google.com") || $0.contains("youtube.com") || $0.contains("chatgpt.com") || $0.contains("claude.ai") })
        // Google is fetched once per node and shared by Gemini + Google and Google Geo (2 nodes → 2 requests, not 4).
        #expect(await pageCounter.count(GeminiRegionProbe.googleLocationURL) == 2)
        #expect(await pageCounter.count(GeminiRegionProbe.url) == 2)
        #expect(await pageCounter.count(GeminiRegionProbe.chatGPTURL) == 2)
        #expect(await pageCounter.count(NetworkDiagnosticsProbe.claudeURL) == 2)
        let inspection = await eventsA.snapshot().compactMap { event -> NodeDeepInspectionReport? in
            if case let .nodeInspectionCompleted(_, report) = event { return report }
            return nil
        }.first
        #expect(inspection?.ripestat?.announcedPrefix == "192.0.2.0/24")
        #expect(inspection?.ripestat?.rirCountry == "JP")
        #expect(inspection?.ptrHostname == "host.example")
        #expect(inspection?.providerEvidences.count == 3)
        let stability = try #require(inspection?.stability)
        #expect(stability.samples.count == 3)
        #expect(stability.validSampleCount == 3)
        #expect(stability.verdict == .stable)
        #expect(stability.uniqueIPv4s == ["192.0.2.50"])
        #expect(stability.samples.allSatisfy {
            $0.ipv4 == "192.0.2.50" && $0.ipv6 == nil && $0.countryCode == "JP" && $0.asnNumber == "AS2527"
        })
    }

    @Test func batchStabilitySamplingRespectsIPv6MetadataAvoidsIPQueryAndHandlesFailure() async throws {
        let proxy = try #require(URL(string: "http://127.0.0.1:59205"))
        let v4 = "192.0.2.60"
        let v6 = "2001:db8::60"
        actor Counter {
            var counts: [String: Int] = [:]
            func hit(_ url: String) { self.counts[url, default: 0] += 1 }
            func count(_ url: String) -> Int { self.counts[url] ?? 0 }
        }
        let counter = Counter()
        let fetch: @Sendable (URL, String, Int) async throws -> GeminiPage = { _, target, _ in
            await counter.hit(target)
            let url = URL(string: target)!
            if target == BatchIPQualityProbe.ipv4EchoURL {
                return GeminiPage(url: url, status: 200, contentType: "application/json", html: #"{"ip":"192.0.2.60"}"#)
            }
            if target == BatchIPQualityProbe.ipv6EchoURL {
                return GeminiPage(url: url, status: 200, contentType: "application/json", html: #"{"ip":"2001:db8::60"}"#)
            }
            Issue.record("Stability must not fetch metadata: \(target)")
            throw URLError(.badURL)
        }
        let ipv6Result = await NodeDeepInspectionProbe.sampleStabilityOverProxy(
            proxy: proxy,
            includeIPv6: true,
            samples: 3,
            intervalMilliseconds: 0,
            knownMetadata: [v4: ExitStabilityIPMetadata(countryCode: "JP", asnNumber: "AS64512")],
            fetchIPQueryMetadata: false,
            failOnProxyError: false,
            fetch: fetch)
        guard case let .success(ipv6Report) = ipv6Result else {
            Issue.record("Expected stable report with IPv6 sampling")
            return
        }
        #expect(ipv6Report.samples.count == 3)
        #expect(ipv6Report.validSampleCount == 3)
        #expect(ipv6Report.verdict == .stable)
        #expect(ipv6Report.uniqueIPv4s == [v4] && ipv6Report.uniqueIPv6s == [v6])
        #expect(ipv6Report.samples.allSatisfy {
            $0.ipv4 == v4 && $0.ipv6 == v6 && $0.countryCode == "JP" && $0.asnNumber == "AS64512"
        })
        #expect(await counter.count(BatchIPQualityProbe.ipv4EchoURL) == 3)
        #expect(await counter.count(BatchIPQualityProbe.ipv6EchoURL) == 3)
        #expect(await counter.count(BatchIPQualityProbe.ipQueryURL(for: v4)) == 0)
        #expect(await counter.count(BatchIPQualityProbe.ipQueryURL(for: v6)) == 0)

        // Ownership metadata can enrich samples after sampling (e.g. IPv6 country/ASN from dual-stack evidence).
        let unenriched = ExitStabilityReport(sampledAt: Date(), samples: [
            .init(sampleIndex: 1, ipv4: v4, ipv6: v6, countryCode: nil, asnNumber: nil),
        ])
        let ownership = NodeDeepInspectionReport(
            nodeName: "Node",
            inspectedAt: Date(),
            primaryIPv4: v4,
            primaryIPv6: v6,
            alternateEgressIP: nil,
            providerEvidences: [],
            hasTypeConflict: false,
            hasGeoProviderConflict: false,
            rirBroadcastCountryMismatch: nil,
            ripestat: nil,
            ptrHostname: nil,
            dualStack: DualStackComparison(ipv4: v4, ipv4Country: "JP", ipv4ASN: "AS64512", ipv4Type: .residential,
                ipv6: v6, ipv6Country: "JP", ipv6ASN: "AS64512", ipv6Type: .residential),
            stability: nil)
        let enriched = NodeDeepInspectionProbe.enrichStability(unenriched, using: ownership)
        #expect(enriched.samples.first?.countryCode == "JP" && enriched.samples.first?.asnNumber == "AS64512")

        // A failed sample is recorded as invalid; the report is insufficient evidence, not stable.
        actor Flaky {
            var calls = 0
            func failOnSecondIPv4() -> Bool {
                self.calls += 1
                return self.calls == 2
            }
        }
        let flaky = Flaky()
        let flakyFetch: @Sendable (URL, String, Int) async throws -> GeminiPage = { _, target, _ in
            if target == BatchIPQualityProbe.ipv4EchoURL {
                if await flaky.failOnSecondIPv4() { throw URLError(.timedOut) }
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json", html: #"{"ip":"192.0.2.60"}"#)
            }
            Issue.record("Unexpected fetch: \(target)")
            throw URLError(.badURL)
        }
        let partial = await NodeDeepInspectionProbe.sampleStabilityOverProxy(
            proxy: proxy,
            includeIPv6: false,
            samples: 3,
            intervalMilliseconds: 0,
            fetchIPQueryMetadata: false,
            failOnProxyError: false,
            fetch: flakyFetch)
        guard case let .success(partialReport) = partial else {
            Issue.record("Expected failed sample to be represented in report")
            return
        }
        #expect(partialReport.samples.count == 3)
        #expect(partialReport.validSampleCount == 2)
        #expect(partialReport.samples[1].hasAnyEgress == false)
        #expect(partialReport.verdict == .insufficientEvidence)

        // Proxy-fatal echoes in batch mode also degrade to insufficient evidence instead of failing the node.
        let allFailed = await NodeDeepInspectionProbe.sampleStabilityOverProxy(
            proxy: proxy,
            includeIPv6: false,
            samples: 3,
            intervalMilliseconds: 0,
            fetchIPQueryMetadata: false,
            failOnProxyError: false,
            fetch: { _, _, _ in throw URLError(.cannotConnectToHost) })
        guard case let .success(failedReport) = allFailed else {
            Issue.record("Expected proxy failure to produce insufficient report")
            return
        }
        #expect(failedReport.samples.count == 3 && failedReport.validSampleCount == 0)
        #expect(failedReport.verdict == .insufficientEvidence)

        // Cancellation stops sampling without touching the network.
        let cancelledTask = Task {
            try? await Task.sleep(for: .milliseconds(30))
            return await NodeDeepInspectionProbe.sampleStabilityOverProxy(
                proxy: proxy,
                includeIPv6: true,
                samples: 3,
                intervalMilliseconds: 200,
                fetchIPQueryMetadata: false,
                failOnProxyError: false,
                fetch: { _, _, _ in
                    Issue.record("Cancelled stability sampling must not fetch")
                    throw URLError(.badURL)
                })
        }
        cancelledTask.cancel()
        let cancelled = await cancelledTask.value
        if case let .failure(error) = cancelled {
            #expect(error is CancellationError)
        } else {
            Issue.record("Expected cancellation failure")
        }
    }

    @Test func progressTracksSubtaskCompletionAndCancelKeepsProfile() throws {
        let report = try #require(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.5","fraudScore":9}"#.utf8)))
        var progress = BatchIPQualityProgress([
            BatchIPQualityNodeItem(nodeName: "A", orderIndex: 0),
            BatchIPQualityNodeItem(nodeName: "B", orderIndex: 1),
        ])
        progress.applyProfile("A", outcome: .succeeded(report), elapsedMs: 100)
        #expect(progress.completedCount == 0 && !progress.isAllCompleted)
        #expect(progress.items[0].status.report == report)
        progress.applyProfile("B", outcome: .failed(reason: .timeout), elapsedMs: 500)
        progress.cancel()
        #expect(progress.completedCount == 0 && !progress.isAllCompleted)
        #expect(progress.items[0].status.report == report)
        #expect(progress.items[1].status.isFailure)
        progress.resetForRetry(["A"])
        #expect(progress.items[0].status == .pending)
        progress.checking("A")
        #expect(progress.items[0].status == .checking)
    }

    @MainActor
    @Test func retrySaveMergesRecordsAndPrunesChangedExits() throws {
        let env = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { env.clean() }
        let model = env.model
        let source = BatchUnlockSource.group("Test")
        let nodes = ["A", "B"]
        model.proxyGroups = [ProxyGroup(name: source.name, type: "Selector", now: "A", all: nodes)]
        let selection = BatchUnlockCandidateBuilder.candidates(from: nodes, timedOutNodes: [], skipTimedOut: true)
        let run = BatchIPQualityRun(model: model, source: source, selection: selection, skipTimedOut: true, includeIPv6: false)
        let report1 = try #require(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.5","fraudScore":9}"#.utf8)))
        let report2 = try #require(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.6","fraudScore":20}"#.utf8)))
        let report3 = try #require(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.7","fraudScore":30}"#.utf8)))
        let recordA = NodeTargetCheckRecord(target: .chatGPT, result: .regionSupported("US"), googleLocation: nil, observedIP: "192.0.2.5", checkedAt: Date(), elapsedMs: 100)
        let recordB = NodeTargetCheckRecord(target: .claude, result: .regionSupported("US"), googleLocation: nil, observedIP: "192.0.2.6", checkedAt: Date(), elapsedMs: 120)
        let recordA2 = NodeTargetCheckRecord(target: .claude, result: .regionSupported("US"), googleLocation: nil, observedIP: "192.0.2.7", checkedAt: Date(), elapsedMs: 110)
        let stabilityA = ExitStabilityReport(sampledAt: Date(), samples: [
            .init(sampleIndex: 1, ipv4: "192.0.2.5", ipv6: nil, countryCode: "JP", asnNumber: "AS2527"),
            .init(sampleIndex: 2, ipv4: "192.0.2.5", ipv6: nil, countryCode: "JP", asnNumber: "AS2527"),
            .init(sampleIndex: 3, ipv4: "192.0.2.5", ipv6: nil, countryCode: "JP", asnNumber: "AS2527"),
        ])
        let inspectionA = NodeDeepInspectionReport(nodeName: "A", inspectedAt: Date(), primaryIPv4: "192.0.2.5", primaryIPv6: nil, alternateEgressIP: nil, providerEvidences: [], hasTypeConflict: false, hasGeoProviderConflict: false, rirBroadcastCountryMismatch: nil, ripestat: nil, ptrHostname: nil, dualStack: nil, stability: stabilityA)
        let inspectionB = NodeDeepInspectionReport(nodeName: "B", inspectedAt: Date(), primaryIPv4: "192.0.2.6", primaryIPv6: nil, alternateEgressIP: nil, providerEvidences: [], hasTypeConflict: false, hasGeoProviderConflict: false, rirBroadcastCountryMismatch: nil, ripestat: nil, ptrHostname: nil, dualStack: nil, stability: nil)
        var rows: [BatchIPQualityNodeItem] = [
            .init(nodeName: "A", orderIndex: 0, status: .completed(report: report1, elapsedMs: 10)),
            .init(nodeName: "B", orderIndex: 1, status: .failed(reason: .timeout, elapsedMs: 500)),
        ]
        model.ipQualityHistory.save(rows, targetChecksByNode: ["A": [.chatGPT: recordA]], deepInspectionsByNode: ["A": inspectionA], for: run)
        #expect(model.ipQualityHistory.lastCompleted(for: source, in: model)?.targetChecksByNode["A"]?[.chatGPT] == recordA)
        #expect(model.ipQualityHistory.lastCompleted(for: source, in: model)?.deepInspectionsByNode["A"] == inspectionA)
        #expect(model.ipQualityHistory.lastCompleted(for: source, in: model)?.deepInspectionsByNode["A"]?.stability == stabilityA)

        rows[1].status = .completed(report: report2, elapsedMs: 20)
        model.ipQualityHistory.save(
            rows,
            targetChecksByNode: ["A": [.chatGPT: recordA], "B": [.claude: recordB]],
            deepInspectionsByNode: ["A": inspectionA, "B": inspectionB],
            for: run)
        let retried = try #require(model.ipQualityHistory.lastCompleted(for: source, in: model))
        #expect(retried.targetChecksByNode["A"]?[.chatGPT] == recordA)
        #expect(retried.targetChecksByNode["B"]?[.claude] == recordB)
        #expect(retried.deepInspectionsByNode["A"] == inspectionA && retried.deepInspectionsByNode["B"] == inspectionB)

        rows[0].status = .completed(report: report3, elapsedMs: 15)
        model.ipQualityHistory.save(
            rows,
            targetChecksByNode: ["A": [.claude: recordA2], "B": [.claude: recordB]],
            deepInspectionsByNode: ["A": inspectionB, "B": inspectionB],
            for: run)
        let changed = try #require(model.ipQualityHistory.lastCompleted(for: source, in: model))
        #expect(changed.targetChecksByNode["A"]?[.chatGPT] == nil)
        #expect(changed.targetChecksByNode["A"]?[.claude] == recordA2)
        #expect(changed.deepInspectionsByNode["A"] == inspectionB)
        #expect(changed.targetChecksByNode["B"]?[.claude] == recordB)
    }

    @Test func aiAutoTriggerRequiresConfiguredSuccessAndEnvironment() {
        #expect(BatchIPQualityAIAutoTrigger.shouldAutoGenerate(aiConfigured: true, isCancelled: false, validNodeCount: 1, environmentValid: true))
        #expect(!BatchIPQualityAIAutoTrigger.shouldAutoGenerate(aiConfigured: false, isCancelled: false, validNodeCount: 1, environmentValid: true))
        #expect(!BatchIPQualityAIAutoTrigger.shouldAutoGenerate(aiConfigured: true, isCancelled: true, validNodeCount: 1, environmentValid: true))
        #expect(!BatchIPQualityAIAutoTrigger.shouldAutoGenerate(aiConfigured: true, isCancelled: false, validNodeCount: 0, environmentValid: true))
        #expect(!BatchIPQualityAIAutoTrigger.shouldAutoGenerate(aiConfigured: true, isCancelled: false, validNodeCount: 1, environmentValid: false))
    }

    @Test func unlockedCountSortAndAllUnlockedFilter() throws {
        let report = try #require(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.10","fraudScore":9}"#.utf8)))
        let items = ["Low", "High", "All"].enumerated().map { index, name in
            BatchIPQualityNodeItem(nodeName: name, orderIndex: index, status: .completed(report: report, elapsedMs: 10))
        }
        func record(_ target: BatchAIUnlockTarget, unlocked: Bool) -> NodeTargetCheckRecord {
            NodeTargetCheckRecord(
                target: target,
                result: unlocked ? .regionSupported("US") : .regionRestricted("CN"),
                googleLocation: nil,
                observedIP: nil,
                checkedAt: Date(),
                elapsedMs: 10)
        }
        let checks: [String: [BatchAIUnlockTarget: NodeTargetCheckRecord]] = [
            "Low": [.chatGPT: record(.chatGPT, unlocked: true)],
            "High": [.chatGPT: record(.chatGPT, unlocked: true), .claude: record(.claude, unlocked: true)],
            "All": Dictionary(uniqueKeysWithValues: BatchAIUnlockTarget.allCases.map { ($0, record($0, unlocked: true)) }),
        ]
        let sorted = BatchIPQualityCandidateBuilder.sortedItems(items, sortBy: .unlockedCount, targetChecks: checks)
        #expect(sorted.map(\.nodeName) == ["All", "High", "Low"])
        let allUnlocked = items.filter {
            BatchIPQualityFilter.allUnlocked.matches($0.status, targetChecks: checks[$0.nodeName] ?? [:])
        }
        #expect(allUnlocked.map(\.nodeName) == ["All"])
        #expect(!BatchIPQualityFilter.allUnlocked.matches(items[0].status, targetCheck: nil))
    }

    @Test func coordinatorCoolsDownOwnershipSources() async {
        let coordinator = BatchIPQualityFetchCoordinator()
        await coordinator.recordRateLimit(for: .ripeStat, retryAfterSeconds: 30)
        await coordinator.recordRateLimit(for: .dnsGoogle, retryAfterSeconds: 30)
        #expect(await coordinator.isCoolingDown(.ripeStat))
        #expect(await coordinator.isCoolingDown(.dnsGoogle))
        #expect(!(await coordinator.isCoolingDown(.ipPure)))
    }
}
