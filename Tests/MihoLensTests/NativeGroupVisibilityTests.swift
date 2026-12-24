import AppKit
import Foundation
import SwiftUI
import Testing

@testable import MihoLens

struct NativeGroupVisibilityTests {
    @Test func hiddenToggleKeepsOtherFieldsAndRules() throws {
        let config = URL(fileURLWithPath: "/tmp/group-visibility-fixture.yaml")
        let service = NativeProxyProviderService()
        let document = try service.read(configURL: config, data: Data("""
            # Leave this file comment alone.
            proxy-groups:
              - name: 低倍率
                type: select
                proxies: [DIRECT] # Keep the member.
                hidden: true
                include-all-providers: false
                filter: '(?i)HK'
                future-field: {enabled: true}
              - name: Other
                type: select
                proxies: [低倍率, DIRECT]
            rules: ['MATCH,低倍率'] # Leave the rule alone.
            """.utf8))
        #expect(document.groups.first?.hidden == true)
        #expect(document.groups.last?.hidden == false)
        let visible = try service.prepare(.setGroupHidden(name: "低倍率", hidden: false), in: document)
        #expect(!visible.changesRuntime)
        #expect(visible.probeProvider == nil)
        #expect(visible.document.groups.first?.hidden == false)
        #expect(visible.document.groups.first?.members == ["DIRECT"])
        #expect(visible.document.groups.last == document.groups.last)
        let raw = String(decoding: visible.file.updatedData, as: UTF8.self)
        #expect(raw.contains("hidden: false"))
        #expect(raw.contains("proxies: [DIRECT] # Keep the member."))
        #expect(raw.contains("future-field: {enabled: true}"))
        #expect(raw.contains("filter: '(?i)HK'"))
        #expect(raw.contains("rules: ['MATCH,低倍率'] # Leave the rule alone."))
        let hidden = try service.prepare(.setGroupHidden(name: "Other", hidden: true), in: visible.document)
        #expect(hidden.document.groups.last?.hidden == true)
        #expect(hidden.document.groups.first == visible.document.groups.first)
        #expect(!hidden.changesRuntime)
        let unchanged = try service.prepare(.setGroupHidden(name: "Other", hidden: true), in: hidden.document)
        #expect(!unchanged.file.hasChanges)
    }

    @Test func nativeFalseCanOverrideYamlMerge() throws {
        let config = URL(fileURLWithPath: "/tmp/group-visibility-merge-fixture.yaml")
        let service = NativeProxyProviderService()
        let document = try service.read(configURL: config, data: Data("""
            shared: &common {hidden: true, type: select, proxies: [DIRECT]}
            proxy-groups:
              - {name: 低倍率, <<: *common}
              - {name: Other, <<: *common}
            rules: ['MATCH,DIRECT']
            """.utf8))
        let edit = try service.prepare(.setGroupHidden(name: "低倍率", hidden: false), in: document)
        #expect(edit.document.groups.first?.hidden == false)
        #expect(edit.document.groups.last?.hidden == true)
        #expect(edit.document.groups.first?.members == ["DIRECT"])
    }
}

