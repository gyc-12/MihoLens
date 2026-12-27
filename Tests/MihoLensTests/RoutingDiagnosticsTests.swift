import AppKit
import Foundation
import SwiftUI
import Testing

@testable import MihoLens

final class DiagnosticsTestCore: MihomoControlling, @unchecked Sendable {
    var status: CoreLifecycleStatus { .running(pid: 12345) }
    var isRunning: Bool { true }
    let detectedBinaryPath: String?
    init(detectedBinaryPath: String? = nil) { self.detectedBinaryPath = detectedBinaryPath }
    func validateConfigAsync(configPath: String) async throws {}
    func startAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus { self.status }
    func restartAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus { self.status }
    func stop() {}
    func stopAsync() async {}
}

@MainActor
struct RoutingDiagnosticsTests {
    @Test func pollingKeepsMeasurementTimeAndAcceptsEqualDelayAtNewTime() throws {
        let json = #"{"name":"Auto","all":["DIRECT"],"history":[{"delay":"87","time":"2026-11-22T01:00:00.123456789Z"},{"delay":87,"time":"2026-11-22T01:02:00Z"}]}"#
        let group = try JSONDecoder().decode(ProxyGroup.self, from: Data(json.utf8))
        let once = ProxyLatencySample.merge(api: group.latencyHistory, previous: [])
        let twice = ProxyLatencySample.merge(api: group.latencyHistory, previous: once)
        #expect(once == twice)
        #expect(twice.count == 2 && twice.map(\.delay) == [87, 87])
        #expect(twice[0].time != twice[1].time)
        #expect(twice[0].time != nil)
        #expect(twice.last?.isStale(now: Date(timeIntervalSince1970: 1795310400), interval: 60) == true)
    }

    @Test func matchingSnapshotsStillNormalizeUnsortedAndRepeatedTimes() {
        let samples = [3, 1, 2, 1].map { ProxyLatencySample(delay: $0, time: Date(timeIntervalSince1970: Double($0))) }
        let result = ProxyLatencySample.merge(api: samples, previous: samples)
        #expect(result.map(\.delay) == [1, 2, 3])
    }

