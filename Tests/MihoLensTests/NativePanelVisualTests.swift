import AppKit
import Foundation
import SwiftUI
import Testing

@testable import MihoLens

@MainActor
struct NativePanelVisualTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderSettingsScopesForVisualReview() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.model.cancelPolling(); environment.clean() }
        try self.populate(environment)
        let model = environment.model
        let machine = RemoteMachine(name: "HomeNAS", host: "127.0.0.2")
        model.remoteMachineStore.addMachine(machine)
        for remote in [false, true] {
            model.remoteMachineStore.selectTarget(remote ? .remote(machine) : .local)
            model.controller = remote ? "127.0.0.2:1" : "127.0.0.1:1"
            for language in AppLanguage.allCases {
                model.uiLanguage = language
                for (appearance, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                    for scope in SettingsScope.allCases {
                        let filename = "settings-\(scope)-\(remote ? "remote" : "local")-\(language.rawValue)-\(appearance).png"
                        let content = SystemTabView(scope: .constant(scope)).padding(MenuBarLayoutTokens.panelInset)
                        try self.render(content, model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 900),
                                        scheme: scheme, path: directory.appendingPathComponent(filename))
                    }
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderCachedIPQualityForVisualReview() throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore(detectedBinaryPath: "/fixture/mihomo"))
        defer { environment.model.cancelPolling(); environment.clean() }
        try self.populate(environment)
        let model = environment.model
        let group = try #require(model.proxyGroups.first { $0.name == "OpenAI" })
        let selection = BatchUnlockCandidateBuilder.candidates(from: group.all, timedOutNodes: ["Timeout"], skipTimedOut: true)
        let run = BatchIPQualityRun(model: model, source: .group(group.name), selection: selection, skipTimedOut: true, includeIPv6: false)
        let report = try #require(BatchIPQualityProbe.parseIPPure(Data(#"{"ip":"192.0.2.5","countryCode":"HK","fraudScore":9}"#.utf8)))
        let rows = selection.nodes.enumerated().map { index, name in
            BatchIPQualityNodeItem(nodeName: name, orderIndex: index, status: index == 0
                ? .completed(report: report, elapsedMs: 123) : .failed(reason: .timeout, elapsedMs: 6000))
        }
        model.ipQualityHistory.save(rows, for: run)
        for language in AppLanguage.allCases {
            model.uiLanguage = language
            for (appearance, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                model.defaults.set(scheme == .light ? 4 : 8, forKey: "miholens.ip_quality.concurrency")
                try self.render(NetworkCheckSheet(context: .ipQuality(.group(group.name))), model: model,
                                size: CGSize(width: NetworkCheckSheet.width, height: MenuBarLayoutTokens.Sheet.tallHeight),
                                scheme: scheme, path: root.appendingPathComponent("cached-\(language.rawValue)-\(appearance).png"))
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderGroupRegionPresetsForVisualReview() throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        let directory = root.appendingPathComponent("group-region-presets")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.model.cancelPolling(); environment.clean() }
        try self.populate(environment)
        let model = environment.model
        model.openNewGroupEditor()
        let context = try #require(model.groupEditorContext)
        #expect(context.group == nil)
        for language in AppLanguage.allCases {
            model.uiLanguage = language
            for (appearance, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                let suffix = "\(language.rawValue)-\(appearance).png"
                try self.render(NativeGroupEditorView(context: context), model: model,
                                size: CGSize(width: MenuBarLayoutTokens.Sheet.width, height: MenuBarLayoutTokens.Sheet.tallHeight),
                                scheme: scheme, path: directory.appendingPathComponent("new-group-\(suffix)"))
                let picker = NativeGroupRegionPicker(selection: .constant([.hongKong, .singapore]), originalPattern: "(?i)priority",
                                                     onCancel: {}, onApply: { _ in })
                try self.render(picker, model: model, size: CGSize(width: 328, height: 328), scheme: scheme,
                                path: directory.appendingPathComponent("picker-\(suffix)"))
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderProxyGroupOrderForVisualReview() throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        let directory = root.appendingPathComponent("proxy-group-order")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.model.cancelPolling(); environment.clean() }
        let model = environment.model
        model.controller = "127.0.0.1:1"
        let original = try Data(contentsOf: environment.config)
        model.rememberAppliedProviderConfig(url: environment.config, data: original)
        model.proxyGroups = [
            ProxyGroup(name: "PROXY", type: "Selector", now: "JP", all: ["JP", "AI", "HK"]),
            ProxyGroup(name: "AI", type: "Selector", now: "AI-799-US", all: ["AI-799-US", "JP"]),
            ProxyGroup(name: "Google", type: "Selector", now: "AI", all: ["AI", "HK"]),
            ProxyGroup(name: "低倍率", type: "Selector", now: "DIRECT", all: ["DIRECT"], hidden: true),
            ProxyGroup(name: "JP", type: "URLTest", now: "JP01", all: ["JP01"]),
            ProxyGroup(name: "Long international route with a long group name for truncation", now: "DIRECT", all: ["DIRECT"]),
        ]
        guard case let .action(action) = CompactMenuItem.proxyGroupDisplayOrder(model: model) else {
            Issue.record("Expected the real proxy group menu action")
            return
        }
        action.handler()
        let initial = try #require(model.proxyGroupOrderEditorContext)
        #expect(model.saveProxyGroupOrder(["AI", "JP", "PROXY", "Google", "低倍率",
                                           "Long international route with a long group name for truncation"], context: initial))
        action.handler()
        let context = try #require(model.proxyGroupOrderEditorContext)
        model.proxyGroupOrderEditorContext = nil
        for language in AppLanguage.allCases {
            model.uiLanguage = language
            let suffix = "\(language.rawValue).png"
            try self.render(ProxyGroupOrderEditorView(context: context), model: model,
                            size: CGSize(width: MenuBarLayoutTokens.Sheet.width, height: MenuBarLayoutTokens.Sheet.height),
                            scheme: .light, path: directory.appendingPathComponent("editor-\(suffix)"))
            let layout = PopoverLayoutModel(maxPanelHeight: 640, preferredPanelHeight: 640)
            try self.render(MenuBarRootView(), model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 640),
                            scheme: .light, layout: layout, path: directory.appendingPathComponent("panel-\(suffix)"))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderGroupNodeEligibilityForVisualReview() throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        let directory = root.appendingPathComponent("group-node-eligibility")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.model.cancelPolling(); environment.clean() }
        let model = environment.model
        let document = try #require(model.nativeProxyProviderDocument)
        let scope = ProxyGroupOrderScope.localProfile(environment.config)
        let context = ProxyGroupNodeEditContext(scope: scope, document: document,
            change: .init(group: "AI-799-US", node: "799-US-F02", disabled: true), isSubscription: true)
        for language in AppLanguage.allCases {
            model.uiLanguage = language
            let name = language.rawValue
            try self.render(ProxyGroupNodeEligibilityView(context: context), model: model,
                            size: CGSize(width: MenuBarLayoutTokens.Sheet.width, height: MenuBarLayoutTokens.Sheet.height),
                            scheme: .light, path: directory.appendingPathComponent("confirmation-\(name).png"))
            let popup = AttachedPopoverSurface(width: 320, maxHeight: 330, embedsScrollView: false) {
                ProxyGroupPopoverBody(nodes: ["799-US-auto", "799-US-F01", "799-US-T1"], folded: [],
                    selectedNode: "799-US-auto", typeForNode: { _ in "Vless" }, timedOut: [],
                    delayForNode: { _ in 435 }, language: language,
                    hiddenNodes: ["799-US-F01"], disabledNodes: ["799-US-F02"], onReenable: { _ in })
                {
                    AppSectionHeader("AI-799-US", count: "3").padding(.bottom, 6)
                } row: { node in
                    ProxyGroupPopoverNodeItem(title: node, typeText: "Vless", delayText: "435ms",
                        delaySamples: [435], latestSample: nil, language: language, isTesting: false,
                        selected: node == "799-US-auto", testLatencyLabel: "Latency", onTestLatency: {}, action: {})
                }
            }
            try self.render(popup, model: model, size: CGSize(width: 320, height: 330),
                            scheme: .light, path: directory.appendingPathComponent("popover-\(name).png"))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderFallbackDisclosureForVisualReview() throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        let directory = root.appendingPathComponent("fallback-disclosure")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let environment = try NativeRuleTestEnvironment()
        defer { environment.model.cancelPolling(); environment.clean() }
        let model = environment.model
        model.controller = "127.0.0.1:1"
        let fallback = ProxyGroup(name: "AI-799-US", type: "Fallback", now: "799-US-slow", all: ["799-US-slow", "799-US-T1"])
        let longName = "AI-799-US · International long-name fallback · 备用路线"
        let narrow = ProxyGroup(name: longName, type: "Fallback", now: "799-US-slow", all: fallback.all)
        let groups = [fallback, narrow]
        let target = try #require(NestedProxyGroupResolver.resolve(named: fallback.name, in: groups, ancestors: ["AI"]))
        #expect(target.memberInteraction == .inspect)
        for (label, width, expanded) in [("normal", 320.0, false), ("narrow", 248.0, false), ("open", 248.0, true)] {
            try self.render(self.fallbackDisclosureMenu(groups: groups, target: target, width: width, expanded: expanded),
                            model: model, size: CGSize(width: width, height: 190), scheme: .light,
                            path: directory.appendingPathComponent("\(label).png"))
        }
    }

    private func fallbackDisclosureMenu(
        groups: [ProxyGroup], target: NestedProxyGroupResolver.Target, width: CGFloat, expanded: Bool) -> some View
    {
        let language = AppLanguage.allCases.first(where: { $0.rawValue == "zh-Hans" }) ?? .en
        let layout: AttachedCascadeLayout = expanded ? .drillDown(width: width) : .single(width: width)
        return AttachedPopoverSurface(width: width, maxHeight: 190, embedsScrollView: false) {
            ProxyCascadeColumns(layout: layout) {
                ProxyGroupPopoverBody(nodes: groups.map(\.name), folded: [], selectedNode: target.group.name,
                    typeForNode: { _ in "Fallback" }, timedOut: [], delayForNode: { _ in 503 }, language: language)
                {
                    AppSectionHeader("AI", count: "\(groups.count)").padding(.bottom, 6)
                } row: { name in
                    let expandable = NestedProxyGroupResolver.resolve(named: name, in: groups, ancestors: ["AI"])
                    ProxyGroupPopoverNodeItem(title: name, typeText: "Fallback", resolvedSelectionText: target.group.now,
                        dialerProxy: name == target.group.name ? nil : "Very Long Relay Dialer Name",
                        delayText: "503ms", delaySamples: [503], latestSample: nil,
                        language: language, isTesting: false, selected: name == target.group.name, testLatencyLabel: "测速",
                        expandSubgroupDirection: expandable == nil ? nil : .right,
                        expandSubgroupLabel: expandable.map { "展开 \($0.group.name)" },
                        onToggleSubgroup: expandable.map { _ in {} }, onTestLatency: {}, action: {})
                }
            } secondary: { _ in
                ProxyGroupPopoverBody(nodes: target.group.all, folded: [], selectedNode: target.group.now,
                    typeForNode: { _ in "Trojan" }, timedOut: [], delayForNode: { _ in 503 }, language: language)
                {
                    AppSectionHeader(target.group.name).padding(.bottom, 4)
                    SheetNote(text: L10n.t("ui.nodes.fallback_read_only", language: language)).padding(.bottom, 6)
                } row: { node in
                    ProxyGroupPopoverNodeItem(title: node, typeText: "Trojan", delayText: "503ms",
                        delaySamples: [503], latestSample: nil, language: language, isTesting: false,
                        selected: node == target.group.now, testLatencyLabel: "测速", onTestLatency: {}, action: nil)
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderTrafficStatisticsForVisualReview() async throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        let directory = root.appendingPathComponent("traffic-statistics")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        let url = model.workingDirectoryManager.rootDirectoryURL.appendingPathComponent("traffic-stats.sqlite")
        let store = try TrafficStatisticsStore(databaseURL: url)
        let now = Date()
        let calendar = Calendar.current
        let hours = TrafficStatisticsRange.day.bucketStarts(now: now, calendar: calendar)
        let days = TrafficStatisticsRange.month.bucketStarts(now: now, calendar: calendar)
        let sites = ["updates.example.com", "stream.example.com", "assets.example.com", "cdn.example.net", "api.example.net"]
        let timestamps = Array(days.dropLast(2)) + hours
        var entries: [TrafficUsageEntry] = []
        for (offset, timestamp) in timestamps.enumerated() {
            for (index, domain) in sites.enumerated() {
                let key = TrafficUsageEntry.Key(targetID: "local", bucketTimestamp: timestamp,
                    appName: index < 3 ? "Safari" : (index == 3 ? "curl" : ""), domain: domain,
                    outbound: index.isMultiple(of: 2) ? .proxy : .direct,
                    policy: index.isMultiple(of: 2) ? "Work" : "DIRECT")
                let path = index < 3 ? "/Applications/Safari.app" : (index == 3 ? "/usr/bin/curl" : "")
                let upload = Int64(329_500 * ((offset + index) % 11 + 2))
                let download = Int64(2_865_000 * ((offset * 7 + index) % 13 + 1))
                entries.append(TrafficUsageEntry(key: key, appPath: path, upload: upload, download: download, connHits: 1))
            }
        }
        try store.upsert(entries: entries, now: now)
        try store.runMaintenance(now: now)
        let size = CGSize(width: MenuBarLayoutTokens.Sheet.wideWidth, height: MenuBarLayoutTokens.Sheet.tallHeight)
        for language in AppLanguage.allCases {
            model.uiLanguage = language
            for (appearance, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                let suffix = "\(language.rawValue)-\(appearance).png"
                try await self.renderTrafficSheet(TrafficStatisticsView(dimension: .policies, expandedName: "Work"), model: model,
                                size: size, scheme: scheme, scrollOffset: 230, path: directory.appendingPathComponent("policies-\(suffix)"))
                try await self.renderTrafficSheet(TrafficStatisticsView(expandedName: "Safari"), model: model, size: size,
                                scheme: scheme, path: directory.appendingPathComponent("day-apps-\(suffix)"))
                try await self.renderTrafficSheet(TrafficStatisticsView(range: .month, dimension: .domains, expandedName: sites[3]), model: model,
                                size: size, scheme: scheme, scrollOffset: 170, path: directory.appendingPathComponent("month-domains-\(suffix)"))
            }
        }
    }

    private func renderTrafficSheet(_ sheet: TrafficStatisticsView, model: AppViewModel, size: CGSize,
                                    scheme: ColorScheme, scrollOffset: CGFloat = 0, path: URL) async throws {
        let frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        defer { window.contentView = nil; window.close() }
        let host = NSHostingView(rootView: sheet.environmentObject(model).environment(\.colorScheme, scheme))
        window.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        if scrollOffset > 0, let scroll = self.scrollViews(in: host).first {
            let limit = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentSize.height)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: min(scrollOffset, limit)))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(100))
        }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: path)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderConfigSwitcherForVisualReview() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let environment = try NativeRuleTestEnvironment()
        defer { environment.model.cancelPolling(); environment.clean() }
        let model = environment.model
        model.controller = "127.0.0.1:1"
        let local = ["MihoLens.yaml", "default_limit_manual.yaml", "default_limit.yaml"]
        let remote = "Weekly-travel-subscription-with-a-long-filename.yaml"
        model.remoteConfigSubscriptions = [remote: RemoteConfigSubscription(urlString: "https://example.invalid/travel")]
        model.ssidStrategyRules = [SSIDStrategyRule(ssid: "Studio Wi-Fi", configFileName: remote)]
        for language in AppLanguage.allCases {
            model.uiLanguage = language
            for (appearance, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                for mixed in [false, true] {
                    model.availableConfigFileNames = mixed ? local + [remote] : local
                    model.selectedConfigName = mixed ? remote : local[1]
                    let size = CGSize(width: ConfigSwitcherMenu.width, height: mixed ? 468 : 380)
                    let surface = AttachedPopoverSurface(width: size.width, maxHeight: size.height) {
                        ConfigSwitcherMenu(dismiss: {})
                    }
                    let filename = "config-switcher-\(mixed ? "mixed" : "local")-\(language.rawValue)-\(appearance).png"
                    try render(surface, model: model, size: size, scheme: scheme, path: directory.appendingPathComponent(filename))
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderNativePanelForVisualReview() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for language in AppLanguage.allCases {
            for (appearance, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
                defer { environment.model.cancelPolling(); environment.clean() }
                try self.populate(environment)
                let model = environment.model
                model.uiLanguage = language
                let suffix = "\(language.rawValue)-\(appearance).png"

                for tab in RootTab.allCases {
                    model.activeMenuTab = tab
                    model.apiStatus = .healthy
                    let layout = PopoverLayoutModel(maxPanelHeight: 640, preferredPanelHeight: 640)
                    try self.render(MenuBarRootView(), model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 640),
                                    scheme: scheme, layout: layout, path: directory.appendingPathComponent("panel-\(tab.rawValue)-\(suffix)"))
                    #expect(layout.resolvedPanelHeight <= layout.maxPanelHeight)
                }
                for tab in [RootTab.proxy, .rules] {
                    model.activeMenuTab = tab
                    let layout = PopoverLayoutModel(maxPanelHeight: 640, preferredPanelHeight: 640)
                    try self.render(MenuBarRootView(), model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 640),
                                    scheme: scheme, layout: layout, scrollOffset: 280,
                                    path: directory.appendingPathComponent("scrolled-\(tab.rawValue)-\(suffix)"))
                    let short = PopoverLayoutModel(maxPanelHeight: 360, preferredPanelHeight: 360)
                    try self.render(MenuBarRootView(), model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 360),
                                    scheme: scheme, layout: short, path: directory.appendingPathComponent("short-\(tab.rawValue)-\(suffix)"))
                    #expect(short.resolvedPanelHeight <= 360)
                    let scrolledShort = PopoverLayoutModel(maxPanelHeight: 360, preferredPanelHeight: 360)
                    try self.render(MenuBarRootView(), model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 360),
                                    scheme: scheme, layout: scrolledShort, scrollOffset: 280,
                                    path: directory.appendingPathComponent("short-scrolled-\(tab.rawValue)-\(suffix)"))
                }
                model.activeMenuTab = .system
                let systemLayout = PopoverLayoutModel(maxPanelHeight: 640, preferredPanelHeight: 640)
                try self.render(MenuBarRootView(), model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 640),
                                scheme: scheme, layout: systemLayout, scrollOffset: .greatestFiniteMagnitude,
                                path: directory.appendingPathComponent("scrolled-system-\(suffix)"))
                let expandedSystem = ScrollView {
                    SystemTabView(scope: .constant(.core), isSecondaryPortsExpanded: true).padding(MenuBarLayoutTokens.panelInset)
                }
                try self.render(expandedSystem, model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 520),
                                scheme: scheme, scrollOffset: .greatestFiniteMagnitude,
                                path: directory.appendingPathComponent("scrolled-system-expanded-\(suffix)"))
                model.settingsPort = "7891"
                try self.render(MenuBarRootView(), model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 640),
                                scheme: scheme, layout: systemLayout, scrollOffset: .greatestFiniteMagnitude,
                                path: directory.appendingPathComponent("scrolled-system-http-\(suffix)"))
                model.settingsPort = "0"
                model.activeMenuTab = .proxy
                model.defaults.set(true, forKey: "miholens.proxy.traffic.show_chart")
                let chartLayout = PopoverLayoutModel(maxPanelHeight: 640, preferredPanelHeight: 640)
                try self.render(MenuBarRootView(), model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 640),
                                scheme: scheme, layout: chartLayout,
                                path: directory.appendingPathComponent("panel-proxy-chart-\(suffix)"))
                model.defaults.set(false, forKey: "miholens.proxy.traffic.show_chart")
                model.proxyStore.groupLatencyLoading.insert("OpenAI")
                let testingLayout = PopoverLayoutModel(maxPanelHeight: 640, preferredPanelHeight: 640)
                try self.render(MenuBarRootView(), model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 640),
                                scheme: scheme, layout: testingLayout, scrollOffset: 280,
                                path: directory.appendingPathComponent("testing-proxy-\(suffix)"))
                model.proxyStore.groupLatencyLoading.remove("OpenAI")
                let document = try #require(model.nativeRuleDocument)
                let quick = QuickRuleEditorContext(configURL: environment.config,
                    target: QuickRuleTarget(type: .domain, value: "api.example.com"), policies: document.policies,
                    originalConfig: document.originalData, providers: [], isSubscription: true, notice: nil)
                try self.render(QuickRuleEditorView(context: quick), model: model,
                                size: CGSize(width: MenuBarLayoutTokens.Sheet.width, height: MenuBarLayoutTokens.Sheet.height),
                                scheme: scheme, path: directory.appendingPathComponent("sheet-quick-rule-\(suffix)"))
                try self.render(NativeRuleEditorView(context: NativeRuleEditorContext(document: document, entry: document.entries[0], isSubscription: true)),
                                model: model, size: CGSize(width: MenuBarLayoutTokens.Sheet.width, height: MenuBarLayoutTokens.Sheet.tallHeight),
                                scheme: scheme, path: directory.appendingPathComponent("sheet-native-rule-\(suffix)"))
                let chrome = ApplicationRoutingCandidate(name: "Google Chrome", processName: "Google Chrome",
                    processPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", bundlePath: nil)
                let curl = ApplicationRoutingCandidate(name: "curl", processName: "curl", processPath: "/usr/bin/curl", bundlePath: nil)
                let appContext = ApplicationRuleEditorContext(document: document, selected: chrome, observed: [chrome, curl],
                                                              processMode: "off", fileProcessMode: "off", isSubscription: true)
                try self.render(ApplicationRuleEditorView(context: appContext, applications: [chrome, curl]), model: model,
                                size: CGSize(width: MenuBarLayoutTokens.Sheet.wideWidth, height: MenuBarLayoutTokens.Sheet.tallHeight),
                                scheme: scheme, path: directory.appendingPathComponent("sheet-application-\(suffix)"))
                let providerDocument = try #require(model.nativeProxyProviderDocument)
                let editGroup = try #require(providerDocument.groups.first)
                let context = GroupEditorContext(document: providerDocument, group: editGroup, willReload: true, isSubscription: true)
                try self.render(NativeGroupEditorView(context: context), model: model,
                                size: CGSize(width: MenuBarLayoutTokens.Sheet.width, height: MenuBarLayoutTokens.Sheet.tallHeight),
                                scheme: scheme, path: directory.appendingPathComponent("sheet-group-editor-\(suffix)"))
                let checkSize = CGSize(width: NetworkCheckSheet.width, height: MenuBarLayoutTokens.Sheet.tallHeight)
                try self.render(NetworkCheckSheet(context: .current), model: model, size: checkSize,
                                scheme: scheme, path: directory.appendingPathComponent("sheet-site-checks-\(suffix)"))
                try self.render(NetworkCheckSheet(context: .batch(.group("OpenAI"))), model: model, size: checkSize,
                                scheme: scheme, path: directory.appendingPathComponent("sheet-batch-unlock-\(suffix)"))
                try self.render(NetworkCheckSheet(context: .ipQuality(.group("OpenAI"))), model: model, size: checkSize,
                                scheme: scheme, path: directory.appendingPathComponent("sheet-batch-ip-quality-\(suffix)"))
                for operation in [ProxyProviderEditorContext.Operation.add, .edit, .enable, .disable, .delete] {
                    let entry = operation == .add ? nil : providerDocument.entries.first { $0.enabled == (operation != .enable) }
                    let context = ProxyProviderEditorContext(document: providerDocument, operation: operation, entry: entry,
                                                             isSubscription: true, willReload: true)
                    try self.render(ProxyProviderEditorView(context: context), model: model,
                                    size: CGSize(width: MenuBarLayoutTokens.Sheet.width, height: operation == .add || operation == .edit ? 540 : 440),
                                    scheme: scheme, path: directory.appendingPathComponent("sheet-provider-\(operation)-\(suffix)"))
                }
                try self.render(ProxyGroupDetailView(name: "OpenAI"), model: model,
                                size: CGSize(width: MenuBarLayoutTokens.Sheet.wideWidth, height: MenuBarLayoutTokens.Sheet.height),
                                scheme: scheme, path: directory.appendingPathComponent("sheet-group-\(suffix)"))
                try self.render(ConnectionDetailView(snapshot: try #require(model.connectionsStore.connections.first)), model: model,
                                size: CGSize(width: MenuBarLayoutTokens.Sheet.wideWidth, height: MenuBarLayoutTokens.Sheet.height),
                                scheme: scheme, path: directory.appendingPathComponent("sheet-connection-\(suffix)"))
                try self.render(ConnectionDetailView(snapshot: try #require(model.connectionsStore.connections.first)), model: model,
                                size: CGSize(width: MenuBarLayoutTokens.Sheet.wideWidth, height: MenuBarLayoutTokens.Sheet.height),
                                scheme: scheme, scrollOffset: 260,
                                path: directory.appendingPathComponent("scrolled-sheet-connection-\(suffix)"))
                try self.render(ProxyGroupDetailView(name: "OpenAI"), model: model,
                                size: CGSize(width: MenuBarLayoutTokens.Sheet.wideWidth, height: MenuBarLayoutTokens.Sheet.height),
                                scheme: scheme, scrollOffset: 260,
                                path: directory.appendingPathComponent("scrolled-sheet-group-\(suffix)"))
                try self.render(self.nodeMenu(language: language), model: model,
                                size: CGSize(width: 320, height: 350), scheme: scheme,
                                path: directory.appendingPathComponent("node-menu-\(suffix)"))
                model.defaults.set(true, forKey: "miholens.proxy.group.show_latency_history")
                try self.render(self.nodeMenu(language: language), model: model,
                                size: CGSize(width: 320, height: 350), scheme: scheme,
                                path: directory.appendingPathComponent("node-menu-history-\(suffix)"))
                model.defaults.set(false, forKey: "miholens.proxy.group.show_latency_history")
                try self.render(self.componentGallery(language: language), model: model,
                                size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 400), scheme: scheme,
                                path: directory.appendingPathComponent("components-\(suffix)"))
                let root = ProxyGroupsViewModel()
                model.proxyGroups = [ProxyGroup(name: "很长的策略组名称 / International streaming and work services", type: "Selector",
                                               now: "Hong Kong · Premium international route with a long node name",
                                               all: ["Hong Kong · Premium international route with a long node name"])]
                root.updateFilteredProxyGroups(from: model.proxyGroups, hideHiddenGroups: false, currentMode: .rule)
                try self.render(ScrollView { ProxyTabView(rootViewModel: root) }, model: model,
                                size: CGSize(width: MenuBarLayoutTokens.contentWidth, height: 680), scheme: scheme,
                                path: directory.appendingPathComponent("long-group-\(suffix)"))

                let empty = try NativeRuleTestEnvironment()
                defer { empty.clean() }
                try Data("rules: []\n".utf8).write(to: empty.config)
                empty.model.refreshNativeRuleDocument()
                empty.model.uiLanguage = language
                empty.model.controller = "127.0.0.1:1"
                empty.model.statusBarDisplayMode = .iconOnly
                for tab in RootTab.allCases {
                    empty.model.activeMenuTab = tab
                    let layout = PopoverLayoutModel(maxPanelHeight: 640, preferredPanelHeight: 640)
                    try self.render(MenuBarRootView(), model: empty.model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: 640),
                                    scheme: scheme, layout: layout, path: directory.appendingPathComponent("empty-\(tab.rawValue)-\(suffix)"))
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderGlobalExitForVisualReview() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore(), systemProxy: SimulatedProxy())
        let model = environment.model
        defer { model.cancelOwnedTasks(); environment.clean() }
        model.trafficStatisticsEnabled = false
        try self.populate(environment)
        model.activeMenuTab = .proxy
        let extra = (1...8).map { ProxyGroup(name: "Group \($0)", type: "Selector", now: "DIRECT", all: ["DIRECT"]) }
        model.proxyGroups += extra
        model.proxyGroups.append(ProxyGroup(name: "GLOBAL", type: "Selector", now: "自动选择",
                                            all: model.proxyGroups.map(\.name) + ["DIRECT"]))
        for language in AppLanguage.allCases {
            model.uiLanguage = language
            for mode in [CoreMode.global, .rule] {
                model.currentMode = mode
                for height: CGFloat in [360, 640] {
                    let scheme: ColorScheme = height == 360 ? .dark : .light
                    let layout = PopoverLayoutModel(maxPanelHeight: height, preferredPanelHeight: height)
                    let name = "\(mode.rawValue)-\(language.rawValue)-\(Int(height)).png"
                    try self.render(MenuBarRootView(), model: model, size: CGSize(width: MenuBarLayoutTokens.panelWidth, height: height),
                                    scheme: scheme, layout: layout, path: directory.appendingPathComponent(name))
                }
            }
        }
    }

    private func populate(_ environment: NativeRuleTestEnvironment) throws {
        let model = environment.model
        model.controller = "127.0.0.1:1" // No test ever discovers or contacts the user's controller.
        model.statusBarDisplayMode = .iconOnly // Hidden previews do not open traffic streams.
        model.apiStatus = .healthy
        model.version = "1.19.31"
        model.tunStack = "system"
        model.isTunEnabled = true
        model.isSystemProxyEnabled = true
        model.systemProxyHelperInstalled = true
        model.systemProxyHelperProcessRunning = true
        model.settingsPort = "0"
        model.settingsSocksPort = "0"
        model.settingsMixedPort = "7890"
        let service = NativeProxyProviderService()
        let source = try service.read(configURL: environment.config, data: Data("""
            mixed-port: 7890
            find-process-mode: off
            proxy-providers:
              Personal: {type: http, url: 'https://example.invalid/personal', interval: 5400}
              Travel: {type: http, url: 'https://example.invalid/travel'}
            proxy-groups:
              - {name: 自动选择, type: url-test, include-all-providers: true}
              - {name: 香港优先, type: select, use: [Personal, Travel]}
              - {name: OpenAI, type: select, use: [Personal]}
              - {name: 全球代理, type: select, include-all-providers: true}
            rule-providers:
              Streaming: {type: file, behavior: domain, path: ./streaming.yaml}
            rules:
              - DOMAIN-SUFFIX,example.com,OpenAI # miholens:custom
              - PROCESS-NAME,Google Chrome,OpenAI # miholens:custom
              - DOMAIN-SUFFIX,github.com,香港优先
              - DOMAIN,api.openai.com,OpenAI
              - RULE-SET,Streaming,全球代理
              - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
              - GEOIP,CN,DIRECT
              - DOMAIN-SUFFIX,apple.com,DIRECT
              - DOMAIN-SUFFIX,google.com,全球代理
              - DOMAIN-KEYWORD,streaming,全球代理
              - NETWORK,udp,自动选择
              - DST-PORT,443,全球代理
              - AND,((DOMAIN-SUFFIX,example.com),(NETWORK,tcp)),OpenAI
              - MATCH,自动选择
            """.utf8))
        let disabled = try service.prepare(.setEnabled(name: "Travel", enabled: false), in: source)
        try disabled.document.data.write(to: environment.config)
        model.refreshNativeRuleDocument()
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        model.rememberAppliedProviderConfig(url: environment.config, data: disabled.document.data)
        let document = try #require(model.nativeRuleDocument)
        let rules: [[String: Any]] = document.entries.map { entry in
            // mihomo returns parsed logical expressions rather than the original YAML payload.
            let payload = entry.syntax?.type == "AND"
                ? "((DomainSuffix,example.com) && (Network,tcp))" : entry.syntax?.payload ?? ""
            return ["index": entry.index, "type": entry.syntax?.type ?? "", "payload": payload,
             "proxy": entry.syntax?.target ?? "", "extra": ["hitCount": (entry.index + 1) * 128,
             "hitAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(-180))]]
        }
        model.ruleItems = try JSONDecoder().decode(RulesSummary.self, from: JSONSerialization.data(withJSONObject: ["rules": rules])).rules
        try #require(model.nativeRulesMatchRuntime)
        #expect(model.displayedRuleItems.first?.statistics?.hitCount == 128)
        let provider = try JSONDecoder().decode(ProviderDetail.self, from: Data("""
            {"name":"Personal","vehicleType":"HTTP","updatedAt":"2026-11-23T15:00:00Z",
             "subscriptionInfo":{"upload":1073741824,"download":8589934592,"total":107374182400,"expire":1798070400},
             "proxies":[{"name":"Hong Kong 01","type":"Shadowsocks"},{"name":"Singapore Premium","type":"Trojan"},{"name":"US West 02","type":"VLESS"}]}
            """.utf8))
        let nodes = ["Hong Kong 01", "Singapore Premium", "US West 02", "DIRECT", "Timeout", "Untested"]
        let groups = [
            ProxyGroup(name: "自动选择", type: "URLTest", now: "Hong Kong 01", all: nodes, interval: 120, lazy: true),
            ProxyGroup(name: "香港优先", type: "Selector", now: "Hong Kong 01", all: nodes),
            ProxyGroup(name: "OpenAI", type: "Selector", now: "Singapore Premium", all: nodes),
            ProxyGroup(name: "全球代理", type: "Selector", now: "US West 02", all: nodes),
        ]
        model.applyProxyGroupsResponse(ProxyGroupsResponse(proxies: Dictionary(uniqueKeysWithValues: groups.map { ($0.name, $0) })),
                                       proxyProviders: ["Personal": provider])
        model.applyMeasuredNodeDelays(["Hong Kong 01": 42, "Singapore Premium": 180, "US West 02": 420, "DIRECT": 1, "Timeout": 0],
                                     testURL: "https://example.invalid/generate_204", measuredAt: Date().addingTimeInterval(-180))
        model.trafficStore.traffic = TrafficSnapshot(up: 524288, down: 24_000_000)
        model.trafficStore.displayUpTotal = 1_073_741_824
        model.trafficStore.displayDownTotal = 8_589_934_592
        model.trafficStore.memory = MemorySnapshot(inuse: 67_108_864)
        model.trafficStore.trafficHistoryUp = (0..<60).map { Int64((sin(Double($0) * 0.35) + 1) * 700_000) }
        model.trafficStore.trafficHistoryDown = (0..<60).map { Int64((sin(Double($0) * 0.2) + 1) * 12_000_000) }
        let hosts = ["api.example.com", "dns.example.com", "github.com", "www.apple.com", "streaming.example.com"]
        var connections: [ConnectionSummary] = []
        for index in hosts.indices {
            let metadata = ConnectionMetadata(network: index == 1 ? "udp" : "tcp", sourceIP: "127.0.0.1",
                destinationIP: "203.0.113.10", host: hosts[index], process: "Google Chrome",
                processPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", sourcePort: "52123",
                destinationPort: "443", dnsMode: "fake-ip", sniffHost: "api.example.com", inboundName: "Mixed")
            let count = Int64(index + 1)
            connections.append(ConnectionSummary(id: "visual-connection-\(index)", upload: 1024 * count,
                download: 1_048_576 * count, start: "2026-11-23T15:58:00Z", rule: "DomainSuffix",
                rulePayload: "example.com", chains: [nodes[index % 3], "OpenAI"], metadata: metadata))
        }
        model.connectionsStore.applySnapshot(connections)
        model.connectionsStore.applySnapshot(Array(connections.dropLast()))
        model.logsStore.errorLogs = [
            AppErrorLogEntry(source: .miholens, level: "info", message: "Configuration loaded. Mode: rule."),
            AppErrorLogEntry(source: .mihomo, level: "info", message: "[TCP] 127.0.0.1:52123 --> api.example.com:443 match DomainSuffix(example.com) using OpenAI[Singapore Premium]"),
            AppErrorLogEntry(source: .mihomo, level: "warning", message: "[UDP] DNS query timed out; retrying with the next upstream."),
            AppErrorLogEntry(source: .miholens, level: "error", message: "Subscription update failed. The previous configuration is still available."),
        ]
    }

    private func componentGallery(language: AppLanguage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            AppSectionHeader(L10n.t("ui.diagnostics.current_selection", language: language))
            HStack(spacing: 12) {
                IconBadge(symbol: "network", tint: .blue)
                Text("MihoLens · 原生面板").font(.app(size: 15, weight: .semibold))
            }.appSectionCard(opaque: true)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 8) {
                ForEach([1, 149, 150, 350, 351, 0], id: \.self) { value in
                    LatencyPillBadge(value: value, text: L10n.t(value == 0 ? "ui.common.timeout" : "ui.common.latency_ms", language: language, value))
                }
            }.appSectionCard(opaque: true)
            HStack { SemanticTag(text: "TCP", tint: .blue); SemanticTag(text: "UDP", tint: .teal); SemanticTag(text: "DOMAIN-SUFFIX", tint: .indigo) }
                .appSectionCard(opaque: true)
            Text("DOMAIN-SUFFIX,example.com,OpenAI").appCodeBlock()
            SheetNote(text: L10n.t("ui.quick_rule.subscription_hint", language: language), tint: .orange, symbol: "exclamationmark.triangle")
                .appSectionCard(opaque: true)
        }.padding(12)
    }

    private func nodeMenu(language: AppLanguage) -> some View {
        let nodes: [(name: String, type: String, path: [String], delay: Int)] = [
            ("HK", "URLTest", ["香港-IEPL-高速-01"], 180),
            ("DIRECT", "Direct", [], 1),
            ("PROXY", "Selector", ["HK", "香港-IEPL-高速-01"], 180),
            ("Timeout", "Trojan", [], 0), ("Untested", "Trojan", [], -1),
            ("Premium international route with a very long node name", "Trojan", [], 420),
        ]
        let byName = Dictionary(uniqueKeysWithValues: nodes.map { ($0.name, $0) })
        return AttachedPopoverSurface(width: 320, maxHeight: 350, embedsScrollView: false) {
            AppSectionHeader("OpenAI", symbol: "point.3.connected.trianglepath.dotted", count: "\(nodes.count)")
            SheetNote(text: L10n.t("ui.diagnostics.popover_note", language: language))
                .padding(.bottom, 8)
            FoldableNodesList(nodes: nodes.map(\.name), folded: [], timedOut: ["Timeout"], language: language,
                              typeForNode: { byName[$0]?.type },
                              delayForNode: { byName[$0].flatMap { $0.delay < 0 ? nil : $0.delay } },
                              embedsScrollView: true) { name in
                let node = byName[name]!
                let delay = node.delay
                let summary = AppViewModel.formattedSelectionSummary(chain: [node.name] + node.path)
                let samples = delay < 0 ? [] : [delay]
                let text = L10n.t(delay < 0 ? "ui.common.na" : delay == 0 ? "ui.common.timeout" : "ui.common.latency_ms",
                                  language: language, delay)
                ProxyGroupPopoverNodeItem(title: node.name, typeText: node.type,
                                          resolvedSelectionText: summary?.inlineText, selectionChainHelpText: summary?.fullChainText,
                                          dialerProxy: node.name == "HK" ? "Hong Kong International Relay" : nil,
                                          delayText: text, delaySamples: samples,
                                          latestSample: delay < 0 ? nil : ProxyLatencySample(delay: delay, time: Date().addingTimeInterval(-180)),
                                          language: language, isTesting: node.name == "HK", selected: node.name == "PROXY",
                                          testLatencyLabel: L10n.t("ui.action.test_latency", language: language),
                                          onTestLatency: {}, action: {})
            }
        }
    }

    private func render<Content: View>(_ content: Content, model: AppViewModel, size: CGSize, scheme: ColorScheme,
                                      layout: PopoverLayoutModel? = nil, scrollOffset: CGFloat = 0, path: URL) throws {
        let layoutModel = layout ?? PopoverLayoutModel(maxPanelHeight: size.height, preferredPanelHeight: size.height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        defer { window.contentView = nil; window.close() }
        let view = content.environmentObject(model).environmentObject(model.proxyStore).environmentObject(model.trafficStore)
            .environmentObject(model.connectionsStore).environmentObject(model.logsStore).environmentObject(model.remoteMachineStore)
            .environmentObject(layoutModel).environment(\.proxyGroupIconCache, model.proxyGroupIconCache)
            .environment(\.colorScheme, scheme)
            .defaultAppStorage(model.defaults)
            .frame(width: size.width, height: layout?.resolvedPanelHeight ?? size.height, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.18))
        if let layout {
            window.setContentSize(CGSize(width: size.width, height: layout.resolvedPanelHeight))
            host.frame = NSRect(x: 0, y: 0, width: size.width, height: layout.resolvedPanelHeight)
        }
        host.layoutSubtreeIfNeeded()
        if scrollOffset > 0, let scroll = self.scrollViews(in: host).filter({ ($0.documentView?.frame.height ?? 0) > $0.contentSize.height }).first {
            let limit = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentSize.height)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: min(scrollOffset, limit)))
            scroll.reflectScrolledClipView(scroll.contentView)
            RunLoop.main.run(until: Date().addingTimeInterval(0.10))
        }
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds.width == size.width && host.bounds.height > 0)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: path)
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { self.scrollViews(in: $0) }
    }
}
