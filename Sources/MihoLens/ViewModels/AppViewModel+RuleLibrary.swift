import AppKit
import Foundation

@MainActor
extension AppViewModel {
    var ruleLibraryService: RuleLibraryService {
        let baseline = appliedProviderConfig
        return RuleLibraryService(homeDirectory: workingDirectoryManager.rootDirectoryURL, activeConfig: activeConfigURL,
                                  activeData: baseline?.status == processManager.status ? baseline?.data : nil,
                                  running: processManager.isRunning)
    }

    var ruleListSources: [RuleListSource] {
        if isRemoteTarget {
            let referenced = ruleItems.compactMap { item -> String? in
                guard NativeRuleSyntax.normalizedType(item.type ?? "") == NativeRuleSyntax.normalizedType("RULE-SET")
                else { return nil }
                return item.payload?.trimmedNonEmpty
            }
            return Set(proxyStore.ruleProviders.keys).union(referenced).sorted().map(RuleListSource.remote)
        }
        guard let doc = nativeRuleDocument else { return [] }
        return doc.providerNames.map(RuleListSource.provider) + doc.subRuleNames.map(RuleListSource.subrule)
    }

    func openRuleLibrary(_ selected: RuleListSource? = nil) {
        let sources = ruleListSources
        guard !sources.isEmpty else { return }
        let chosen = selected.flatMap { sources.contains($0) ? $0 : nil }
        if selected != nil && chosen == nil { return }
        ruleLibraryContext = RuleLibraryContext(configURL: isRemoteTarget ? nil : nativeRuleDocument?.configURL,
                                                session: controllerSessionID, initial: chosen ?? sources.first)
    }

    func loadRuleList(_ source: RuleListSource, context: RuleLibraryContext) async throws -> RuleListSnapshot {
        guard isCurrentControllerSession(context.session), (context.configURL == nil) == isRemoteTarget,
              isRemoteTarget || configService.selectedConfig == context.configURL else { throw QuickRuleError.contextChanged }
        if !isRemoteTarget { refreshNativeRuleDocument() }
        guard ruleListSources.contains(source) else { throw QuickRuleError.contextChanged }
        let doc = isRemoteTarget ? nil : nativeRuleDocument
        let revision = nativeRuleDocumentRevision
        let service = ruleLibraryService
        let count = proxyStore.ruleProviders[source.name]?.ruleCount
        let snapshot = try await Task.detached(priority: .userInitiated) {
            try service.load(source, document: doc, controllerCount: count)
        }.value
        guard isCurrentControllerSession(context.session), (context.configURL == nil) == isRemoteTarget,
              isRemoteTarget || (configService.selectedConfig == context.configURL && nativeRuleDocumentRevision == revision)
        else { throw QuickRuleError.contextChanged }
        return snapshot
    }

    func saveRuleList(_ snapshot: RuleListSnapshot, change: RuleListChange, session: UUID, revision: UInt64,
                      confirmDeletion: ((String, Int, String) -> Bool)? = nil) async throws -> NativeRuleSaveResult? {
        guard snapshot.writable, let doc = snapshot.document, let entries = snapshot.entries else {
            throw QuickRuleError.contextChanged
        }
        func checkTarget() throws {
            guard isCurrentControllerSession(session), !isRemoteTarget, revision == nativeRuleDocumentRevision,
                  isSelectedRoutingConfig(doc.configURL), nativeRuleDocument?.originalData == doc.originalData,
                  nativeRuleDocument?.configURL == doc.configURL else { throw QuickRuleError.contextChanged }
        }
        try checkTarget()
        guard canEditQuickRules else { throw QuickRuleError.contextChanged }
        if case let .remove(index) = change {
            guard entries.indices.contains(index) else { throw QuickRuleError.contextChanged }
            let label = (snapshot.provider?.url ?? doc.configURL).lastPathComponent + " · " + snapshot.source.name
            let raw = entries[index]
            let accepted: Bool
            if let confirmDeletion { accepted = confirmDeletion(label, index, raw) }
            else {
                accepted = runModalAlert(
                    style: .warning, message: tr("ui.rule_list.delete_confirm"),
                    informative: tr("ui.rule_list.delete_details", label, index + 1),
                    buttons: [tr("ui.action.cancel"), tr("ui.action.delete")])
                { alert in
                    alert.buttons[1].hasDestructiveAction = true
                    alert.setScrollableDetails(raw, width: 380, height: 64, maxCharacters: .max)
                } == .alertSecondButtonReturn
            }
            guard accepted else { return nil }
        }
        try checkTarget()
        guard canEditQuickRules else { throw QuickRuleError.contextChanged }
        lifecycle.writer = .rules
        nativeRuleSaveNotice = nil
        defer {
            lifecycle.writer = nil
            refreshNativeRuleDocument()
        }
        let service = ruleLibraryService
        let edit = try await Task.detached(priority: .userInitiated) {
            try service.prepare(snapshot, change: change)
        }.value
        try checkTarget()
        let result = try await commitRoutingRuleEdit(edit, document: doc, changesRouting: edit.hasChanges)
        nativeRuleSaveNotice = tr(result.applied ? "ui.native_rule.saved" : "ui.native_rule.saved_file")
        return result
    }
}