    @Test func olderAPIHistoryDoesNotReplaceManualResultAndMissingTimeStaysUnknown() throws {
        let date = Date(timeIntervalSince1970: 1000)
        let manual = ProxyLatencySample(delay: 21, time: date, testURL: "http://127.0.0.1/check")
        let old = ProxyLatencySample(delay: 80, time: date.addingTimeInterval(-30))
        let merged = ProxyLatencySample.merge(api: [old], previous: [manual])
        #expect(merged.last == manual)
        let same = ProxyLatencySample.merge(api: [ProxyLatencySample(delay: 21, time: date)], previous: merged)
        #expect(same.last?.testURL == manual.testURL)
        let noTime = try JSONDecoder().decode(ProxyGroup.self, from: Data(#"{"history":[{"delay":0},{"delay":"30","time":"invalid"}]}"#.utf8))
        #expect(noTime.latencyHistory.count == 2)
        #expect(noTime.latencyHistory.allSatisfy { $0.time == nil })
        #expect(ProxyLatencySample.merge(api: noTime.latencyHistory, previous: [manual]).last?.time == nil)
        #expect(LatencyAgeView(sample: noTime.latencyHistory.last, language: .en).text(now: .now) == "Time unknown")
    }

    @Test func decodesProviderTimesAndOptionalStatisticsWithoutInventingZero() throws {
        let node = try JSONDecoder().decode(ProviderProxyNode.self, from: Data(#"{"name":"Node","history":[{"delay":44,"time":"2026-11-22T01:00:00Z"}]}"#.utf8))
        #expect(node.latencyHistory.first?.time != nil)
        let summary = try JSONDecoder().decode(RulesSummary.self, from: Data(#"{"rules":[{"type":"Match","payload":"","proxy":"DIRECT","extra":{"hitCount":18446744073709551615,"hitAt":"2026-11-22T01:00:00Z","missCount":0,"missAt":"0001-01-01T00:00:00Z"}},{"type":"Domain","payload":"example.com","proxy":"DIRECT"}]}"#.utf8))
        #expect(summary.rules[0].statistics?.hitCount == UInt64.max)
        #expect(summary.rules[0].statistics?.hitAt != nil)
        #expect(summary.rules[0].statistics?.missAt == nil)
        #expect(summary.rules[0].index == 0)
        #expect(summary.rules[1].statistics == nil)
    }

    @Test func decodesConnectionMetadataAndRetainsDuplicateRuleCandidates() throws {
        let connection = try self.connection()
        #expect(connection.metadata?.sourcePort == "52123")
        #expect(connection.metadata?.destinationPort == "443")
        #expect(connection.metadata?.process == "Safari")
        #expect(connection.metadata?.dnsMode == "fake-ip")
        #expect(connection.metadata?.sniffHost == "example.com")
        let rules = [
            NativeRuleEntry(index: 0, raw: "DOMAIN-SUFFIX,EXAMPLE.COM,Group", isCustom: false).item,
            NativeRuleEntry(index: 1, raw: "DOMAIN-SUFFIX,example.com,DIRECT", isCustom: true).item,
            NativeRuleEntry(index: 2, raw: "DOMAIN,example.com,Group", isCustom: false).item,
        ]
        #expect(ConnectionRuleMatcher.candidates(for: connection, in: rules).map(\.nativeEntry?.index) == [0, 1])
    }

    @Test func nativeStatisticsRequireActiveMatchingFileAndSortingIsPresentationOnly() throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.clean() }
        let model = environment.model
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        let runtime = try self.runtimeRules()
        model.ruleItems = runtime
        #expect(model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems[0].statistics?.hitCount == 4)
        let viewModel = RulesViewModel()
        viewModel.sortByHits = true
        viewModel.updateVisibleRules(items: model.displayedRuleItems, providers: [:])
        #expect(viewModel.output.rules.map(\.nativeEntry?.index) == [1, 0, 2])
        #expect(model.nativeRuleDocument?.entries.map(\.index) == [0, 1, 2])
        model.defaults.removeObject(forKey: model.lastSuccessfulConfigPathKey)
        #expect(model.displayedRuleItems.allSatisfy { $0.statistics == nil })
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        model.ruleItems = Array(runtime.reversed())
        #expect(model.displayedRuleItems.allSatisfy { $0.statistics == nil })
    }

    @Test func singleRuleNavigationOpensEditorOnlyAfterDismissalAndRemoteRemainsReadOnly() throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.clean() }
        let model = environment.model
        model.controller = "127.0.0.1:1"
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        model.ruleItems = try self.runtimeRules()
        let connection = try self.connection()
        model.navigateToConnectionRules(connection)
        #expect(model.nativeRuleEditorContext == nil)
        model.completeConnectionRuleNavigation()
        #expect(model.nativeRuleEditorContext?.entry.index == 0)
        model.nativeRuleEditorContext = nil
        model.completeConnectionRuleNavigation()
        #expect(model.nativeRuleEditorContext == nil)
        let machine = RemoteMachine(name: "Test", host: "127.0.0.1", port: 1)
        model.remoteMachineStore.machines = [machine]
        model.remoteMachineStore.activeTargetID = machine.id
        #expect(model.isRemoteTarget)
        model.navigateToConnectionRules(connection)
        model.completeConnectionRuleNavigation()
        #expect(model.nativeRuleEditorContext == nil)
        #expect(model.displayedRuleItems.first?.statistics?.hitCount == 4)
    }

    @Test func localHealthcheckConfigurationAndTargetResetDoNotLeakIntoRemote() throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.clean() }
        let model = environment.model
        let yaml = "proxy-groups: [{name: Auto, type: url-test, proxies: [DIRECT], url: 'http://127.0.0.1/check', interval: 120, lazy: false}]\nrules: ['MATCH,DIRECT']\n"
        try Data(yaml.utf8).write(to: environment.config)
        model.refreshNativeRuleDocument()
        model.ruleItems = [RuleItem(type: "Match", payload: "", proxy: "DIRECT", index: 0)]
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        let group = ProxyGroup(name: "Auto", type: "URLTest", all: ["DIRECT"])
        #expect(model.healthcheckSettings(for: group).interval == 120)
        #expect(model.healthcheckSettings(for: group).lazy == false)
        let machine = RemoteMachine(name: "Remote", host: "127.0.0.1", port: 1)
        model.remoteMachineStore.machines = [machine]
        model.remoteMachineStore.activeTargetID = machine.id
        #expect(model.healthcheckSettings(for: group).interval == nil)
        model.applyMeasuredNodeDelays(["DIRECT": 22], testURL: "http://127.0.0.1/check")
        #expect(model.proxyLatencyHistory["DIRECT"]?.last?.time != nil)
        model.clearProxyPresentation()
        #expect(model.proxyLatencyHistory.isEmpty && model.proxyDelaySamples.isEmpty)
    }

