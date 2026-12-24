import Foundation
import SwiftUI

enum ProxyGroupOrderScope: Hashable {
    case localProfile(URL)
    case remoteController(UUID)

    var storageKey: String {
        switch self {
        case let .localProfile(url): "profile:" + url.standardizedFileURL.path
        case let .remoteController(id): "controller:" + id.uuidString
        }
    }
}

enum ProxyGroupDisplayOrdering {
    static func reorderableGroups(_ groups: [ProxyGroup]) -> [ProxyGroup] {
        groups.filter { $0.name.caseInsensitiveCompare("GLOBAL") != .orderedSame }
    }

    static func applying(_ names: [String], to groups: [ProxyGroup]) -> [ProxyGroup] {
        guard !names.isEmpty else { return groups }
        let groupsByName = Dictionary(groups.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let preferred = names.compactMap { name -> ProxyGroup? in
            guard let item = groupsByName[name], seen.insert(name).inserted else { return nil }
            return item
        }
        return preferred + groups.filter { !seen.contains($0.name) }
    }
}

struct ProxyGroupOrderPreference {
    private static let key = "miholens.proxy.group.display_order.v1"
    let defaults: UserDefaults

    func names(for scope: ProxyGroupOrderScope) -> [String]? {
        self.defaults.dictionary(forKey: Self.key)?[scope.storageKey] as? [String]
    }

    func save(_ names: [String]?, for scope: ProxyGroupOrderScope) {
        var stored = self.defaults.dictionary(forKey: Self.key) ?? [:]
        if let names { stored[scope.storageKey] = names }
        else { stored.removeValue(forKey: scope.storageKey) }
        if stored.isEmpty { self.defaults.removeObject(forKey: Self.key) }
        else { self.defaults.set(stored, forKey: Self.key) }
    }
}

struct ProxyGroupOrderEditorContext: Identifiable {
    let id = UUID()
    let scope: ProxyGroupOrderScope
    let scopeTitle: String
    let defaultGroups: [ProxyGroup]
    let preferredNames: [String]?

    var initialDraft: ProxyGroupOrderDraft {
        .init(defaultNames: self.defaultGroups.map(\.name),
              initialNames: ProxyGroupDisplayOrdering.applying(self.preferredNames ?? [], to: self.defaultGroups).map(\.name),
              hadCustomOrder: self.preferredNames != nil)
    }
}

struct ProxyGroupOrderDraft {
    let defaultNames: [String]
    let initialNames: [String]
    let hadCustomOrder: Bool
    private(set) var names: [String]
    private(set) var restoresDefault = false

    init(defaultNames: [String], initialNames: [String], hadCustomOrder: Bool) {
        self.defaultNames = defaultNames
        self.initialNames = initialNames
        self.hadCustomOrder = hadCustomOrder
        self.names = initialNames
    }

    var hasChanges: Bool { self.restoresDefault ? self.hadCustomOrder : self.names != self.initialNames }
    var canRestoreDefault: Bool { !self.restoresDefault && (self.hadCustomOrder || self.names != self.defaultNames) }
    var savedNames: [String]? { self.restoresDefault ? nil : self.names }

    mutating func move(from positions: IndexSet, to destination: Int) {
        guard !positions.isEmpty, positions.allSatisfy(self.names.indices.contains),
              (0...self.names.count).contains(destination)
        else { return }
        let before = self.names
        self.names.move(fromOffsets: positions, toOffset: destination)
        if self.names != before { self.restoresDefault = false }
    }

    mutating func move(_ name: String, by offset: Int) {
        guard let index = self.names.firstIndex(of: name), [-1, 1].contains(offset),
              self.names.indices.contains(index + offset)
        else { return }
        self.names.swapAt(index, index + offset)
        self.restoresDefault = false
    }

    mutating func restoreDefault() {
        self.names = self.defaultNames
        self.restoresDefault = true
    }
}

@MainActor
extension AppViewModel {
    var proxyGroupOrderScope: ProxyGroupOrderScope? {
        switch self.remoteMachineStore.activeTarget {
        case let .remote(machine): .remoteController(machine.id)
        case .local: self.activeConfigURL.map { .localProfile(self.canonicalProviderPath($0)) }
        }
    }

    var canOrderProxyGroups: Bool {
        self.proxyGroupOrderScope != nil && !ProxyGroupDisplayOrdering.reorderableGroups(self.proxyGroups).isEmpty
    }

    var preferredProxyGroupNames: [String] {
        guard let scope = self.proxyGroupOrderScope else { return [] }
        return ProxyGroupOrderPreference(defaults: self.defaults).names(for: scope) ?? []
    }

    func openProxyGroupOrderEditor() {
        guard let scope = self.proxyGroupOrderScope else { return }
        let groups = ProxyGroupDisplayOrdering.reorderableGroups(self.proxyGroups)
        guard !groups.isEmpty else { return }
        let title: String
        switch scope {
        case let .localProfile(url): title = url.lastPathComponent
        case .remoteController:
            guard case let .remote(machine) = self.remoteMachineStore.activeTarget else { return }
            title = machine.name
        }
        self.proxyGroupOrderEditorContext = .init(
            scope: scope,
            scopeTitle: title,
            defaultGroups: groups,
            preferredNames: ProxyGroupOrderPreference(defaults: self.defaults).names(for: scope))
    }

    func saveProxyGroupOrder(_ names: [String]?, context: ProxyGroupOrderEditorContext) -> Bool {
        guard self.proxyGroupOrderScope == context.scope else { return false }
        let store = ProxyGroupOrderPreference(defaults: self.defaults)
        if let names {
            let available = Set(context.defaultGroups.map(\.name))
            guard names.count == available.count, Set(names) == available else { return false }
            // Refreshes can arrive with an incomplete list. Don't forget preferences for currently absent groups.
            let priorAbsent = (store.names(for: context.scope) ?? []).filter { !available.contains($0) }
            store.save(names + priorAbsent, for: context.scope)
        } else {
            store.save(nil, for: context.scope)
        }
        self.proxyGroupOrderRevision &+= 1
        return true
    }
}
