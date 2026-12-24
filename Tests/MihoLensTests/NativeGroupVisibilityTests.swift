import Foundation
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
