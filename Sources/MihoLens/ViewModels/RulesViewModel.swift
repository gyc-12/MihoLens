import Foundation
import SwiftUI

enum RulesTypeFilter: String, CaseIterable, Identifiable {
    case all
    case domain
    case ip
    case ruleSet
    case other

    var id: String {
        rawValue
    }

    var titleKey: String {
        switch self {
        case .all:
            "ui.rules.type.all"
        case .domain:
            "ui.rules.type.domain"
        case .ip:
            "ui.rules.type.ip"
        case .ruleSet:
            "ui.rules.type.ruleset"
        case .other:
            "ui.rules.type.other"
        }
    }

    func matches(_ type: String?) -> Bool {
        self == .all || self == Self.classify(type)
    }

    static func classify(_ type: String?) -> RulesTypeFilter {
        let normalized = type.trimmedOrEmpty.lowercased()
        guard !normalized.isEmpty else { return .other }

        if normalized.contains("rule-set") || normalized.contains("ruleset") {
            return .ruleSet
        }
        if normalized.contains("domain") || normalized.contains("geosite") {
            return .domain
        }
        if normalized.contains("ip") || normalized.contains("geoip") {
            return .ip
        }
        return .other
    }
}

struct RulePolicyOption: Hashable, Identifiable {
    let name: String

    var id: String {
        self.name
    }

    var isAll: Bool {
        self.name.isEmpty
    }

    static let all = RulePolicyOption(name: "")
}

struct RuleGroup: Equatable, Identifiable {
    let policy: String
    let rules: [RuleItem]

    var id: String {
        self.policy
    }
}

struct RulesGroupExpansionState: Equatable {
    var manualExpanded: Set<String> = []
    var collapsedWhileFiltered: Set<String> = []

    func isExpanded(_ policy: String, isFiltering: Bool) -> Bool {
        isFiltering
            ? !self.collapsedWhileFiltered.contains(policy)
            : self.manualExpanded.contains(policy)
    }

    mutating func toggle(_ policy: String, isFiltering: Bool) {
        if isFiltering {
            if !self.collapsedWhileFiltered.insert(policy).inserted {
                self.collapsedWhileFiltered.remove(policy)
            }
        } else {
            if !self.manualExpanded.insert(policy).inserted {
                self.manualExpanded.remove(policy)
            }
        }
    }

    mutating func resetFilterOverrides() {
        self.collapsedWhileFiltered.removeAll()
    }
}

struct PresentRulesOutput: Equatable {
    let rules: [RuleItem]
    let groups: [RuleGroup]
    let hasEditableRows: Bool
    let providerLookup: [String: ProviderDetail]
    let policyOptions: [RulePolicyOption]
    let typeCounts: [RulesTypeFilter: Int]

    static let empty = PresentRulesOutput(
        rules: [], groups: [], hasEditableRows: false, providerLookup: [:], policyOptions: [.all], typeCounts: [:])
}

@MainActor
final class RulesViewModel: ObservableObject {
    @Published var filterText: String = ""
    @Published var typeFilter: RulesTypeFilter = .all
    @Published var policyFilter: RulePolicyOption = .all
    @Published var customOnly: Bool = false
    @Published var groupByPolicy: Bool = false
    @Published var sortByHits: Bool = false
    @Published private(set) var output: PresentRulesOutput = .empty

    private let search = LatestSearchJob<PresentRulesOutput>()

    private var query: RuleListQuery {
        RuleListQuery(keyword: self.filterText.trimmed, typeFilter: self.typeFilter, policyFilter: self.policyFilter,
                      customOnly: self.customOnly, groupByPolicy: self.groupByPolicy, sortByHits: self.sortByHits)
    }

    var hasActiveFilters: Bool {
        !self.filterText.trimmed.isEmpty
            || self.typeFilter != .all
            || !self.policyFilter.isAll
            || self.customOnly
    }

    func resetFilters() {
        self.filterText = ""
        self.typeFilter = .all
        self.policyFilter = .all
        self.customOnly = false
    }

    func updateVisibleRules(items: [RuleItem], providers: [String: ProviderDetail],
                            source: String = "", customLabel: String = "") {
        self.search.cancel()
        if let output = self.query.present(items: items, providers: providers, source: source, customLabel: customLabel) {
            self.publish(output)
        }
    }

    @discardableResult
    func scheduleVisibleRules(items: [RuleItem], providers: [String: ProviderDetail],
                              source: String = "", customLabel: String = "",
                              isCurrentSource: @escaping @MainActor () -> Bool = { true }) -> Task<Void, Never>? {
        guard items.count >= 2_000 else {
            self.updateVisibleRules(items: items, providers: providers, source: source, customLabel: customLabel)
            return nil
        }
        let query = self.query
        return self.search.submit({
            query.present(items: items, providers: providers, source: source, customLabel: customLabel)
        }, publish: { [weak self] output in
            guard let self, self.query == query, isCurrentSource() else { return }
            self.publish(output)
        })
    }

