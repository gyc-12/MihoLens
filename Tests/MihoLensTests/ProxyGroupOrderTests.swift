import Foundation
import Testing

@testable import MihoLens

@MainActor
struct ProxyGroupOrderTests {
    @Test func draftSupportsDropOffsetsButtonsAndReset() {
        var draft = ProxyGroupOrderDraft(defaultNames: ["PROXY", "AI", "低倍率", "JP"],
                                         initialNames: ["PROXY", "AI", "低倍率", "JP"], hadCustomOrder: false)
        #expect(!draft.hasChanges)
        draft.move(from: IndexSet(integer: 1), to: 4)
        #expect(draft.names == ["PROXY", "低倍率", "JP", "AI"])
        draft.move("JP", by: -1)
        #expect(draft.names == ["PROXY", "JP", "低倍率", "AI"])
        draft.move("PROXY", by: -1)
        #expect(draft.names == ["PROXY", "JP", "低倍率", "AI"])
        draft.restoreDefault()
        #expect(!draft.hasChanges)
        #expect(draft.savedNames == nil)
        #expect(draft.names == ["PROXY", "AI", "低倍率", "JP"])
    }

    @Test func sectionsPreserveSelectionEyeAndPinnedGlobalAcrossRefreshes() {
        let panel = ProxyGroupsViewModel()
        let groups = [
            ProxyGroup(name: "GLOBAL", type: "Selector", now: "AI", all: ["AI", "JP"]),
            ProxyGroup(name: "AI", type: "Selector", now: "AI-799-US", all: ["AI-799-US", "JP"]),
            ProxyGroup(name: "JP", type: "URLTest", now: "JP01", all: ["JP01"]),
            ProxyGroup(name: "低倍率", type: "Selector", all: ["DIRECT"], hidden: true),
        ]
        let order = ["低倍率", "Removed", "JP", "AI"]
        panel.updateFilteredProxyGroups(from: groups, hideHiddenGroups: true, currentMode: .global, displayOrder: order)
        #expect(panel.sections.global == groups[0])
        #expect(panel.sections.groups.map(\.name) == ["JP", "AI"])
        panel.updateFilteredProxyGroups(from: groups, hideHiddenGroups: false, currentMode: .global, displayOrder: order)
        #expect(panel.sections.groups.map(\.name) == ["低倍率", "JP", "AI"])
        #expect(panel.sections.groups.last == groups[1])
        let new = ProxyGroup(name: "New", type: "Selector", now: "DIRECT", all: ["DIRECT"])
        panel.updateFilteredProxyGroups(from: [new, groups[1], groups[0], groups[3]],
                                        hideHiddenGroups: false, currentMode: .rule, displayOrder: order)
        #expect(panel.sections.global == nil)
        #expect(panel.sections.groups.map(\.name) == ["低倍率", "AI", "New"])
    }

    @Test func realMenuActionSavesPerProfileAndRejectsAStaleTarget() throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.model.cancelPolling(); environment.clean() }
        let model = environment.model
        model.controller = "127.0.0.1:1"
        let originalConfig = try Data(contentsOf: environment.config)
        model.rememberAppliedProviderConfig(url: environment.config, data: originalConfig)
        let groups = [
            ProxyGroup(name: "GLOBAL", type: "Selector", now: "AI", all: ["AI", "JP"]),
            ProxyGroup(name: "AI", type: "Selector", now: "AI-799-US", all: ["AI-799-US", "JP"]),
            ProxyGroup(name: "JP", type: "URLTest", now: "JP01", all: ["JP01"]),
            ProxyGroup(name: "低倍率", type: "Selector", all: ["DIRECT"], hidden: true),
        ]
        model.proxyGroups = groups
        let item = CompactMenuItem.proxyGroupDisplayOrder(model: model)
        guard case let .action(action) = item else {
            Issue.record("Expected proxy group reorder menu command")
            return
        }
        #expect(!action.isDisabled)
        action.handler()
        let first = try #require(model.proxyGroupOrderEditorContext)
        #expect(model.hasPresentedSheetContext)
        #expect(first.defaultGroups.map(\.name) == ["AI", "JP", "低倍率"])
        var draft = first.initialDraft
        draft.move("低倍率", by: -1)
        #expect(model.saveProxyGroupOrder(draft.savedNames, context: first))
        #expect(model.preferredProxyGroupNames == ["AI", "低倍率", "JP"])
        #expect(ProxyGroupOrderPreference(defaults: environment.defaults).names(for: first.scope) == ["AI", "低倍率", "JP"])
        #expect(model.proxyGroups == groups)
        #expect(try Data(contentsOf: environment.config) == originalConfig)

        let otherProfile = environment.home.appendingPathComponent("other").appendingPathComponent(environment.config.lastPathComponent)
        model.rememberAppliedProviderConfig(url: otherProfile, data: originalConfig)
        #expect(model.preferredProxyGroupNames.isEmpty)
        #expect(!model.saveProxyGroupOrder(nil, context: first))
        action.handler()
        let second = try #require(model.proxyGroupOrderEditorContext)
        #expect(second.scope != first.scope)
        #expect(model.saveProxyGroupOrder(["JP", "AI", "低倍率"], context: second))
        model.rememberAppliedProviderConfig(url: environment.config, data: originalConfig)
        #expect(model.preferredProxyGroupNames == ["AI", "低倍率", "JP"])
        action.handler()
        let reopened = try #require(model.proxyGroupOrderEditorContext)
        var reset = reopened.initialDraft
        reset.restoreDefault()
        #expect(reset.hasChanges)
        #expect(model.saveProxyGroupOrder(reset.savedNames, context: reopened))
        #expect(model.preferredProxyGroupNames.isEmpty)
        #expect(ProxyGroupOrderPreference(defaults: environment.defaults).names(for: second.scope) == ["JP", "AI", "低倍率"])
        #expect(try Data(contentsOf: environment.config) == originalConfig)
        #expect(!model.pendingConfigChangeRestart)
    }

    @Test func remoteControllerPreferencesDoNotLeakAcrossMachines() throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.model.cancelPolling(); environment.clean() }
        let model = environment.model
        let one = RemoteMachine(name: "One", host: "127.0.0.1", port: 1)
        let two = RemoteMachine(name: "Two", host: "127.0.0.1", port: 2)
        model.remoteMachineStore.addMachine(one)
        model.remoteMachineStore.addMachine(two)
        model.remoteMachineStore.selectTarget(.remote(one))
        model.proxyGroups = [ProxyGroup(name: "US", all: ["US01"]), ProxyGroup(name: "JP", all: ["JP01"])]
        model.openProxyGroupOrderEditor()
        let context = try #require(model.proxyGroupOrderEditorContext)
        #expect(model.saveProxyGroupOrder(["JP", "US"], context: context))
        model.remoteMachineStore.selectTarget(.remote(two))
        #expect(model.preferredProxyGroupNames.isEmpty)
        #expect(!model.saveProxyGroupOrder(nil, context: context))
        model.remoteMachineStore.selectTarget(.remote(one))
        #expect(model.preferredProxyGroupNames == ["JP", "US"])
    }
}