    private func runtimeRules() throws -> [RuleItem] {
        try JSONDecoder().decode(RulesSummary.self, from: Data(#"{"rules":[{"index":0,"type":"DomainSuffix","payload":"example.com","proxy":"OpenAI","extra":{"hitCount":4,"hitAt":"2026-11-22T01:00:00Z"}},{"index":1,"type":"RuleSet","payload":"examples","proxy":"OpenAI","extra":{"hitCount":100,"hitAt":"2026-11-22T01:02:00Z"}},{"index":2,"type":"Match","payload":"","proxy":"DIRECT","extra":{"hitCount":0}}]}"#.utf8)).rules
    }

    private func connection() throws -> ConnectionSummary {
        try JSONDecoder().decode(ConnectionSummary.self, from: Data(#"{"id":"fixture","upload":1234,"download":56789,"start":"2026-11-22T01:00:00Z","rule":"DomainSuffix","rulePayload":"example.com","chains":["DIRECT","OpenAI"],"metadata":{"network":"tcp","sourceIP":"127.0.0.1","sourcePort":52123,"destinationIP":"1.2.3.4","destinationPort":"443","host":"www.example.com","process":"Safari","processPath":"/Applications/Safari.app/Contents/MacOS/Safari","dnsMode":"fake-ip","sniffHost":"example.com","inboundName":"Mixed"}}"#.utf8))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderDiagnosticsForVisualReview() async throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.clean() }
        let model = environment.model
        model.controller = "127.0.0.1:1"
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        model.ruleItems = try self.runtimeRules()
        let connection = try self.connection()
        model.connectionsStore.applySnapshot([connection])
        model.proxyGroups = [ProxyGroup(name: "OpenAI", type: "URLTest", now: "DIRECT", fixed: "Hong Kong", all: ["DIRECT", "Hong Kong", "US Premium"], testUrl: "https://www.gstatic.com/generate_204", interval: 120, lazy: true)]
        model.applyMeasuredNodeDelays(["DIRECT": 24, "Hong Kong": 89, "US Premium": 152], testURL: "https://www.gstatic.com/generate_204", measuredAt: Date().addingTimeInterval(-180))
        let root = ProxyGroupsViewModel()
        root.updateFilteredProxyGroups(from: model.proxyGroups, hideHiddenGroups: false, currentMode: .rule)
        model.statusBarDisplayMode = .iconOnly
        for language in AppLanguage.allCases {
            model.uiLanguage = language
            for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                let sheetSize = CGSize(width: MenuBarLayoutTokens.Sheet.wideWidth, height: MenuBarLayoutTokens.Sheet.height)
                try self.render(ConnectionDetailView(snapshot: connection).environmentObject(model).environmentObject(model.connectionsStore).environmentObject(model.proxyStore).environment(\.colorScheme, scheme).defaultAppStorage(model.defaults), size: sheetSize, scheme: scheme, path: directory.appendingPathComponent("connection-\(language.rawValue)-\(name).png"))
                let checklist = RouteChecklist()
                checklist.input = "example.test => Work\nmedia.test => DIRECT"
                await checklist.run(valid: { true }) { target in
                    guard let query = DomainRouteQuery.parse(target) else { return .invalidDomain }
                    return .matched(.init(query: query, mode: .rule, ruleType: "Match", rulePayload: nil,
                                          policy: "Work", chain: ["Work", "Hong Kong"],
                                          finalNode: "Hong Kong", finalNodeType: nil, dialError: nil))
                }
                try self.render(RouteChecklistView(checklist: checklist, session: model.controllerSessionID,
                                                    available: true, back: {})
                    .environmentObject(model).environment(\.colorScheme, scheme).defaultAppStorage(model.defaults),
                    size: CGSize(width: 460, height: sheetSize.height), scheme: scheme,
                    path: directory.appendingPathComponent("batch-route-\(language.rawValue)-\(name).png"))
                try self.render(ProxyGroupDetailView(name: "OpenAI").environmentObject(model).environmentObject(model.proxyStore).environment(\.colorScheme, scheme).defaultAppStorage(model.defaults), size: sheetSize, scheme: scheme, path: directory.appendingPathComponent("group-\(language.rawValue)-\(name).png"))
                try self.render(ScrollView { RulesTabView().environmentObject(model).environmentObject(model.proxyStore) }.environment(\.colorScheme, scheme).defaultAppStorage(model.defaults), size: CGSize(width: MenuBarLayoutTokens.contentWidth, height: 460), scheme: scheme, path: directory.appendingPathComponent("hits-\(language.rawValue)-\(name).png"))
                try self.render(ScrollView { ProxyTabView(rootViewModel: root).environmentObject(model).environmentObject(model.proxyStore).environmentObject(model.trafficStore).environmentObject(model.connectionsStore) }.environment(\.colorScheme, scheme).defaultAppStorage(model.defaults), size: CGSize(width: MenuBarLayoutTokens.contentWidth, height: 680), scheme: scheme, path: directory.appendingPathComponent("proxy-panel-\(language.rawValue)-\(name).png"))
            }
        }
    }

    private func render<Content: View>(_ content: Content, size: CGSize, scheme: ColorScheme, path: URL) throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let host = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: path)
    }
}

extension RoutingDiagnosticsTests {
    @Test func egressIntelligenceCombinesCountryTypeFlagsAndAbuseScores() throws {
        let info = try #require(NetworkDiagnosticsProbe.decodeEgressInfo(from: #"{"ip":"192.0.2.1","country":"JP","org":"Example ISP"}"#))
        func classify(_ object: String) throws -> EgressIPIntelligence { try #require(EgressIPIntelligence.classify(Data(object.utf8), for: info)) }
        let clean = try classify(#"{"asn":{"asn":64500,"type":"isp","country":"jp","org":"Example ISP"},"location":{"country_code":"JP"},"is_proxy":false}"#)
        #expect(clean.ipType == .residential && clean.ipOrigin == .native(country: "JP") && clean.riskLevel == .clean)
        #expect(clean.asnNumber == "AS64500" && clean.asnOrg == "Example ISP")
        let hosted = try classify(#"{"is_datacenter":true,"is_vpn":true,"is_proxy":true,"asn":{"type":"isp","country":"us"},"location":{"country_code":"JP"}}"#)
        #expect(hosted.ipOrigin == .broadcast(asnCountry: "US", locationCountry: "JP") && hosted.ipType == .hosting)
        #expect(hosted.riskLevel == .moderate && Set(hosted.riskFlags) == [.vpn, .proxy, .datacenter])
        let scored = try classify(#"{"company":{"type":"business","abuser_score":"0.1016 (High)"},"asn":{"country":"invalid"},"location":{"country_code":"JP"}}"#)
        #expect(scored.ipType == .business && scored.riskLevel == .high && scored.abuserScore == "0.1016 (High)" && scored.ipOrigin == .unknown)
        let tor = try classify(#"{"is_tor":true,"is_abuser":true,"asn":{"type":"education"}}"#)
        #expect(tor.ipType == .education && tor.riskLevel == .high && Set(tor.riskFlags) == [.tor, .abuser])
        #expect(EgressIPIntelligence.classify(Data("{}".utf8), for: info) == nil)
        #expect(EgressIPIntelligence.classify(Data(#"{"ip":"198.51.100.2","is_tor":true}"#.utf8), for: info) == nil)
        #expect(EgressIPIntelligence.fallback(org: "AS24940 Hetzner Online")?.ipType == .hosting)
        #expect(EgressIPIntelligence.fallback(org: "Local broadband") == nil)

        let pureNative = try classify(#"{"ip":"192.0.2.1","asn":2527,"asOrganization":"Sony Network Communications Inc.","countryCode":"JP","fraudScore":12,"isResidential":true,"isBroadcast":false}"#)
        #expect(pureNative.ipType == .residential && pureNative.ipOrigin == .native(country: "JP") && pureNative.riskLevel == .clean)
        #expect(pureNative.asnNumber == "AS2527" && pureNative.abuserScore == "12/100")

        let pureBroadcast = try classify(#"{"ip":"192.0.2.1","asn":13335,"asOrganization":"Cloudflare, Inc.","countryCode":"JP","fraudScore":75,"isResidential":false,"isBroadcast":true}"#)
        #expect(pureBroadcast.ipType == .hosting && pureBroadcast.ipOrigin == .broadcast(asnCountry: nil, locationCountry: "JP") && pureBroadcast.riskLevel == .high)

        let ipQueryRes = try classify(#"{"ip":"192.0.2.1","isp":{"asn":"AS2527","org":"Sony Network Communications Inc.","isp":"Sony Network Communications Inc."},"location":{"country_code":"JP"},"risk":{"is_mobile":false,"is_vpn":false,"is_tor":false,"is_proxy":false,"is_datacenter":false,"risk_score":0}}"#)
        #expect(ipQueryRes.ipType == .residential && ipQueryRes.riskLevel == .clean && ipQueryRes.asnNumber == "AS2527" && ipQueryRes.abuserScore == "0/100")
    }

    @Test(arguments: [200, 429, 408]) func egressPublishesBaseBeforeOneSameProxyLookup(status: Int) async throws {
        struct Controller: MihomoAPITransporting {
            func request<Value: Decodable>(_ endpoint: Endpoint) async throws -> Value {
                guard case .getConfigs = endpoint else { throw APIError.invalidURL }
                return try JSONDecoder().decode(Value.self, from: Data(#"{"mixed-port":9876}"#.utf8))
            }
            func requestNoResponse(_ endpoint: Endpoint) async throws {}
        }
        actor Observations {
            var calls: [String] = [], base: [EgressCheckResult] = []
            func record(_ url: String) { calls.append(url) }
            func publish(_ value: EgressCheckResult) { base.append(value) }
        }
        let seen = Observations()
        let pureURL = NetworkDiagnosticsProbe.ipPureURL
        let queryURL = NetworkDiagnosticsProbe.ipQueryBaseURL + "192.0.2.10"
        let result = await NetworkDiagnosticsProbe.checkEgress(client: Controller(), host: "127.0.0.1", fetch: { proxy, target in
            #expect(proxy.host == "127.0.0.1" && proxy.port == 9876)
            await seen.record(target)
            var body = "{}", code = 200
            switch target {
            case NetworkDiagnosticsProbe.ipInfoURL: code = 503
            case NetworkDiagnosticsProbe.ipv4FallbackURL: body = #"{"ip":"192.0.2.10"}"#
            case NetworkDiagnosticsProbe.ipv6URL: body = #"{"ip":"2001:db8::1"}"#
            case pureURL:
                #expect(await !seen.base.isEmpty)
                if status == 408 { throw URLError(.timedOut) }
                code = status
                body = #"{"ip":"192.0.2.10","asn":2527,"countryCode":"JP","isResidential":true,"isBroadcast":false,"fraudScore":5}"#
            case queryURL:
                if status == 408 { throw URLError(.timedOut) }
                code = status
                body = "{}"
            default: Issue.record("Unexpected URL: \(target)"); throw URLError(.badURL)
            }
            return GeminiPage(url: URL(string: target)!, status: code, contentType: "application/json", html: body)
        }, onBase: { await seen.publish($0) })
        guard case let .resolved(v4, v6) = result else { Issue.record("Expected base IPs"); return }
        #expect(v4?.ip == "192.0.2.10" && v6 == "2001:db8::1")
        #expect(v4?.intelligence?.riskLevel == (status == 200 ? .clean : nil))
        #expect(v4?.intelligence?.ipOrigin == (status == 200 ? .native(country: "JP") : nil))
        #expect(await seen.calls.filter { $0 == pureURL }.count == 1)
        #expect(await seen.calls.filter { $0 == queryURL }.count == (status == 200 ? 0 : 1))
    }

    @Test func egressFallsBackToIPQueryWhenIPPureMismatchesIP() async throws {
        struct Controller: MihomoAPITransporting {
            func request<Value: Decodable>(_ endpoint: Endpoint) async throws -> Value {
                guard case .getConfigs = endpoint else { throw APIError.invalidURL }
                return try JSONDecoder().decode(Value.self, from: Data(#"{"mixed-port":9876}"#.utf8))
            }
            func requestNoResponse(_ endpoint: Endpoint) async throws {}
        }
        let queryURL = NetworkDiagnosticsProbe.ipQueryBaseURL + "92.202.243.31"
        let result = await NetworkDiagnosticsProbe.checkEgress(client: Controller(), host: "127.0.0.1", fetch: { _, target in
            switch target {
            case NetworkDiagnosticsProbe.ipInfoURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json",
                                  html: #"{"ip":"92.202.243.31","country":"JP","org":"AS2527 Sony Network Communications Inc."}"#)
            case NetworkDiagnosticsProbe.ipv6URL:
                return GeminiPage(url: URL(string: target)!, status: 503, contentType: "", html: "")
            case NetworkDiagnosticsProbe.ipPureURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json",
                                  html: #"{"ip":"104.28.224.153","isResidential":false,"isBroadcast":false,"fraudScore":66}"#)
            case queryURL:
                return GeminiPage(url: URL(string: target)!, status: 200, contentType: "application/json",
                                  html: #"{"ip":"92.202.243.31","isp":{"asn":"AS2527","org":"Sony Network Communications Inc."},"risk":{"is_datacenter":false,"is_vpn":false,"is_proxy":false,"is_tor":false,"risk_score":0}}"#)
            default:
                throw URLError(.badURL)
            }
        })
        guard case let .resolved(v4, _) = result else { Issue.record("Expected IPv4"); return }
        let intel = try #require(v4?.intelligence)
        #expect(intel.ipType == .residential)
        #expect(intel.riskLevel == .clean)
        #expect(intel.asnNumber == "AS2527")
    }
}
