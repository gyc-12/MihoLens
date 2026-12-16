import Foundation
import Testing

@testable import MihoLens

@MainActor
struct LargeListSearchTests {
    @Test func logSearchPreservesCrossFieldMatchesAndTheEntireLiveOrPausedSnapshot() {
        let timestamp = Date(timeIntervalSince1970: 1_750_000_000)
        let logs = (0..<141).map { index in
            AppErrorLogEntry(timestamp: timestamp, source: .mihomo, level: " warn ",
                             message: "café-\(index) route")
        }
        let model = LogsViewModel()
        model.searchText = "\(ValueFormatter.dateTime(timestamp)) cafe"
        model.selectedSources = [.mihomo]
        model.selectedLevels = [.warning]
        model.updateVisibleLogs(from: logs, language: .zhHans)
        #expect(model.matchingLogs == logs)
        #expect(model.visibleLogs == Array(logs.prefix(120)))

        model.togglePause(currentLogs: logs)
        let new = AppErrorLogEntry(timestamp: timestamp, source: .mihomo, level: "warning", message: "café-140 replacement")
        model.searchText = "cafe-140"
        model.updateVisibleLogs(from: [new], language: .zhHans)
        #expect(model.matchingLogs == [logs[140]])
        model.togglePause(currentLogs: [new])
        model.updateVisibleLogs(from: [new], language: .zhHans)
        #expect(model.matchingLogs == [new])

        model.searchText = "replaZZ"
        model.updateVisibleLogs(from: [new], language: .zhHans)
        model.searchText = "replacement"
        model.updateVisibleLogs(from: [new], language: .zhHans)
        #expect(model.matchingLogs == [new])
    }

    @Test func logSearchTextCacheDoesNotCrossLanguageOrTruncateOversizeText() {
        let model = LogsViewModel()
        let entry = AppErrorLogEntry(level: "info", message: "constant immutable body")
        var renderings = 0
        func lookup(_ query: String, language: AppLanguage, label: String) {
            model.searchText = query
            model.updateVisibleLogs(from: [entry], language: language, searchTextContent: { _ in
                renderings += 1
                return label
            }, normalizedLevel: { $0 }, levelFilter: { _ in .info })
        }
        lookup("甲", language: .zhHans, label: "甲 配置")
        lookup("配置", language: .zhHans, label: "甲 配置")
        #expect(model.matchingLogs == [entry] && renderings == 1)
        lookup("english", language: .en, label: "English label")
        #expect(model.matchingLogs == [entry] && renderings == 2)
        lookup("配置", language: .en, label: "English label")
        #expect(model.matchingLogs.isEmpty && renderings == 2)

        let original = String(repeating: "x", count: 2 * 1024 * 1024) + " tail annotation"
        let oversized = AppErrorLogEntry(level: "info", message: original)
        var oversizeRenders = 0
        for query in ["tail", "annotation"] {
            model.searchText = query
            model.updateVisibleLogs(from: [oversized], language: .en, searchTextContent: { log in
                oversizeRenders += 1
                return log.message
            }, normalizedLevel: { $0 }, levelFilter: { _ in .info })
            #expect(model.matchingLogs == [oversized])
        }
        #expect(oversizeRenders == 2)
    }