    func cancelSearch(clearRows: Bool = false) {
        self.search.cancel()
        if clearRows && self.output != .empty { self.output = .empty }
    }

    private func publish(_ next: PresentRulesOutput) {
        if !self.policyFilter.isAll, !next.policyOptions.contains(self.policyFilter) {
            self.policyFilter = .all
        }
        if next != self.output { self.output = next }
    }
}

private struct RuleListQuery: Equatable, Sendable {
    let keyword: String
    let typeFilter: RulesTypeFilter
    let policyFilter: RulePolicyOption
    let customOnly: Bool
    let groupByPolicy: Bool
    let sortByHits: Bool

    func present(items: [RuleItem], providers: [String: ProviderDetail],
                 source: String, customLabel: String) -> PresentRulesOutput? {
        let keyword = self.keyword
        let hasText = !keyword.isEmpty
        let matchesSource = hasText && source.localizedStandardContains(keyword)
        let matchesCustom = hasText && customLabel.localizedStandardContains(keyword)
        let searchesLine = keyword.first == "#"

        // Rule type and policy strings repeat across a large rule set. Classify
        // and compare each distinct value once rather than reprocessing every row.
        var policies: [String?: (name: String, matches: Bool)] = [:]
        var types: [String?: (category: RulesTypeFilter, matches: Bool)] = [:]
        var policyNames: Set<String> = []
        var typeCounts: [RulesTypeFilter: Int] = [.all: 0]
        var filtered: [RuleItem] = []
        for (offset, rule) in items.enumerated() {
            if offset.isMultiple(of: 128), Task.isCancelled { return nil }
            let isCustom = rule.nativeEntry?.isCustom == true
            guard !self.customOnly || isCustom else { continue }

            let rawPolicy = rule.proxy
            let policy: (name: String, matches: Bool)
            if let cached = policies[rawPolicy] {
                policy = cached
            } else {
                policy = (rawPolicy.trimmedOrEmpty, hasText && rawPolicy?.localizedStandardContains(keyword) == true)
                policies[rawPolicy] = policy
                if !policy.name.isEmpty { policyNames.insert(policy.name) }
            }
            guard policyFilter.isAll || policy.name == policyFilter.name else { continue }

            let rawType = rule.type
            let type: (category: RulesTypeFilter, matches: Bool)
            if let cached = types[rawType] {
                type = cached
            } else {
                type = (RulesTypeFilter.classify(rawType), hasText && rawType?.localizedStandardContains(keyword) == true)
                types[rawType] = type
            }

            guard !hasText || matchesSource || (matchesCustom && isCustom) || type.matches || policy.matches
                || rule.nativeEntry?.raw.localizedStandardContains(keyword) == true
                || (searchesLine && rule.nativeEntry.map { "#\($0.index + 1)" == keyword } == true)
                || rule.payload?.localizedStandardContains(keyword) == true else { continue }
            typeCounts[.all, default: 0] += 1
            typeCounts[type.category, default: 0] += 1
            if typeFilter == .all || typeFilter == type.category { filtered.append(rule) }
        }
        let policyOptions = [RulePolicyOption.all] + policyNames.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }.map { RulePolicyOption(name: $0) }
        if self.sortByHits {
            filtered = filtered.enumerated().sorted { lhs, rhs in
                let a = lhs.element.statistics?.hitCount
                let b = rhs.element.statistics?.hitCount
                if a != b { return (a ?? 0) > (b ?? 0) || (a != nil && b == nil) }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }

        return PresentRulesOutput(
            rules: filtered,
            groups: self.groupByPolicy ? self.makeGroups(from: filtered) : [],
            hasEditableRows: filtered.contains { $0.nativeEntry != nil },
            providerLookup: self.makeProviderLookup(from: providers),
            policyOptions: policyOptions,
            typeCounts: typeCounts)
    }

    private func makeGroups(from rules: [RuleItem]) -> [RuleGroup] {
        var buckets: [String: [RuleItem]] = [:]
        for rule in rules {
            buckets[rule.proxy.trimmedOrEmpty, default: []].append(rule)
        }

        return buckets.map { RuleGroup(policy: $0.key, rules: $0.value) }.sorted { lhs, rhs in
            lhs.rules.count != rhs.rules.count
                ? lhs.rules.count > rhs.rules.count
                : lhs.policy.localizedStandardCompare(rhs.policy) == .orderedAscending
        }
    }

    private func makeProviderLookup(from providers: [String: ProviderDetail]) -> [String: ProviderDetail] {
        var map: [String: ProviderDetail] = [:]
        map.reserveCapacity(providers.count * 2)

        for (key, detail) in providers {
            map[key.lowercased()] = detail
            if let name = detail.name.trimmedNonEmpty {
                map[name.lowercased()] = detail
            }
        }

        return map
    }
}
