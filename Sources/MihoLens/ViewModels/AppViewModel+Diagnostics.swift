import Foundation

struct NativeHealthcheckCache {
    let documentRevision: UInt64
    let settings: [String: ProxyHealthcheckSettings]
}

@MainActor
extension AppViewModel {
    func healthcheckSettings(for group: ProxyGroup) -> ProxyHealthcheckSettings {
        var native: ProxyHealthcheckSettings?
        if !self.isRemoteTarget, !self.pendingConfigChangeRestart, self.nativeRulesMatchRuntime,
           let document = self.nativeRuleDocument {
            if self.nativeHealthcheckCache?.documentRevision != self.nativeRuleDocumentRevision {
                self.nativeHealthcheckCache = NativeHealthcheckCache(
                    documentRevision: self.nativeRuleDocumentRevision,
                    settings: ProxyHealthcheckSettings.read(data: document.originalData))
            }
            native = self.nativeHealthcheckCache?.settings[group.name]
        }
        return ProxyHealthcheckSettings(
            url: group.testUrl ?? native?.url,
            interval: group.interval ?? native?.interval,
            lazy: group.lazy ?? native?.lazy)
    }

    func connectionRuleCandidates(_ connection: ConnectionSummary) -> [RuleItem] {
        // An unapplied local file must never be presented as the source of a
        // live connection. Runtime-only candidates remain useful for diagnosis.
        let source = self.isRemoteTarget || !self.nativeRulesMatchRuntime ? self.ruleItems : self.displayedRuleItems
        return ConnectionRuleMatcher.candidates(for: connection, in: source)
    }

    func navigateToConnectionRules(_ connection: ConnectionSummary) {
        let candidates = self.connectionRuleCandidates(connection)
        self.ruleNavigationIDs = Set(candidates.map(\.id))
        self.pendingConnectionRuleNavigation = true
        self.connectionDetailContext = nil
        self.setActiveMenuTab(.rules)
    }

    func completeConnectionRuleNavigation() {
        guard self.pendingConnectionRuleNavigation else { return }
        self.pendingConnectionRuleNavigation = false
        self.refreshNativeRuleDocument()
        guard self.activeMenuTab == .rules, self.ruleNavigationIDs.count == 1,
              self.nativeRulesMatchRuntime,
              let rule = self.displayedRuleItems.first(where: { self.ruleNavigationIDs.contains($0.id) }),
              let entry = rule.nativeEntry else { return }
        self.openNativeRuleEditor(entry)
    }

    func openDomainRouteTest(initialDomain: String = "") {
        self.domainRouteContext = DomainRouteContext(
            session: self.controllerSessionID,
            initialDomain: initialDomain)
    }

    func testDomainRoute(_ rawInput: String) async -> DomainRouteProbeOutcome {
        guard self.isRemoteTarget || self.processManager.isRunning else { return .controllerError }
        guard let client = try? self.clientOrThrow() else { return .controllerError }
        let host = self.controllerHost(from: self.controller)
        return await DomainRouteProbe.probe(rawInput: rawInput, client: client, proxyHost: host)
    }

    func domainRouteRuleCandidates(_ result: DomainRouteResult) -> [RuleItem] {
        guard let ruleType = result.ruleType else { return [] }
        let source = self.isRemoteTarget || !self.nativeRulesMatchRuntime ? self.ruleItems : self.displayedRuleItems
        return ConnectionRuleMatcher.candidates(ruleType: ruleType, payload: result.rulePayload, in: source)
    }

    func navigateToDomainRouteRules(_ result: DomainRouteResult) {
        let candidates = self.domainRouteRuleCandidates(result)
        guard !candidates.isEmpty else { return }
        self.ruleNavigationIDs = Set(candidates.map(\.id))
        self.domainRouteContext = nil
        self.setActiveMenuTab(.rules)
    }

    func requestDomainRouteOverride(_ result: DomainRouteResult) {
        guard self.canEditQuickRules else { return }
        if let parsed = QuickRuleTarget.parse(result.query.host) {
            let preferred = parsed.type == .domain
                ? QuickRuleTarget(type: .domainSuffix, value: parsed.value)
                : parsed
            self.pendingDomainRouteQuickTarget = preferred
        } else {
            self.pendingDomainRouteQuickTarget = QuickRuleTarget(type: .domainSuffix, value: result.query.host)
        }
        self.domainRouteContext = nil
    }

    func completeDomainRouteFollowUp() {
        guard let target = self.pendingDomainRouteQuickTarget else { return }
        self.pendingDomainRouteQuickTarget = nil
        self.openQuickRuleEditor(target: target)
    }
}
