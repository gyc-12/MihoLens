import Foundation

struct ProxyGroupNodeVisibility {
    private static let key = "miholens.proxy.group.hidden_nodes.v1"
    let defaults: UserDefaults

    func hiddenNodes(in group: String, scope: ProxyGroupOrderScope) -> Set<String> {
        let profiles = self.defaults.dictionary(forKey: Self.key)
        let groups = profiles?[scope.storageKey] as? [String: [String]]
        return Set(groups?[group] ?? [])
    }

    func setHidden(_ hidden: Bool, node: String, in group: String, scope: ProxyGroupOrderScope) {
        var profiles = self.defaults.dictionary(forKey: Self.key) ?? [:]
        var groups = profiles[scope.storageKey] as? [String: [String]] ?? [:]
        var names = Set(groups[group] ?? [])
        if hidden { names.insert(node) } else { names.remove(node) }
        groups[group] = names.isEmpty ? nil : names.sorted()
        profiles[scope.storageKey] = groups.isEmpty ? nil : groups
        if profiles.isEmpty { self.defaults.removeObject(forKey: Self.key) }
        else { self.defaults.set(profiles, forKey: Self.key) }
    }

    static func displayed(_ names: [String], hidden: Set<String>, showHidden: Bool) -> [String] {
        showHidden ? names : names.filter { !hidden.contains($0) }
    }
}

struct ProxyGroupNodeEditContext: Identifiable {
    let id = UUID()
    let scope: ProxyGroupOrderScope
    let document: NativeProxyProviderDocument
    let change: NativeGroupNodeChange
    let isSubscription: Bool
}

@MainActor
extension AppViewModel {
    func hiddenNodes(inProxyGroup group: String) -> Set<String> {
        guard let scope = self.proxyGroupOrderScope else { return [] }
        return ProxyGroupNodeVisibility(defaults: self.defaults).hiddenNodes(in: group, scope: scope)
    }

    func setProxyGroupNodeHidden(_ hidden: Bool, node: String, group: String, scope: ProxyGroupOrderScope) {
        guard self.proxyGroupOrderScope == scope,
              self.proxyStore.proxyGroups.first(where: { $0.name == group })?.all.contains(node) == true else { return }
        ProxyGroupNodeVisibility(defaults: self.defaults).setHidden(hidden, node: node, in: group, scope: scope)
        self.proxyGroupNodeVisibilityRevision &+= 1
    }

    func configuredDisabledNodes(inProxyGroup group: String) -> Set<String> {
        guard self.nativeProvidersMatchRunningConfig else { return [] }
        return self.nativeProxyProviderDocument?.groups.first(where: { $0.name == group })?.disabledNodes ?? []
    }

    func proxyGroupNodeChangeProblem(_ change: NativeGroupNodeChange, scope: ProxyGroupOrderScope) -> String? {
        guard case .localProfile = scope, self.proxyGroupOrderScope == scope,
              self.canEditNativeProxyGroup(change.group),
              let group = self.nativeProxyProviderDocument?.groups.first(where: { $0.name == change.group }),
              NativeGroupDraft.supportedTypes.contains(group.type.lowercased()),
              NativeGroupNodeExclusion.canExclude(change.node),
              !change.disabled || group.emptyFallback != change.node
        else { return self.tr("ui.nodes.eligibility.local_only") }
        guard change.disabled != group.disabledNodes.contains(change.node) else {
            return self.tr("ui.nodes.eligibility.changed")
        }
        do {
            try change.validateBefore(self.proxyStore.proxyGroups.first(where: { $0.name == change.group }))
            return nil
        } catch {
            return self.proxyProviderErrorText(error)
        }
    }

    func openProxyGroupNodeEdit(_ change: NativeGroupNodeChange, scope: ProxyGroupOrderScope) {
        guard self.proxyGroupNodeChangeProblem(change, scope: scope) == nil,
              let document = self.nativeProxyProviderDocument else { return }
        self.proxyGroupNodeEditContext = .init(scope: scope, document: document, change: change,
            isSubscription: self.remoteConfigSubscriptions[document.configURL.lastPathComponent] != nil)
    }

    func applyProxyGroupNodeEdit(_ context: ProxyGroupNodeEditContext) async throws {
        guard self.proxyGroupOrderScope == context.scope,
              self.nativeProxyProviderDocument?.configURL == context.document.configURL,
              self.nativeProxyProviderDocument?.data == context.document.data,
              self.canEditNativeProxyGroup(context.change.group) else { throw QuickRuleError.contextChanged }
        _ = try await self.saveProxyProvider(.setGroupNodeDisabled(context.change), document: context.document, fallback: nil)
    }
}

extension CompactMenuItem {
    @MainActor
    static func groupNodeActions(node: String, group: String, model: AppViewModel,
                                 beforeEditing: @escaping @MainActor () -> Void) -> [CompactMenuItem] {
        guard let scope = model.proxyGroupOrderScope else { return [] }
        let hidden = model.hiddenNodes(inProxyGroup: group).contains(node)
        let change = NativeGroupNodeChange(group: group, node: node, disabled: true)
        let problem = model.proxyGroupNodeChangeProblem(change, scope: scope)
        return [
            .action(model.tr(hidden ? "ui.nodes.visibility.show" : "ui.nodes.visibility.hide"),
                    symbol: hidden ? "eye" : "eye.slash", toolTip: model.tr("ui.nodes.visibility.help")) {
                model.setProxyGroupNodeHidden(!hidden, node: node, group: group, scope: scope)
            },
            .action(model.tr("ui.nodes.eligibility.disable"), isDisabled: problem != nil,
                    symbol: "nosign", toolTip: problem) {
                beforeEditing()
                model.openProxyGroupNodeEdit(change, scope: scope)
            },
        ]
    }
}
