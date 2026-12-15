import AppKit
import Foundation
import SwiftUI
import Testing
import Yams

@testable import MihoLens

@MainActor
struct NativeCoreSettingsTests {
    private let url = URL(fileURLWithPath: "/unused/portable.yaml")

    @Test func patchesOnlyTheRequestedBooleanWithoutReformatting() throws {
        let source = """
        # 明确区分顶层和 DNS IPv6
        ---
        allow-lan: true # LAN
        'ipv6': false   # IP
        dns: {enable: true, ipv6: false}
        tun: {enable: false}
        defaults: &default {type: select, proxies: [DIRECT]}
        proxy-groups:
          - {name: PROXY, <<: *default}
        rules:
          - MATCH,PROXY # miholens:custom
        ...
        """.replacingOccurrences(of: "\n", with: "\r\n")
        let edit = try NativeCoreSettingsService.prepare(key: "ipv6", value: true, url: url, data: Data(source.utf8))
        #expect(String(decoding: edit.updatedData, as: UTF8.self) ==
            source.replacingOccurrences(of: "'ipv6': false", with: "'ipv6': true"))
        let added = try NativeCoreSettingsService.prepare(key: "tcp-concurrent", value: true, url: url, data: edit.updatedData)
        #expect(String(decoding: added.updatedData, as: UTF8.self).contains("---\r\ntcp-concurrent: true\r\nallow-lan: true"))
        #expect(try !NativeDNSSettingsService().read(configURL: url, data: added.updatedData).dnsIPv6)
        let same = try NativeCoreSettingsService.prepare(key: "allow-lan", value: true, url: url, data: added.updatedData)
        #expect(!same.hasChanges)
    }

    @Test func supportsCompactMappingsAndRejectsAmbiguousTargets() throws {
        let flow = #"{"name":"中文🌐","ipv6":false,"dns":{"ipv6":false},"rules":["MATCH,DIRECT"]}"#
        let updated = try NativeCoreSettingsService.prepare(key: "ipv6", value: true, url: url, data: Data(flow.utf8))
        #expect(String(decoding: updated.updatedData, as: UTF8.self) ==
            #"{"name":"中文🌐","ipv6":true,"dns":{"ipv6":false},"rules":["MATCH,DIRECT"]}"#)
        let added = try NativeCoreSettingsService.prepare(key: "allow-lan", value: false, url: url, data: updated.updatedData)
        #expect(String(decoding: added.updatedData, as: UTF8.self).hasPrefix(#"{"allow-lan": false, "#))
        for bad in ["ipv6: true\nipv6: false\n", "ipv6: &share true\ndns: {ipv6: *share}\n",
                    "other: &flag true\nipv6: *flag\n", "ipv6: [true]\n", "invalid: ["] {
            #expect(throws: (any Error).self) {
                try NativeCoreSettingsService.prepare(key: "ipv6", value: false, url: url, data: Data(bad.utf8))
            }
        }
        for key in ["tun", "secret", "port", "dns.ipv6"] {
            #expect(throws: (any Error).self) {
                try NativeCoreSettingsService.prepare(key: key, value: true, url: url, data: Data(flow.utf8))
            }
        }
    }

    @Test func portableSettingsRespectInlineMapsCommentsHooksAndTypes() throws {
        let original = """
        # 个人配置 🌐
        mixed-port: 7890  # 不覆盖
        mode: 'Rule' # 保持
        log-level: silent # 级别
        tun:
          device: Meta
          enable: false # keep
          dns-hijack: [any:53]
        dns: {enable: false, ipv6: false} # separate
        rules: ['MATCH,DIRECT']
        """
        let changed: [String: ConfigPatchValue] = [
            "mode": .string("global"), "log-level": .string("warning"),
            "port": .int(8800), "socks-port": .int(8801), "redir-port": .int(0), "tproxy-port": .int(0),
            "tun": .object(["enable": .bool(true), "stack": .string("mixed")]),
        ]
        let result = try NativeCoreSettingsService.prepare(changed, url: url, data: Data(original.utf8))
        let text = String(decoding: result.updatedData, as: UTF8.self)
        #expect(text.contains("mixed-port: 7890  # 不覆盖") && text.contains("mode: global # 保持"))
        #expect(text.contains("log-level: warning # 级别") && text.contains("enable: true # keep"))
        #expect(text.contains("device: Meta") && text.contains("dns-hijack: [any:53]"))
        let snapshot = try NativeDNSSettingsService().read(configURL: url, data: result.updatedData)
        let dns = try NativeDNSSettingsService().prepareDNSIPv6(true, snapshot: snapshot)
        #expect(String(decoding: dns.updatedData, as: UTF8.self) ==
            text.replacingOccurrences(of: "ipv6: false", with: "ipv6: true"))
        let parsed = try #require(try Yams.load(yaml: text) as? [String: Any])
        let settings = NativeCoreSettingsService.fileSettings(parsed)
        #expect(settings.port == "8800" && settings.socksPort == "8801" && settings.mixedPort == "7890")
        #expect(settings.logLevel == "warning" && settings.mode == .global)
        let tun = NativeCoreSettingsService.tunPreferences(in: result.updatedData)
        #expect(tun.enabled && tun.stack == "mixed")
        for flow in ["tun: {}\nrules: []", "rules: []", #"{"tun":{"mtu":1400},"rules":[]}"#] {
            let edit = try NativeCoreSettingsService.prepare(["tun": .object(["enable": .bool(false), "stack": .string("system")])],
                                                             url: url, data: Data(flow.utf8))
            #expect(NativeCoreSettingsService.tunPreferences(in: edit.updatedData).stack == "system")
            if flow.contains("mtu") { #expect(String(decoding: edit.updatedData, as: UTF8.self).contains("1400")) }
        }
    }

    @Test func portableSettingsRejectOutOfRangeAndUnrelatedKeys() throws {
        let patches: [[String: ConfigPatchValue]] = [
            ["mixed-port": .int(-1)], ["port": .int(65536)], ["mode": .string("wrong")],
            ["log-level": .string("debug\nmode: direct")], ["log-level": .bool(true)],
            ["secret": .string("x")], ["bind-address": .string("*")], ["tun": .object(["device": .string("wrong")])],
            ["tun.enable": .bool(true)], ["dns": .object(["enable": .bool(true)])],
        ]
        for patch in patches {
            #expect(throws: (any Error).self) {
                try NativeCoreSettingsService.prepare(patch, url: url, data: Data("rules: []".utf8))
            }
        }
        let alias = "defaults: &shared {enable: false}\ntun: *shared\n"
        #expect(throws: (any Error).self) {
            try NativeCoreSettingsService.prepare(["tun": .object(["enable": .bool(true)])], url: url, data: Data(alias.utf8))
        }
    }

    @Test func processLogsRetainTheirSeverityAndDoNotGuessFromMessageText() {
        #expect(AppViewModel.processLogLevel(#"time="2026-12-13T21:25:09.123+08:00" level=error msg="TUN""#) == "error")
        #expect(AppViewModel.processLogLevel(#"time="now" level=warning msg="level=error""#) == "warning")
        #expect(AppViewModel.processLogLevel("level=fatal msg=stopped") == "error")
        #expect(AppViewModel.processLogLevel("normal line containing level=error") == "info")
        #expect(AppViewModel.processLogLevel("[mihomo config test] timeout after 10s") == "error")
        #expect(Endpoint.updateRuleProvider(name: "hidden").timeoutInterval == 60)
        #expect(Endpoint.updateRuleProvider(name: "hidden").usesLongRunningSession)
        #expect(Endpoint.getConfigs.timeoutInterval == 2)
        #expect(Endpoint.proxyDelay(name: "private", url: "https://private.invalid", timeout: 3000).diagnosticRoute == "GET /proxies/:node/delay")
    }

    @Test func stoppedProfileAndReplacementPayloadUseOnlyNativeKeys() throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.clean() }
        let data = Data("allow-lan: false\nbind-address: 127.0.0.1\nipv6: true\ntcp-concurrent: true\nmixed-port: 1111\ntun: {enable: true}\nrules: ['MATCH,DIRECT']\n".utf8)
        try data.write(to: env.config)
        env.model.settingsAllowLan = true
        env.model.refreshNativeRuleDocument()
        #expect(!env.model.settingsAllowLan && env.model.settingsIPv6 && env.model.settingsTCPConcurrent)
        let runtime: [String: JSONValue] = ["bind-address": .string("*"), "allow-lan": .bool(true), "ipv6": .bool(false), "tcp-concurrent": .bool(false),
                                            "mixed-port": .int(8123), "tun": .object(["enable": .bool(false)])]
        let rendered = try env.model.quickRuleService.reloadPayload(data, runtime: runtime,
                                                                   settingsFromFile: NativeCoreSettingsService.profileLoadKeys)
        let parsed = try #require(try Yams.load(yaml: rendered) as? [String: Any])
        #expect(parsed["bind-address"] as? String == "127.0.0.1")
        #expect(parsed["allow-lan"] as? Bool == false && parsed["ipv6"] as? Bool == true)
        #expect(parsed["tcp-concurrent"] as? Bool == true && parsed["mixed-port"] as? Int == 1111)
        #expect((parsed["tun"] as? [String: Any])?["enable"] as? Bool == false)
    }

    @Test func stockTemplateSeedsOfflineAndDoesNotReplaceCustomOrLinkedFiles() throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.clean() }
        let stock = env.config.deletingLastPathComponent().appendingPathComponent("MihoLens.yaml")
        env.model.seedBundledConfigIfNeeded()
        let data = try Data(contentsOf: stock)
        try ConfigImportService.validateClashConfigData(data)
        let yaml = String(decoding: data, as: UTF8.self)
        let map = try #require(try Yams.load(yaml: yaml) as? [String: Any])
        #expect(map["allow-lan"] as? Bool == false)
        #expect(map["external-controller"] as? String == "127.0.0.1:9090")
        #expect(map["proxy-providers"] == nil && map["rule-providers"] == nil && map["geox-url"] == nil)
        #expect(map["rules"] as? [String] == ["MATCH,PROXY"])
        #expect((map["proxy-groups"] as? [[String: Any]])?.first?["proxies"] as? [String] == ["DIRECT"])
        #expect(!AppViewModel.isLegacyBundledTemplate(data))
        let original = Data(repeating: 0x41, count: 10760)
        try original.write(to: stock)
        env.model.seedBundledConfigIfNeeded()
        #expect(try Data(contentsOf: stock) == original)
        try FileManager.default.removeItem(at: stock)
        try FileManager.default.createSymbolicLink(at: stock, withDestinationURL: env.config)
        let personal = try Data(contentsOf: env.config)
        env.model.seedBundledConfigIfNeeded()
        #expect(try Data(contentsOf: env.config) == personal)
        #expect(try stock.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
    }

    @Test func nativeValuesWinOverCachedPreferencesAcrossProfiles() throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.clean() }
        let model = env.model
        for flag in [true, false] {
            model.settingsAllowLan = !flag
            model.settingsIPv6 = !flag
            model.settingsTCPConcurrent = !flag
            model.settingsMixedPort = "15555"
            let data = Data(#"{"allow-lan":\#(flag),"ipv6":\#(flag),"tcp-concurrent":\#(flag),"mixed-port":7890}"#.utf8)
            model.syncEditableSettings(from: try JSONDecoder().decode(ConfigSnapshot.self, from: data))
            #expect(model.settingsAllowLan == flag && model.settingsIPv6 == flag && model.settingsTCPConcurrent == flag)
            #expect(model.settingsMixedPort == "7890")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_LEGACY_TEMPLATE"] != nil))
    func onlyUnmodifiedLegacyStarterIsUpgraded() throws {
        let path = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_LEGACY_TEMPLATE"])
        let legacy = try Data(contentsOf: URL(fileURLWithPath: path))
        try #require(AppViewModel.isLegacyBundledTemplate(legacy))
        let env = try NativeRuleTestEnvironment()
        defer { env.clean() }
        let stock = env.config.deletingLastPathComponent().appendingPathComponent("MihoLens.yaml")
        try legacy.write(to: stock)
        env.model.seedBundledConfigIfNeeded()
        let next = try Data(contentsOf: stock)
        #expect(next == (try Data(contentsOf: #require(AppResourceBundleLocator.bundledConfigTemplateURL()))))
        var modified = legacy
        modified[0] = 0x23
        try modified.write(to: stock)
        env.model.seedBundledConfigIfNeeded()
        #expect(try Data(contentsOf: stock) == modified)
        #expect(throws: (any Error).self) {
            try NativeConfigTransaction.installTemplate(next, at: stock, replacing: legacy)
        }
        #expect(try Data(contentsOf: stock) == modified)
        try legacy.write(to: stock)
        env.model.remoteConfigSubscriptions[stock.lastPathComponent] = RemoteConfigSubscription(urlString: "https://example.invalid/file")
        env.model.persistRemoteConfigSubscriptions()
        env.model.seedBundledConfigIfNeeded()
        #expect(try Data(contentsOf: stock) == legacy)
    }

    private func columns(_ layout: AttachedCascadeLayout) -> some View {
        let nodes = (0..<100).map { $0 == 76 ? "US-手动" : ($0 == 5 ? "JP-手动" : "node-\($0)") }
        return ProxyCascadeColumns(layout: layout) {
            FoldableNodesList(nodes: nodes, folded: [], timedOut: [], language: .en,
                              typeForNode: { _ in nil }, delayForNode: { _ in nil },
                              embedsScrollView: true, selectedNode: "US-手动") { node in
                Text(verbatim: node).frame(height: 28)
            }
        } secondary: { _ in
            Text(verbatim: "JP-手动")
        }
        .frame(width: layout.totalWidth - 16, height: 320)
    }

    @Test func cascadeKeepsPrimaryScrollWhenOpeningJPBesideSelectedUS() async throws {
        _ = NSApplication.shared
        let initial = AttachedCascadeLayout.single(width: 320)
        let host = NSHostingController(rootView: columns(initial))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 304, height: 320),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentViewController = host
        defer { window.contentViewController = nil }
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 1000 { return scroll }
            for child in view.subviews { if let match = find(child) { return match } }
            return nil
        }
        func settle() async throws {
            host.view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(90))
            host.view.layoutSubtreeIfNeeded()
        }
        // ScrollViewReader may need a second layout pass to measure a distant lazy row.
        // Wait for that initial positioning to settle before simulating a user's scroll.
        for _ in 0..<20 {
            try await settle()
            if let scroll = find(host.view), scroll.documentVisibleRect.minY > 500 { break }
        }
        let scroll = try #require(find(host.view))
        try #require(scroll.documentVisibleRect.minY > 500)
        var stableSamples = 0
        var previous = scroll.documentVisibleRect.minY
        for _ in 0..<20 {
            try await settle()
            let current = scroll.documentVisibleRect.minY
            stableSamples = abs(current - previous) < 1 ? stableSamples + 1 : 0
            previous = current
            if stableSamples == 3 { break }
        }
        try #require(stableSamples == 3)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settle()
        let before = scroll.documentVisibleRect.minY
        try #require(abs(before - 100) < 2)
        let layouts: [AttachedCascadeLayout] = [
            .split(side: .right, primaryWidth: 320, secondaryWidth: 304), initial,
            .split(side: .left, primaryWidth: 320, secondaryWidth: 304), initial,
            .drillDown(width: 320), initial,
        ]
        for layout in layouts {
            window.setContentSize(NSSize(width: layout.totalWidth - 16, height: 320))
            host.rootView = columns(layout)
            try await settle()
            let current = try #require(find(host.view))
            #expect(current === scroll)
            #expect(abs(current.documentVisibleRect.minY - before) < 2)
        }
    }
}
