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

    init() {}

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
        let items = self.customOnly ? items.filter { $0.nativeEntry?.isCustom == true } : items
        let policyOptions = self.makePolicyOptions(from: items)
        let keyword = self.filterText.trimmed
        let matchesSource = !keyword.isEmpty && source.localizedStandardContains(keyword)
        let matchesCustom = !keyword.isEmpty && customLabel.localizedStandardContains(keyword)
        let policyFilter = self.policyFilter
        let typeFilter = self.typeFilter

        let base: [RuleItem] = if keyword.isEmpty, policyFilter.isAll {
            items
        } else {
            items.filter { rule in
                guard policyFilter.isAll || rule.proxy.trimmedOrEmpty == policyFilter.name else { return false }
                guard keyword.isEmpty || matchesSource || (matchesCustom && rule.nativeEntry?.isCustom == true)
                    || rule.nativeEntry?.raw.localizedStandardContains(keyword) == true
                    || (keyword.first == "#" && rule.nativeEntry.map { "#\($0.index + 1)" == keyword } == true)
                    || rule.payload?.localizedStandardContains(keyword) == true
                    || rule.type?.localizedStandardContains(keyword) == true
                    || rule.proxy?.localizedStandardContains(keyword) == true else {
                    return false
                }
                return true
            }
        }

        let typeCounts = self.makeTypeCounts(from: base)
        var filtered = typeFilter == .all ? base : base.filter { typeFilter.matches($0.type) }
        if self.sortByHits {
            filtered = filtered.enumerated().sorted { lhs, rhs in
                let a = lhs.element.statistics?.hitCount
                let b = rhs.element.statistics?.hitCount
                if a != b { return (a ?? 0) > (b ?? 0) || (a != nil && b == nil) }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }

        let next = PresentRulesOutput(
            rules: filtered,
            groups: self.groupByPolicy ? self.makeGroups(from: filtered) : [],
            hasEditableRows: filtered.contains { $0.nativeEntry != nil },
            providerLookup: self.makeProviderLookup(from: providers),
            policyOptions: policyOptions,
            typeCounts: typeCounts)

        if !self.policyFilter.isAll, !next.policyOptions.contains(self.policyFilter) {
            self.policyFilter = .all
        }

        if next != self.output {
            self.output = next
        }
    }

    private func makeTypeCounts(from rules: [RuleItem]) -> [RulesTypeFilter: Int] {
        var counts: [RulesTypeFilter: Int] = [.all: rules.count]
        for rule in rules {
            counts[RulesTypeFilter.classify(rule.type), default: 0] += 1
        }
        return counts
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

    private func makePolicyOptions(from items: [RuleItem]) -> [RulePolicyOption] {
        let names = Set(items.compactMap(\.proxy.trimmedNonEmpty))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return [.all] + names.map { RulePolicyOption(name: $0) }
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