@MainActor
struct NativeGroupVisibilityViewModelTests {
    @Test func savedVisibilityAndEyeFilteringStayInSync() async throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.model.cancelPolling(); environment.clean() }
        let config = Data("""
            proxy-groups:
              - {name: 低倍率, type: select, proxies: [DIRECT], hidden: true}
              - {name: Other, type: select, proxies: [DIRECT]}
            rules: ['MATCH,DIRECT']
            """.utf8)
        try config.write(to: environment.config)
        let model = environment.model
        model.controller = "127.0.0.1:1"
        model.refreshNativeProxyProviderDocument()
        model.rememberAppliedProviderConfig(url: environment.config, data: config)
        try #require(model.nativeProvidersMatchRunningConfig)
        let hiddenNode = ProxyGroup(name: "低倍率", type: "Selector", now: "DIRECT", all: ["DIRECT"], hidden: true)
        let other = ProxyGroup(name: "Other", type: "Selector", now: "DIRECT", all: ["DIRECT"])
        let runtime = ProxyGroupsResponse(proxies: [hiddenNode.name: hiddenNode, other.name: other])
        model.applyProxyGroupsResponse(runtime, proxyProviders: [:])
        let panel = ProxyGroupsViewModel()
        func isVisible(hideHidden: Bool) -> Bool {
            panel.updateFilteredProxyGroups(from: model.proxyGroups, hideHiddenGroups: hideHidden, currentMode: .rule)
            return panel.sections.groups.contains(where: { $0.name == hiddenNode.name })
        }
        #expect(!isVisible(hideHidden: true))
        #expect(isVisible(hideHidden: false))
        #expect(try Data(contentsOf: environment.config) == config)

        try await self.chooseVisibilityMenuItem(for: hiddenNode.name, hidden: false, model: model)
        #expect(model.nativeProxyProviderError == nil)
        #expect(isVisible(hideHidden: true))
        #expect(model.nativeProxyProviderDocument?.groups.first?.hidden == false)
        // The core still reports the old flag. A regular response cannot undo an already-saved change.
        model.applyProxyGroupsResponse(runtime, proxyProviders: [:])
        #expect(isVisible(hideHidden: true))
        #expect(model.nativeProvidersMatchRunningConfig)

        try await self.chooseVisibilityMenuItem(for: hiddenNode.name, hidden: true, model: model)
        #expect(model.nativeProxyProviderError == nil)
        #expect(!isVisible(hideHidden: true))
        #expect(isVisible(hideHidden: false))
        #expect(model.nativeProxyProviderDocument?.groups.first?.hidden == true)
        #expect(!model.pendingConfigChangeRestart)
    }

    @Test func eyeToggleAndRightClickVisibilityStayInSyncInMountedMenuBarRootView() async throws {
        struct PopoverRootWrapper: View {
            @ObservedObject var appViewModel: AppViewModel
            @ObservedObject var popoverLayoutModel: PopoverLayoutModel
            let panel: ProxyGroupsViewModel

            var body: some View {
                MenuBarRootView(rootViewModel: self.panel)
                    .environmentObject(self.appViewModel)
                    .environmentObject(self.appViewModel.proxyStore)
                    .environmentObject(self.appViewModel.trafficStore)
                    .environmentObject(self.appViewModel.logsStore)
                    .environmentObject(self.appViewModel.connectionsStore)
                    .environmentObject(self.appViewModel.remoteMachineStore)
                    .environmentObject(self.popoverLayoutModel)
                    .environment(\.proxyGroupIconCache, self.appViewModel.proxyGroupIconCache)
            }
        }

        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.model.cancelPolling(); environment.clean() }
        let config = Data("""
            proxy-groups:
              - {name: Hidden1, type: select, proxies: [DIRECT], hidden: true}
              - {name: Apple, type: select, proxies: [DIRECT]}
              - {name: Other, type: select, proxies: [DIRECT]}
            rules: ['MATCH,DIRECT']
            """.utf8)
        try config.write(to: environment.config)
        let model = environment.model
        model.controller = "127.0.0.1:1"
        model.refreshNativeProxyProviderDocument()
        model.rememberAppliedProviderConfig(url: environment.config, data: config)
        let hiddenGroup = ProxyGroup(name: "Hidden1", type: "Selector", now: "DIRECT", all: ["DIRECT"], hidden: true)
        let apple = ProxyGroup(name: "Apple", type: "Selector", now: "DIRECT", all: ["DIRECT"], hidden: false)
        let other = ProxyGroup(name: "Other", type: "Selector", now: "DIRECT", all: ["DIRECT"], hidden: false)
        let runtime = ProxyGroupsResponse(proxies: [hiddenGroup.name: hiddenGroup, apple.name: apple, other.name: other])
        model.applyProxyGroupsResponse(runtime, proxyProviders: [:])

        let key = "miholens.proxy.group.hide_hidden"
        let previousValue = UserDefaults.standard.object(forKey: key)
        defer {
            if let previousValue { UserDefaults.standard.set(previousValue, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.set(true, forKey: key)

        let panel = ProxyGroupsViewModel()
        let layout = PopoverLayoutModel(maxPanelHeight: 640, preferredPanelHeight: 640)
        let rootView = PopoverRootWrapper(appViewModel: model, popoverLayoutModel: layout, panel: panel)

        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: MenuBarLayoutTokens.panelWidth, height: 640)
        let controller = NSHostingController(rootView: rootView)
        controller.sizingOptions = [.standardBounds]
        let window = NSPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setFrame(frame, display: true)
        window.orderBack(nil)
        defer { window.contentViewController = nil; window.close() }

        func waitForSections(_ expected: [String]) async throws {
            for _ in 0..<40 {
                controller.view.layoutSubtreeIfNeeded()
                if panel.sections.groups.map(\.name) == expected { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(panel.sections.groups.map(\.name) == expected)
        }

        // Initial state: hide_hidden == true -> hidden groups stay hidden.
        try await waitForSections(["Apple", "Other"])

        // Click 1 on eye toggle (true -> false): hidden groups MUST appear immediately on the first toggle.
        UserDefaults.standard.set(false, forKey: key)
        try await waitForSections(["Apple", "Hidden1", "Other"])

        // Click 2 on eye toggle (false -> true): hidden groups MUST hide immediately on the first toggle.
        UserDefaults.standard.set(true, forKey: key)
        try await waitForSections(["Apple", "Other"])

        // Right-click hide "Apple" while eye is closed: only "Apple" disappears; "Hidden1" does NOT reappear.
        try await self.chooseVisibilityMenuItem(for: "Apple", hidden: true, model: model)
        try await waitForSections(["Other"])
        #expect(UserDefaults.standard.bool(forKey: key))

        // Polling with stale core flags must not reveal either hidden group.
        model.applyProxyGroupsResponse(runtime, proxyProviders: [:])
        try await Task.sleep(for: .milliseconds(80))
        try await waitForSections(["Other"])

        // Single eye toggle (true -> false) reveals both hidden groups immediately.
        UserDefaults.standard.set(false, forKey: key)
        try await waitForSections(["Apple", "Hidden1", "Other"])

        // Right-click unhide "Apple", then single eye toggle (false -> true) hides only "Hidden1".
        try await self.chooseVisibilityMenuItem(for: "Apple", hidden: false, model: model)
        try await waitForSections(["Apple", "Hidden1", "Other"])
        UserDefaults.standard.set(true, forKey: key)
        try await waitForSections(["Apple", "Other"])

        // Right-click hide "Other": only "Apple" remains, "Hidden1" stays hidden.
        try await self.chooseVisibilityMenuItem(for: "Other", hidden: true, model: model)
        try await waitForSections(["Apple"])
        #expect(UserDefaults.standard.bool(forKey: key))

        // Re-showing hidden groups and updating custom display order / mode also syncs via the combined input.
        UserDefaults.standard.set(false, forKey: key)
        try await waitForSections(["Apple", "Hidden1", "Other"])
        model.openProxyGroupOrderEditor()
        let orderContext = try #require(model.proxyGroupOrderEditorContext)
        #expect(model.saveProxyGroupOrder(["Other", "Hidden1", "Apple"], context: orderContext))
        model.proxyGroupOrderEditorContext = nil
        try await waitForSections(["Other", "Hidden1", "Apple"])

        UserDefaults.standard.set(true, forKey: key)
        try await waitForSections(["Apple"])
    }

    private func chooseVisibilityMenuItem(for name: String, hidden: Bool, model: AppViewModel) async throws {
        let item = try #require(CompactMenuItem.groupVisibility(named: name, model: model))
        guard case let .action(action) = item else {
            Issue.record("Expected a context-menu action")
            return
        }
        #expect(!action.isDisabled)
        #expect(action.symbol == (hidden ? "eye.slash" : "eye"))
        action.handler()
        for _ in 0..<100 {
            guard model.nativeProxyProviderError == nil,
                  model.nativeProxyProviderDocument?.groups.first(where: { $0.name == name })?.hidden != hidden else { break }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
