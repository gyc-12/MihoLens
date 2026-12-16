import Foundation
import Testing

@testable import MihoLens

private final class MutableRulesTestCore: MihomoControlling, @unchecked Sendable {
    var isRunning = true
    var status: CoreLifecycleStatus { self.isRunning ? .running(pid: 12345) : .stopped }
    var detectedBinaryPath: String? { nil }
    func validateConfigAsync(configPath: String) async throws {}
    func startAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus { self.status }
    func restartAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus { self.status }
    func stop() { self.isRunning = false }
    func stopAsync() async { self.isRunning = false }
}

@MainActor
struct RulesPerformanceTests {
    @Test(arguments: [
        (nil as String?, RulesTypeFilter.other), (" \n", .other), ("MATCH", .other),
        ("DomainSuffix", .domain), (" GEOSITE ", .domain), ("IP-CIDR6", .ip),
        ("SrcGeoIP", .ip), ("RULE-SET", .ruleSet), ("RuleSet", .ruleSet),
        ("RULE-SET-DOMAIN-IP", .ruleSet), ("DOMAIN-IP", .domain),
    ])
    func classificationHasOneCategoryAndKeepsPrecedence(type: String?, expected: RulesTypeFilter) {
        #expect(RulesTypeFilter.classify(type) == expected)
        #expect(RulesTypeFilter.all.matches(type))
        #expect(RulesTypeFilter.allCases.filter { $0 != .all && $0.matches(type) } == [expected])
    }

    @Test func countsUseClassificationAndSearchMatchesEachOptionalField() {
        let items = [
            RuleItem(type: "DomainSuffix", payload: "café.example", proxy: "香港", index: 0),
            RuleItem(type: "IP-CIDR", payload: "10.0.0.0/8", proxy: "DIRECT", index: 1),
            RuleItem(type: "RuleSet", payload: "examples", proxy: "OpenAI", index: 2),
            RuleItem(type: nil, payload: nil, proxy: nil, index: 3),
        ]
        let model = RulesViewModel()
        model.updateVisibleRules(items: items, providers: [:])
        #expect(model.output.typeCounts == [.all: 4, .domain: 1, .ip: 1, .ruleSet: 1, .other: 1])
        for (keyword, index) in [(" CAFE ", 0), ("domainsuffix", 0), ("香港", 0), ("10.0", 1), ("openai", 2)] {
            model.filterText = keyword
            model.updateVisibleRules(items: items, providers: [:])
            #expect(model.output.rules.map(\.index) == [index])
        }
        model.filterText = "example"
        model.typeFilter = .ruleSet
        model.updateVisibleRules(items: items, providers: [:])
        #expect(model.output.rules.map(\.index) == [2])
        #expect(model.output.typeCounts == [.all: 2, .domain: 1, .ruleSet: 1])
        model.policyFilter = RulePolicyOption(name: "香港")
        model.typeFilter = .domain
        model.updateVisibleRules(items: items, providers: [:])
        #expect(model.output.rules.map(\.index) == [0])
    }

