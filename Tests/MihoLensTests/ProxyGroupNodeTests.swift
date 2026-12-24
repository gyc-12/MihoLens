import Darwin
import Foundation
import SwiftUI
import Testing

@testable import MihoLens

struct NativeGroupNodeTests {
    @Test func reenableOnlyReplacesTheSoleExpectedFallback() throws {
        let change = NativeGroupNodeChange(group: "G", node: "B", disabled: false)
        let after = ProxyGroup(name: "G", all: ["B"])
        let before = ProxyGroup(name: "G", all: ["DIRECT"])
        try change.verifyCandidates(before: before, after: after, emptyFallback: "DIRECT")
        try change.verifyCandidates(before: .init(name: "G", all: ["COMPATIBLE"]), after: after)
        #expect(throws: NativeProxyProviderError.nodeMembershipChanged) {
            try change.verifyCandidates(before: before, after: after)
        }
        #expect(throws: NativeProxyProviderError.nodeMembershipChanged) {
            try change.verifyCandidates(before: before, after: .init(name: "G", all: ["B", "C"]), emptyFallback: "DIRECT")
        }
    }

    @Test func exactExclusionsPreserveManualRegexAndOtherGroups() throws {
        let service = NativeProxyProviderService()
        let url = URL(fileURLWithPath: "/tmp/group-node-eligibility-fixture.yaml")
        let manual = "^Expired$" + "\u{0060}" + "(?i)notice"
        let original = Data("""
            proxy-groups:
              - name: First
                type: fallback
                proxies: [DIRECT, REJECT] # keep the name order
                exclude-filter: '\(manual)'
                future-field: {enabled: true}
              - name: Other
                type: select
                proxies: [DIRECT]
            rules: ['MATCH,First'] # keep the route
            """.utf8)
        let document = try service.read(configURL: url, data: original)
        let node = "🇺🇸 US \u{0060} [One]+.($)\\!"
        let changed = try service.prepare(.setGroupNodeDisabled(.init(group: "First", node: node, disabled: true)), in: document)
        #expect(changed.changesRuntime)
        #expect(changed.affectedGroups == ["First"])
        #expect(changed.document.groups.first?.disabledNodes == [node])
        #expect(changed.document.groups.first?.excludeFilter == manual)
        #expect(changed.document.groups.last == document.groups.last)
        let yaml = String(decoding: changed.file.updatedData, as: UTF8.self)
        #expect(yaml.contains("proxies: [DIRECT, REJECT] # keep the name order"))
        #expect(yaml.contains("future-field: {enabled: true}"))
        #expect(yaml.contains("rules: ['MATCH,First'] # keep the route"))
        let updated = try service.prepare(.configureGroup(name: "First", draft: .init(type: "fallback",
            members: ["DIRECT", "REJECT"], excludeFilter: "^Manual$"), create: false), in: changed.document)
        #expect(updated.document.groups.first?.disabledNodes == [node])
        #expect(updated.document.groups.first?.excludeFilter == "^Manual$")
        let restored = try service.prepare(.setGroupNodeDisabled(.init(group: "First", node: node, disabled: false)), in: updated.document)
        #expect(restored.document.groups.first?.disabledNodes == [])
        #expect(restored.document.groups.first?.excludeFilter == "^Manual$")
        #expect(restored.document.groups.last == document.groups.last)
    }

    @Test func protectsCurrentFixedAndLastAndDetectsUnrelatedDifferences() throws {
        let change = NativeGroupNodeChange(group: "Group", node: "Bad", disabled: true)
        #expect(throws: NativeProxyProviderError.nodeCurrentlyInUse) {
            try change.validateBefore(.init(name: "Group", now: "Bad", all: ["Bad", "A"]))
        }
        #expect(throws: NativeProxyProviderError.nodeCurrentlyInUse) {
            try change.validateBefore(.init(name: "Group", now: "A", fixed: "Bad", all: ["A", "Bad"]))
        }
        #expect(throws: NativeProxyProviderError.nodeLastCandidate) {
            try change.validateBefore(.init(name: "Group", now: "Bad", all: ["Bad"]))
        }
        let before = ProxyGroup(name: "Group", now: "A", all: ["A", "Bad", "B", "ABad"])
        try change.verifyCandidates(before: before, after: .init(name: "Group", now: "A", all: ["A", "B", "ABad"]))
        #expect(throws: NativeProxyProviderError.nodeMembershipChanged) {
            try change.verifyCandidates(before: before, after: .init(name: "Group", now: "A", all: ["A", "ABad", "B"]))
        }
    }
}

