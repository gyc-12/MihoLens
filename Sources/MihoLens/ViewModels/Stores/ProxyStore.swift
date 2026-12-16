import Combine
import Foundation

@MainActor
final class ProxyStore: ObservableObject {
    var proxyGroups: [ProxyGroup] = [] {
        willSet { self.publishChangeIfNeeded(current: self.proxyGroups, next: newValue) }
        didSet {
            guard self.proxyGroups != oldValue else { return }
            self.groupSelections = Dictionary(self.proxyGroups.compactMap { group in
                guard !group.all.isEmpty, let next = group.now.trimmedNonEmpty else { return nil }
                return (group.name, next)
            }, uniquingKeysWith: { first, _ in first })
        }
    }
    private(set) var groupSelections: [String: String] = [:]

    var groupLatencyLoading: Set<String> = [] {
        willSet { self.publishChangeIfNeeded(current: self.groupLatencyLoading, next: newValue) }
    }

    var proxyLatencyTesting: Set<ProxyLatencyTestKey> = [] {
        willSet { self.publishChangeIfNeeded(current: self.proxyLatencyTesting, next: newValue) }
    }

    var proxyDelaySamples: [String: [Int]] { self.proxyLatencyHistory.mapValues { $0.map(\.delay) } }

    var timedOutNodes: Set<String> = [] {
        willSet { self.publishChangeIfNeeded(current: self.timedOutNodes, next: newValue) }
    }

    var proxyLatencyHistory: [String: [ProxyLatencySample]] = [:] {
        willSet { self.publishChangeIfNeeded(current: self.proxyLatencyHistory, next: newValue) }
    }

    var proxyNodeTypes: [String: String] = [:] {
        willSet { self.publishChangeIfNeeded(current: self.proxyNodeTypes, next: newValue) }
    }

    var proxyDialerProxies: [String: String] = [:] {
        willSet { self.publishChangeIfNeeded(current: self.proxyDialerProxies, next: newValue) }
    }

    var isProxySyncing = false {
        willSet { self.publishChangeIfNeeded(current: self.isProxySyncing, next: newValue) }
    }

    var providerProxyCount = 0 {
        willSet { self.publishChangeIfNeeded(current: self.providerProxyCount, next: newValue) }
    }

    var providerRuleCount = 0 {
        willSet { self.publishChangeIfNeeded(current: self.providerRuleCount, next: newValue) }
    }

    var proxyProvidersDetail: [String: ProviderDetail] = [:] {
        willSet { self.publishChangeIfNeeded(current: self.proxyProvidersDetail, next: newValue) }
    }

    var sortedProxyProviderNames: [String] {
        self.proxyProvidersDetail.keys.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    var providerUpdating: Set<String> = [] {
        willSet { self.publishChangeIfNeeded(current: self.providerUpdating, next: newValue) }
    }

    var providerRefreshStatus: ProviderRefreshStatus = .idle {
        willSet { self.publishChangeIfNeeded(current: self.providerRefreshStatus, next: newValue) }
    }

    var rulesCount = 0 {
        willSet { self.publishChangeIfNeeded(current: self.rulesCount, next: newValue) }
    }

    var ruleProviders: [String: ProviderDetail] = [:] {
        willSet { self.publishChangeIfNeeded(current: self.ruleProviders, next: newValue) }
    }

    private var storedRuleItems: [RuleItem] = []
    var ruleItems: [RuleItem] {
        get { self.storedRuleItems }
        set {
            // An identical polling response must not invalidate a search of
            // this snapshot, especially when no observable value changed.
            guard self.storedRuleItems != newValue else { return }
            self.objectWillChange.send()
            self.storedRuleItems = newValue
            self.ruleItemsRevision &+= 1
        }
    }

    private(set) var ruleItemsRevision: UInt64 = 0

    var isRuleProvidersRefreshing = false {
        willSet { self.publishChangeIfNeeded(current: self.isRuleProvidersRefreshing, next: newValue) }
    }

    private func publishChangeIfNeeded<Value: Equatable>(current: Value, next: Value) {
        guard current != next else { return }
        self.objectWillChange.send()
    }
}