    @Test func presentationCacheReusesArrayAndInvalidatesOnDirectStoreWrites() throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: MutableRulesTestCore())
        defer { environment.clean() }
        let model = environment.model
        let document = try #require(model.nativeRuleDocument)
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        model.proxyStore.ruleItems = document.entries.map(\.item)
        #expect(model.nativeRulesMatchRuntime)
        #expect(model.nativeRulesPresentationCache?.items == nil)
        let first = model.displayedRuleItems
        let key = try #require(model.nativeRulesPresentationCache?.key)
        model.proxyStore.ruleItems = document.entries.map(\.item)
        #expect(model.proxyStore.ruleItemsRevision == key.ruleItemsRevision)
        for _ in 0..<10 {
            #expect(model.nativeRulesMatchRuntime)
            let repeated = model.displayedRuleItems
            #expect(first.withUnsafeBufferPointer { $0.baseAddress } == repeated.withUnsafeBufferPointer { $0.baseAddress })
            #expect(model.nativeRulesPresentationCache?.key == key)
        }
        let statistics = try JSONDecoder().decode(RuleStatistics.self, from: Data(#"{"hitCount":42}"#.utf8))
        let rule = model.proxyStore.ruleItems[0]
        model.proxyStore.ruleItems[0] = RuleItem(
            type: rule.type, payload: rule.payload, proxy: rule.proxy, index: 17, statistics: statistics)
        #expect(model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems[0].index == 17)
        #expect(model.displayedRuleItems[0].statistics?.hitCount == 42)
        #expect(model.nativeRulesPresentationCache?.key.ruleItemsRevision != key.ruleItemsRevision)
        model.proxyStore.ruleItems.swapAt(0, 1)
        #expect(!model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems.allSatisfy { $0.statistics == nil })
        model.proxyStore.ruleItems.removeAll()
        #expect(!model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems == document.entries.map(\.item))
        model.ruleItems = document.entries.map(\.item)
        #expect(model.nativeRulesMatchRuntime)
    }

    @Test func documentAssignmentsInvalidateEvenWithSamePathAndRuleCount() throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: MutableRulesTestCore())
        defer { environment.clean() }
        let model = environment.model
        let original = try #require(model.nativeRuleDocument)
        model.ruleItems = original.entries.map(\.item)
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        #expect(model.nativeRulesMatchRuntime)
        _ = model.displayedRuleItems
        let revision = model.nativeRuleDocumentRevision
        model.nativeRuleDocument = original
        #expect(model.nativeRuleDocumentRevision == revision)
        let updated = try model.nativeRuleService.read(configURL: environment.config, data: Data(
            "rules: ['DOMAIN-SUFFIX,example.com,DIRECT', 'RULE-SET,examples,OpenAI', 'MATCH,DIRECT']\n".utf8))
        model.nativeRuleDocument = updated
        #expect(model.nativeRulesPresentationCache == nil)
        #expect(!model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems[0].proxy == "DIRECT")
        model.nativeRuleDocument = nil
        #expect(model.displayedRuleItems.isEmpty)
        #expect(!model.nativeRulesMatchRuntime)
        model.nativeRuleDocument = original
        #expect(model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems == original.entries.map(\.item))
        // Metadata changes count too, even when runtime rules and YAML bytes agree.
        model.nativeRuleDocument = NativeRuleDocument(
            configURL: original.configURL, originalData: original.originalData, entries: original.entries,
            policies: original.policies + ["Additional"], providerNames: original.providerNames, subRuleNames: [])
        #expect(model.nativeRuleDocumentRevision != revision)
        #expect(model.nativeRulesPresentationCache == nil)
        #expect(model.nativeRulesMatchRuntime)
    }

    @Test func runtimeTargetAndDefaultsChangesInvalidateWithoutNotifications() throws {
        let core = MutableRulesTestCore()
        let environment = try NativeRuleTestEnvironment(coreOverride: core)
        defer { environment.clean() }
        let model = environment.model
        let document = try #require(model.nativeRuleDocument)
        let statistics = try JSONDecoder().decode(RuleStatistics.self, from: Data(#"{"hitCount":9}"#.utf8))
        model.ruleItems = document.entries.map { entry in
            let item = entry.item
            return RuleItem(type: item.type, payload: item.payload, proxy: item.proxy, statistics: statistics)
        }
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        #expect(model.displayedRuleItems[0].statistics?.hitCount == 9)
        core.isRunning = false
        #expect(!model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems.allSatisfy { $0.statistics == nil })
        core.isRunning = true
        #expect(model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems[0].statistics?.hitCount == 9)
        model.defaults.set(environment.home.appendingPathComponent("other.yaml").path, forKey: model.lastSuccessfulConfigPathKey)
        #expect(!model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems.allSatisfy { $0.statistics == nil })
        model.defaults.removeObject(forKey: model.lastSuccessfulConfigPathKey)
        #expect(!model.nativeRulesMatchRuntime)
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        #expect(model.nativeRulesMatchRuntime)
        let machine = RemoteMachine(name: "Test", host: "127.0.0.1", port: 1)
        model.remoteMachineStore.machines = [machine]
        model.remoteMachineStore.activeTargetID = machine.id
        #expect(!model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems == model.ruleItems)
        model.remoteMachineStore.activeTargetID = nil
        #expect(model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems[0].nativeEntry == document.entries[0])
    }

    @Test func healthcheckCacheLoadsAllGroupsLazilyAndRefreshesWithDocument() throws {
        let core = MutableRulesTestCore()
        let environment = try NativeRuleTestEnvironment(coreOverride: core)
        defer { environment.clean() }
        let model = environment.model
        let data = Data("""
            proxy-groups:
              - {name: Auto, type: url-test, proxies: [DIRECT], url: 'https://example.com/check', interval: 120, lazy: false}
              - {name: Fallback, type: fallback, proxies: [DIRECT], interval: 240}
            rules: ['MATCH,DIRECT']
            """.utf8)
        model.nativeRuleDocument = try model.nativeRuleService.read(configURL: environment.config, data: data)
        model.ruleItems = [RuleItem(type: "Match", payload: "", proxy: "DIRECT")]
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        let auto = ProxyGroup(name: "Auto", type: "URLTest", all: ["DIRECT"])
        let fallback = ProxyGroup(name: "Fallback", type: "Fallback", all: ["DIRECT"])
        #expect(model.nativeHealthcheckCache == nil)
        #expect(model.healthcheckSettings(for: auto) == ProxyHealthcheckSettings(
            url: "https://example.com/check", interval: 120, lazy: false))
        let cache = try #require(model.nativeHealthcheckCache)
        #expect(cache.settings.count == 2)
        #expect(model.healthcheckSettings(for: fallback) == ProxyHealthcheckSettings(url: nil, interval: 240, lazy: true))
        #expect(model.nativeHealthcheckCache?.documentRevision == cache.documentRevision)
        let overridden = ProxyGroup(name: "Auto", type: "URLTest", all: ["DIRECT"],
                                    testUrl: "https://override.example/check", interval: 15, lazy: true)
        #expect(model.healthcheckSettings(for: overridden) == ProxyHealthcheckSettings(
            url: overridden.testUrl, interval: 15, lazy: true))
        #expect(model.healthcheckSettings(for: ProxyGroup(name: "Missing", all: [])) == ProxyHealthcheckSettings(
            url: nil, interval: nil, lazy: nil))
        model.pendingConfigChangeRestart = true
        #expect(model.healthcheckSettings(for: auto).interval == nil)
        model.pendingConfigChangeRestart = false
        core.isRunning = false
        #expect(model.healthcheckSettings(for: auto).interval == nil)
        core.isRunning = true
        #expect(model.healthcheckSettings(for: auto).interval == 120)
        model.defaults.removeObject(forKey: model.lastSuccessfulConfigPathKey)
        #expect(model.healthcheckSettings(for: auto).interval == nil)
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        let replacement = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "interval: 120", with: "interval: 360").utf8)
        model.nativeRuleDocument = try model.nativeRuleService.read(configURL: environment.config, data: replacement)
        #expect(model.nativeHealthcheckCache == nil)
        #expect(model.healthcheckSettings(for: auto).interval == 360)
        #expect(model.nativeHealthcheckCache?.documentRevision != cache.documentRevision)
        model.nativeRuleDocument = nil
        #expect(model.healthcheckSettings(for: auto).interval == nil)
        #expect(model.nativeHealthcheckCache == nil)
    }

    @Test func healthcheckCacheHitUsesParsedSettingsUntilDocumentChanges() throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: MutableRulesTestCore())
        defer { environment.clean() }
        let model = environment.model
        model.ruleItems = try #require(model.nativeRuleDocument).entries.map(\.item)
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        let cached = ProxyHealthcheckSettings(url: "https://cached.example/check", interval: 99, lazy: false)
        model.nativeHealthcheckCache = NativeHealthcheckCache(
            documentRevision: model.nativeRuleDocumentRevision, settings: ["Cached": cached])
        let group = ProxyGroup(name: "Cached", all: ["DIRECT"])
        for _ in 0..<10 {
            #expect(model.healthcheckSettings(for: group) == cached)
        }
        model.nativeRuleDocument = try model.nativeRuleService.read(configURL: environment.config, data: Data(
            "proxy-groups: [{name: Cached, type: select, proxies: [DIRECT], interval: 180}]\nrules: ['MATCH,DIRECT']\n".utf8))
        model.ruleItems = [RuleItem(type: "Match", payload: "", proxy: "DIRECT")]
        #expect(model.healthcheckSettings(for: group).interval == 180)
    }
}