@MainActor
struct ProxyGroupNodeMenuTests {
    @Test func pollingRetainsFixedNodeProtection() throws {
        let env = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        model.rememberAppliedProviderConfig(url: env.config, data: try Data(contentsOf: env.config))
        let response = Data(#"{"proxies":{"OpenAI":{"name":"OpenAI","now":"A","fixed":"B","all":["A","B"]}}}"#.utf8)
        model.applyProxyGroupsResponse(try JSONDecoder().decode(ProxyGroupsResponse.self, from: response), proxyProviders: [:])
        #expect(model.proxyGroups.first?.fixed == "B")
        let menu = CompactMenu(items: CompactMenuItem.groupNodeActions(node: "B", group: "OpenAI", model: model, beforeEditing: {}))
        #expect(!menu.menu.items[1].isEnabled)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil),
          arguments: ["COMPATIBLE", "DIRECT"])
    func restoresOnlyRemainingSubscriptionNode(fallback: String) async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let env = try NativeRuleTestEnvironment(realCoreBinary: binary)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let controller = "127.0.0.1:\(try self.freePort())"
        let fallbackField = fallback == "DIRECT" ? "empty-fallback: DIRECT" : ""
        let original = Data("""
            external-controller: "\(controller)"
            proxy-providers:
              source:
                type: inline
                payload: [{name: B, type: socks5, server: 127.0.0.1, port: 1}]
            proxy-groups:
              - name: G
                type: select
                use: [source]
                \(fallbackField)
            rules: ['MATCH,G']
            """.utf8)
        let service = NativeProxyProviderService()
        let document = try service.read(configURL: env.config, data: original)
        let edit = try service.prepare(.setGroupNodeDisabled(.init(group: "G", node: "B", disabled: true)), in: document)
        let yaml = edit.file.updatedData
        try yaml.write(to: env.config)
        model.controller = controller
        let client = MihomoAPIService(controller: controller, secret: nil)
        _ = try await model.processManager.start(configPath: env.config.path, controller: controller)
        defer { model.processManager.stopImmediately() }
        model.refreshNativeProxyProviderDocument()
        model.rememberAppliedProviderConfig(url: env.config, data: yaml)
        for _ in 0..<80 {
            if let snapshot: ProxyGroupsResponse = try? await client.request(.proxies),
               snapshot.proxies["G"]?.all == [fallback] {
                model.applyProxyGroupsResponse(snapshot, proxyProviders: nil)
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(model.proxyGroups.first { $0.name == "G" }?.all == [fallback])
        let scope = try #require(model.proxyGroupOrderScope)
        model.openProxyGroupNodeEdit(.init(group: "G", node: "B", disabled: false), scope: scope)
        let context = try #require(model.proxyGroupNodeEditContext)
        try await model.applyProxyGroupNodeEdit(context)
        let restored: ProxyGroupsResponse = try await client.request(.proxies)
        #expect(restored.proxies["G"]?.all == ["B"])
        #expect(model.configuredDisabledNodes(inProxyGroup: "G").isEmpty)
    }

    @Test func actualMenuHidesAndRevealsWithoutChangingMembershipOrConfig() throws {
        let env = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { env.model.cancelPolling(); env.clean() }
        let model = env.model
        let yaml = try Data(contentsOf: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: yaml)
        let group = ProxyGroup(name: "香港节点", type: "Selector", now: "fast", all: ["fast", "slow"])
        let other = ProxyGroup(name: "OpenAI", type: "Selector", now: "slow", all: ["slow"])
        model.applyProxyGroupsResponse(.init(proxies: [group.name: group, other.name: other]), proxyProviders: [:])
        let scope = try #require(model.proxyGroupOrderScope)
        let actions = CompactMenu(items: CompactMenuItem.groupNodeActions(node: "slow", group: group.name, model: model, beforeEditing: {}))
        actions.performAction(at: 0)
        #expect(model.hiddenNodes(inProxyGroup: group.name) == ["slow"])
        #expect(model.hiddenNodes(inProxyGroup: other.name).isEmpty)
        #expect(model.proxyGroups.first(where: { $0.name == group.name })?.all == group.all)
        #expect(ProxyGroupNodeVisibility.displayed(group.all, hidden: ["slow"], showHidden: false) == ["fast"])
        #expect(ProxyGroupNodeVisibility.displayed(group.all, hidden: ["slow"], showHidden: true) == group.all)
        #expect(ProxyGroupNodeVisibility(defaults: env.defaults).hiddenNodes(in: group.name, scope: scope) == ["slow"])
        #expect(ProxyGroupNodeVisibility(defaults: env.defaults).hiddenNodes(in: group.name, scope: .remoteController(UUID())).isEmpty)
        CompactMenu(items: CompactMenuItem.groupNodeActions(node: "slow", group: group.name, model: model, beforeEditing: {})).performAction(at: 0)
        #expect(model.hiddenNodes(inProxyGroup: group.name).isEmpty)
        #expect(try Data(contentsOf: env.config) == yaml)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func actualMenuEditsFallbackCandidatesInAnIsolatedCore() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let env = try NativeRuleTestEnvironment(realCoreBinary: binary)
        defer { env.model.cancelPolling(); env.clean() }
        let model = env.model
        let current = "US-A"
        let target = "🇺🇸 US \u{0060} [B]+.(*)\\!"
        let similar = target + "-backup"
        let port = try self.freePort()
        let controller = "127.0.0.1:\(port)"
        let yaml = Data("""
            external-controller: "\(controller)"
            profile: {store-selected: true}
            mode: rule
            proxy-providers:
              source:
                type: inline
                health-check: {enable: false}
                payload:
                  - {name: '\(current)', type: socks5, server: 127.0.0.1, port: 1}
                  - {name: '\(target)', type: socks5, server: 127.0.0.1, port: 1}
                  - {name: '\(similar)', type: socks5, server: 127.0.0.1, port: 1}
                  - {name: 'ManualIgnore', type: socks5, server: 127.0.0.1, port: 1}
            proxy-groups:
              - name: Group
                type: fallback
                use: [source]
                url: 'http://127.0.0.1:1/'
                interval: 0
                exclude-filter: '^ManualIgnore$'
              - {name: Other, type: select, use: [source]}
            rules: ['MATCH,Group']
            """.utf8)
        try yaml.write(to: env.config)
        model.controller = controller
        let client = MihomoAPIService(controller: controller, secret: nil)
        _ = try await model.processManager.start(configPath: env.config.path, controller: controller)
        defer { model.processManager.stopImmediately() }
        model.refreshNativeProxyProviderDocument()
        model.rememberAppliedProviderConfig(url: env.config, data: yaml)
        var prepared: (ProxyGroupsResponse, ProviderSummary)?
        for _ in 0..<80 {
            if let snapshot: ProxyGroupsResponse = try? await client.request(.proxies),
               let currentProviders: ProviderSummary = try? await client.request(.proxyProviders),
               currentProviders.providers["source"]?.proxies?.count == 4 {
                prepared = (snapshot, currentProviders)
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let (before, providers) = try #require(prepared, "The isolated mihomo controller never loaded the fixture")
        model.applyProxyGroupsResponse(before, proxyProviders: providers.providers)
        #expect(before.proxies["Group"]?.all == [current, target, similar])
        #expect(before.proxies["Group"]?.now == current)
        #expect(before.proxies["Other"]?.all.contains(target) == true)
        let menu = CompactMenu(items: CompactMenuItem.groupNodeActions(node: target, group: "Group", model: model, beforeEditing: {}))
        #expect(menu.menu.items[1].isEnabled)
        menu.performAction(at: 1)
        let context = try #require(model.proxyGroupNodeEditContext)
        try await model.applyProxyGroupNodeEdit(context)
        let after: ProxyGroupsResponse = try await client.request(.proxies)
        #expect(after.proxies["Group"]?.all == [current, similar])
        #expect(after.proxies["Group"]?.now == current)
        #expect(after.proxies["Other"]?.all == before.proxies["Other"]?.all)
        #expect(model.configuredDisabledNodes(inProxyGroup: "Group") == [target])
        let scope = try #require(model.proxyGroupOrderScope)
        model.openProxyGroupNodeEdit(.init(group: "Group", node: target, disabled: false), scope: scope)
        let reenable = try #require(model.proxyGroupNodeEditContext)
        #expect(!reenable.change.disabled)
        try await model.applyProxyGroupNodeEdit(reenable)
        let restored: ProxyGroupsResponse = try await client.request(.proxies)
        #expect(restored.proxies["Group"]?.all == before.proxies["Group"]?.all)
        #expect(restored.proxies["Other"]?.all == before.proxies["Other"]?.all)
        #expect(restored.proxies["Group"]?.now == current)
        #expect(model.configuredDisabledNodes(inProxyGroup: "Group").isEmpty)
        let final = try NativeProxyProviderService().read(configURL: env.config)
        #expect(final.groups.first?.excludeFilter == "^ManualIgnore$")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func isolatedAutomaticSelectionAndChecklist() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let env = try NativeRuleTestEnvironment(realCoreBinary: binary, systemProxy: SimulatedProxy())
        let model = env.model
        defer { model.cancelOwnedTasks(); model.processManager.stopImmediately(); env.clean() }
        let control = try freePort()
        var port = try freePort()
        while port == control { port = try freePort() }
        let controller = "127.0.0.1:\(control)"
        let secret = UUID().uuidString
        let yaml = Data("""
            external-controller: "\(controller)"
            secret: "\(secret)"
            mixed-port: \(port)
            allow-lan: false
            tun: {enable: false}
            mode: rule
            proxies:
              - {name: A, type: socks5, server: 127.0.0.1, port: 1}
              - {name: B, type: socks5, server: 127.0.0.1, port: 1}
            proxy-groups:
              - {name: Auto, type: url-test, proxies: [A,B], url: 'http://127.0.0.1:1/', interval: 0}
              - {name: Manual, type: select, proxies: [A,B]}
            rules: ['DOMAIN,one.test,REJECT', 'MATCH,REJECT']
            """.utf8)
        try yaml.write(to: env.config)
        model.controller = controller
        model.controllerSecret = secret
        model.autoCloseConnectionsOnSwitch = false
        _ = try await model.processManager.start(configPath: env.config.path, controller: controller)
        let client = MihomoAPIService(controller: controller, secret: secret)
        var loaded = false
        for _ in 0..<80 {
            if let _: VersionInfo = try? await client.request(.version) { loaded = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(loaded)
        await model.switchProxy(group: "Auto", target: "B")
        try #require(model.proxyGroups.first { $0.name == "Auto" }?.fixed == "B")
        #expect(await model.restoreAutomaticSelection(group: "Auto"))
        #expect(!(await model.restoreAutomaticSelection(group: "Manual")))
        let snapshot: ProxyGroupsResponse = try await client.request(.proxies)
        #expect(snapshot.proxies["Auto"]?.fixed == nil)
        let list = model.controllerSession.routeChecklist
        list.input = "one.test => REJECT\ntwo.test => DIRECT"
        await list.run(valid: { true }) { await model.testDomainRoute($0) }
        #expect(list.rows.map(\.mismatch) == [false, true])
        #expect(list.rows.allSatisfy { if case .matched = $0.outcome { return true }; return false })
        #expect(try Data(contentsOf: env.config) == yaml)
    }

    private func freePort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        try #require(withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        } == 0)
        try #require(withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        } == 0)
        return UInt16(bigEndian: address.sin_port)
    }
}