    @Test func ruleSearchPreservesDuplicateOrderPolicyNormalizationAndIndependentTypeCounts() throws {
        let hits = try JSONDecoder().decode(RuleStatistics.self, from: Data(#"{"hitCount":7}"#.utf8))
        let topHits = try JSONDecoder().decode(RuleStatistics.self, from: Data(#"{"hitCount":11}"#.utf8))
        let first = RuleItem(type: "DomainSuffix", payload: "café.example", proxy: " Japan ", index: 0,
                             nativeEntry: NativeRuleEntry(index: 0, raw: "DOMAIN-SUFFIX,café.example,Japan # custom", isCustom: true),
                             statistics: hits)
        let second = RuleItem(type: "DomainSuffix", payload: "café.example", proxy: " Japan ", index: 1,
                              nativeEntry: NativeRuleEntry(index: 1, raw: "DOMAIN-SUFFIX,café.example,Japan", isCustom: false),
                              statistics: hits)
        let ip = RuleItem(type: "IP-CIDR", payload: "192.0.2.0/24", proxy: "Japan", index: 2, statistics: topHits)
        let direct = RuleItem(type: "MATCH", payload: nil, proxy: "DIRECT", index: 3)
        let items = [first, second, ip, direct]
        let model = RulesViewModel()
        model.filterText = "CAFE"
        model.groupByPolicy = true
        model.updateVisibleRules(items: items, providers: [:])
        #expect(model.output.rules == [first, second])
        #expect(model.output.groups == [RuleGroup(policy: "Japan", rules: [first, second])])
        #expect(Set(model.output.policyOptions.map(\.name)) == ["", "Japan", "DIRECT"])

        model.filterText = ""
        model.policyFilter = RulePolicyOption(name: "Japan")
        model.typeFilter = .domain
        model.updateVisibleRules(items: items, providers: [:])
        #expect(model.output.rules == [first, second])
        #expect(model.output.typeCounts == [.all: 3, .domain: 2, .ip: 1])

        model.typeFilter = .all
        model.sortByHits = true
        model.updateVisibleRules(items: items, providers: [:])
        #expect(model.output.rules == [ip, first, second])
        model.filterText = "#2"
        model.updateVisibleRules(items: items, providers: [:])
        #expect(model.output.rules == [second])

        model.resetFilters()
        model.filterText = "profile"
        model.updateVisibleRules(items: items, providers: [:], source: "New Profile.yaml")
        #expect(model.output.rules == [ip, first, second, direct])
        model.customOnly = true
        model.updateVisibleRules(items: items, providers: [:], source: "New Profile.yaml")
        #expect(model.output.rules == [first])
        #expect(model.output.policyOptions == [.all, RulePolicyOption(name: "Japan")])
    }

    private final class SearchScopeFixture {
        var isCurrent = true
    }

    @Test func largeRuleSearchDiscardsSupersededQueriesAndChangedSource() async throws {
        let items = (0..<2_200).map { (index: Int) in
            RuleItem(type: "Domain", payload: "fixture-\(index).example", proxy: "DIRECT", index: index)
        }
        let model = RulesViewModel()
        model.filterText = "fixture-21"
        let old = try #require(model.scheduleVisibleRules(items: items, providers: [:]))
        model.filterText = "fixture-2199"
        let latest = try #require(model.scheduleVisibleRules(items: items, providers: [:]))
        await old.value
        await latest.value
        #expect(old.isCancelled)
        #expect(model.output.rules == [items[2199]])

        let scope = SearchScopeFixture()
        model.filterText = "fixture-2198"
        let formerProfile = try #require(model.scheduleVisibleRules(items: items, providers: [:]) { scope.isCurrent })
        scope.isCurrent = false
        await formerProfile.value
        #expect(model.output.rules == [items[2199]])
        model.cancelSearch(clearRows: true)
        #expect(model.output.rules.isEmpty)
    }

    @Test func largeLogSearchDiscardsSupersededQueriesAndChangedSession() async throws {
        let logs = (0..<1_200).map { index in AppErrorLogEntry(level: "info", message: "fixture-\(index)!") }
        let model = LogsViewModel()
        model.searchText = "fixture-110"
        let old = try #require(model.scheduleVisibleLogs(from: logs, language: .zhHans))
        model.searchText = "fixture-1199!"
        let latest = try #require(model.scheduleVisibleLogs(from: logs, language: .zhHans))
        #expect(model.isSearchPending)
        await old.value
        await latest.value
        #expect(old.isCancelled && !model.isSearchPending)
        #expect(model.matchingLogs == [logs[1199]])

        let scope = SearchScopeFixture()
        model.searchText = "fixture-1198!"
        let formerTarget = try #require(model.scheduleVisibleLogs(from: logs, language: .zhHans) { scope.isCurrent })
        scope.isCurrent = false
        await formerTarget.value
        #expect(!model.isSearchPending)
        #expect(model.matchingLogs == [logs[1199]])
    }
}
