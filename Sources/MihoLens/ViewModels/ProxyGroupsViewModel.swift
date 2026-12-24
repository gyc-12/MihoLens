import Foundation
import SwiftUI

@MainActor
final class ProxyGroupsViewModel: ObservableObject {
    @Published var currentTab: RootTab = .proxy

    struct Sections: Equatable {
        var global: ProxyGroup?
        var groups: [ProxyGroup] = []
    }

    @Published private(set) var sections = Sections()

    func syncCurrentTab(_ tab: RootTab) {
        self.currentTab = tab
    }

    func updateFilteredProxyGroups(
        from groups: [ProxyGroup],
        hideHiddenGroups: Bool,
        currentMode: CoreMode,
        displayOrder: [String] = [])
    {
        var next = Sections()
        for group in groups where !hideHiddenGroups || group.hidden != true {
            if currentMode != .global, group.name.caseInsensitiveCompare("GLOBAL") == .orderedSame { continue }
            if group.name == "GLOBAL", !group.all.isEmpty {
                next.global = group
            } else {
                next.groups.append(group)
            }
        }
        next.groups = ProxyGroupDisplayOrdering.applying(displayOrder, to: next.groups)
        if next != sections { sections = next }
    }
}

extension AppViewModel {
    /// A cycle ends at a group we've already visited, not at a usable exit.
    func globalExitSummary() -> ProxySelectionSummary? {
        guard currentMode == .global else { return nil }
        let path = proxySelectionChain(startingAt: "GLOBAL")
        guard path.count > 1, let leaf = path.last,
              !proxyGroups.contains(where: { $0.name == leaf }),
              ProxyNodeFilter.protocolName(proxyStore.proxyNodeTypes[leaf]) != "Group"
        else { return nil }
        return Self.formattedSelectionSummary(chain: path)
    }
}
