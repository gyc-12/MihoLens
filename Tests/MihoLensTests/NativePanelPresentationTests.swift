import AppKit
import Foundation
import SwiftUI
import Testing

@testable import MihoLens

struct NativePanelPresentationTests {
    private func ports(mixed: String = "7890", http: String = "0", socks: String = "0",
                       redir: String = "0", tproxy: String = "0") -> ProxyPortsPresentation {
        ProxyPortsPresentation(fields: [.init(key: "mixed-port", value: mixed), .init(key: "port", value: http),
                                       .init(key: "socks-port", value: socks), .init(key: "redir-port", value: redir),
                                       .init(key: "tproxy-port", value: tproxy)])
    }

    @Test func mixedListenerSharesOnlyHTTPAndSOCKS() {
        let presentation = self.ports()
        #expect(presentation.visiblePorts(expanded: false, focused: nil) == [.mixed])
        #expect(presentation.visiblePorts(expanded: true, focused: nil) == [.mixed, .http, .socks, .redir, .tproxy])
        for kind in [ProxyPortKind.http, .socks] {
            #expect(presentation.placeholder(for: kind, language: .zhHans) == "共用 7890")
            #expect(presentation.placeholder(for: kind, language: .en) == "Uses 7890")
        }
        for kind in [ProxyPortKind.mixed, .redir, .tproxy] {
            #expect(presentation.placeholder(for: kind, language: .zhHans) == "未启用")
            #expect(presentation.placeholder(for: kind, language: .en) == "Off")
        }
        #expect(presentation.disclosureSummary(focused: nil, language: .zhHans) == "HTTP / SOCKS 共用 7890")
        #expect(presentation.disclosureSummary(focused: nil, language: .en) == "HTTP & SOCKS use 7890")
    }

    @Test func independentListenersStayVisibleAndSummariesExcludeThem() {
        let http = self.ports(http: " 7891 ")
        #expect(http.visiblePorts(expanded: false, focused: nil) == [.mixed, .http])
        #expect(http.disclosureSummary(focused: nil, language: .zhHans) == "SOCKS 共用 7890")
        let socks = self.ports(socks: "65535", redir: "1")
        #expect(socks.visiblePorts(expanded: false, focused: nil) == [.mixed, .socks, .redir])
        #expect(socks.disclosureSummary(focused: nil, language: .en) == "HTTP uses 7890")
        let both = self.ports(http: "80", socks: "1080")
        #expect(both.disclosureSummary(focused: nil, language: .zhHans) == "2 个未启用")
        let all = self.ports(http: "80", socks: "1080", redir: "1", tproxy: "65535")
        #expect(all.visiblePorts(expanded: false, focused: nil) == [.mixed, .http, .socks, .redir, .tproxy])
        #expect(all.disclosureSummary(focused: nil, language: .en) == nil)
    }

    @Test func disabledAndInvalidMixedPortsNeverSuggestSharing() {
        for mixed in ["0", "", "  ", "-1", "65536", "draft"] {
            let presentation = self.ports(mixed: mixed)
            #expect(presentation.mixedPort == nil)
            #expect(presentation.placeholder(for: .http, language: .zhHans) == "未启用")
            #expect(presentation.placeholder(for: .socks, language: .en) == "Off")
            #expect(presentation.disclosureSummary(focused: nil, language: .en) == "4 off")
        }
    }

    @Test func clearingFocusedPortKeepsItsRowAndDoesNotReorderExpandedFields() {
        let cleared = self.ports(http: ProxyPortsPresentation.storedText(""))
        #expect(cleared.visiblePorts(expanded: false, focused: .http) == [.mixed, .http])
        #expect(cleared.disclosureSummary(focused: .http, language: .en) == "SOCKS uses 7890")
        #expect(cleared.visiblePorts(expanded: false, focused: nil) == [.mixed])
        let draft = self.ports(http: "invalid", tproxy: "65536")
        #expect(draft.visiblePorts(expanded: false, focused: nil) == [.mixed, .http, .tproxy])
        #expect(cleared.visiblePorts(expanded: true, focused: .http) == draft.visiblePorts(expanded: true, focused: nil))
    }

    @MainActor
    @Test func portEditorRoundTripsNativeZeroWithoutWeakeningPatchValidation() throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        for blank in ["", " \t\n"] {
            model.settingsPort = ProxyPortsPresentation.storedText(blank)
            #expect(model.settingsPort == "0")
            #expect(ProxyPortsPresentation.displayText(model.settingsPort) == "")
            let patch = try #require(model.validatedPortPatchBody(fields: model.proxyPortFields,
                errorMessageKey: "app.settings.error.port_range", skipEmptyValues: false))
            guard case .int(0) = patch["port"] else {
                Issue.record("Clearing the HTTP field must emit an integer zero")
                return
            }
        }
        #expect(ProxyPortsPresentation.displayText(" 0\n") == "")
        for draft in [" 007 ", "1x", "65536"] {
            #expect(ProxyPortsPresentation.displayText(draft) == draft)
            #expect(ProxyPortsPresentation.storedText(draft) == draft)
        }
        model.settingsPort = ProxyPortsPresentation.storedText("65536")
        #expect(model.validatedPortPatchBody(fields: model.proxyPortFields,
            errorMessageKey: "app.settings.error.port_range", skipEmptyValues: false) == nil)
    }

    @Test func trafficInterpolationNeverInventsPeaksOrNegativeTraffic() {
        let fixtures: [[Int64]] = [
            [0, 0, 0, 0], [0, 1_000_000, 0, 1, 0], [1, 2, 3, 4], [4, 3, 2, 1],
            [0, Int64.max, 0, Int64.max, 0], [-10, 0, 500, 500, -1],
        ]
        for values in fixtures {
            let geometry = TrafficSparklineGeometry(upValues: values, downValues: values, size: CGSize(width: 320, height: 58))
            for points in [geometry.up, geometry.down] {
                for segment in TrafficSparklineGeometry.segments(points) {
                    let minimum = min(segment.start.y, segment.end.y) - 0.00001
                    let maximum = max(segment.start.y, segment.end.y) + 0.00001
                    for index in 0...100 {
                        let t = CGFloat(index) / 100
                        let u = 1 - t
                        let y = u * u * u * segment.start.y + 3 * u * u * t * segment.control1.y
                            + 3 * u * t * t * segment.control2.y + t * t * t * segment.end.y
                        #expect(y.isFinite && y >= minimum && y <= maximum)
                        #expect(y >= 2 - 0.00001 && y <= 56 + 0.00001)
                    }
                    #expect(segment.control1.x > segment.start.x && segment.control2.x < segment.end.x)
                }
            }
        }
    }

    @Test func trafficHistoryUsesOnlyRecentSamplesAndStaysAlignedToNow() {
        let recent = [Int64](repeating: 100, count: 60)
        let geometry = TrafficSparklineGeometry(upValues: [Int64.max] + recent, downValues: [], size: CGSize(width: 320, height: 58))
        #expect(geometry.up.count == 60)
        #expect(geometry.up.first?.x == 0 && geometry.up.last?.x == 320)
        #expect(geometry.up.allSatisfy { abs($0.y - 2) < 0.00001 })
        let partial = TrafficSparklineGeometry(upValues: [0, 10], downValues: [5], size: CGSize(width: 320, height: 58))
        #expect(partial.up.first?.x ?? 0 > 300)
        #expect(partial.up.last?.x == partial.down.last?.x)
    }

    @Test func trafficHandlesEmptySingleAndInvalidSizes() {
        let empty = TrafficSparklineGeometry(upValues: [], downValues: [], size: CGSize(width: 320, height: 58))
        #expect(empty.up.isEmpty && empty.down.isEmpty)
        let single = TrafficSparklineGeometry(upValues: [0], downValues: [0], size: CGSize(width: 320, height: 58))
        #expect(single.up == [CGPoint(x: 320, y: 29)])
        #expect(single.down == single.up)
        #expect(TrafficSparklineGeometry.segments(single.up).isEmpty)
        for size in [CGSize.zero, CGSize(width: -1, height: 58), CGSize(width: 320, height: 3)] {
            let invalid = TrafficSparklineGeometry(upValues: [1, 2], downValues: [1, 2], size: size)
            #expect(invalid.up.isEmpty && invalid.down.isEmpty)
        }
    }

    @Test func latencyKeepsFailureUnknownAndThresholdsDistinct() {
        #expect(LatencyTier(nil) == .unknown)
        #expect(LatencyTier(0) == .failed && LatencyTier(-1) == .failed)
        #expect(LatencyTier(1) == .fast && LatencyTier(149) == .fast)
        #expect(LatencyTier(150) == .moderate && LatencyTier(350) == .moderate)
        #expect(LatencyTier(351) == .slow)
    }

    @Test func localizationKeysAndFormattingArgumentsMatch() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appendingPathComponent("Sources/MihoLens/Resources/Localization")
        var tables: [[String: String]] = []
        let keys = try NSRegularExpression(pattern: #"(?m)^"([^"]+)"\s*="#)
        let arguments = try NSRegularExpression(pattern: #"(?<!%)%(?:\d+\$)?[-+0-9.]*(?:ll|l|z)?[@diuoxXfFeEgGcCsS]"#)
        for language in AppLanguage.allCases {
            let data = try Data(contentsOf: directory.appendingPathComponent("\(language.rawValue).lproj/Localizable.strings"))
            let table = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            let source = String(decoding: data, as: UTF8.self)
            #expect(keys.numberOfMatches(in: source, range: NSRange(source.startIndex..., in: source)) == table.count)
            tables.append(table)
        }
        #expect(Set(tables[0].keys) == Set(tables[1].keys))
        for key in tables[0].keys {
            let signatures = tables.map { table in
                let value = table[key] ?? ""
                return arguments.matches(in: value, range: NSRange(value.startIndex..., in: value))
                    .map { (value as NSString).substring(with: $0.range) }.sorted()
            }
            #expect(signatures[0] == signatures[1], "Formatting arguments differ for \(key)")
        }
    }

    @Test func literalLocalizationKeysExistInBothLanguages() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/MihoLens")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let literal = try NSRegularExpression(pattern: #""((?:ui|app|log|fmt)\.[\w.-]*\w)""#)
        var references: [String: String] = [:]
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8) as NSString
            for match in literal.matches(in: source as String, range: NSRange(location: 0, length: source.length)) {
                let key = source.substring(with: match.range(at: 1))
                if key != "app.badge" { references[key] = file.lastPathComponent } // SF Symbol
            }
        }
        #expect(references["ui.ip_quality.title"] != nil)
        for language in AppLanguage.allCases {
            let url = root.appendingPathComponent("Resources/Localization/\(language.rawValue).lproj/Localizable.strings")
            let data = try Data(contentsOf: url)
            let table = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            for (key, file) in references where table[key] == nil {
                Issue.record("\(file): missing \(language.rawValue) translation for \(key)")
            }
        }
    }

    @MainActor
    @Test func settingsScopesIdentifyTheTargetAndFitThePanel() throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.model.cancelPolling(); environment.clean() }
        let model = environment.model
        model.controller = "127.0.0.1:1"
        #expect(SettingsScope.core.hintKey(isRemote: false) != SettingsScope.core.hintKey(isRemote: true))
        #expect(SettingsScope.app.hintKey(isRemote: false) == SettingsScope.app.hintKey(isRemote: true))
        for language in AppLanguage.allCases {
            model.uiLanguage = language
            for scope in SettingsScope.allCases {
                let header = SettingsScopeHeader(scope: .constant(scope)).environmentObject(model)
                let host = NSHostingView(rootView: header.frame(width: MenuBarLayoutTokens.contentWidth))
                #expect(host.fittingSize.height > 28)
                #expect(host.fittingSize.height <= 88)
            }
        }
    }

    @MainActor
    @Test func maintenanceRowsExposeAllNativeSettingsActions() {
        let kinds = MaintenanceRowKind.allCases
        #expect(kinds.map(\.titleKey) == [
            "ui.action.flush_fakeip_cache",
            "ui.action.flush_dns_cache",
            "ui.action.update_geo_database",
            "ui.action.open_core_directory",
        ])
        #expect(kinds.map(\.symbol) == [
            "externaldrive.badge.minus",
            "network.badge.shield.half.filled",
            "arrow.down.circle",
            "folder",
        ])
        #expect(kinds.map(\.showsDivider) == [true, true, true, false])

        for state in [GeoUpdateState.idle, .updating, .succeeded, .failed(message: "offline")] {
            let presentation = SystemTabViewModel.geoUpdateActionState(for: state)
            #expect(!L10n.t(presentation.titleKey, language: .zhHans).isEmpty)
            #expect(!L10n.t(presentation.titleKey, language: .en).isEmpty)
        }
        #expect(SystemTabViewModel.geoUpdateActionState(for: .idle).titleKey == "ui.action.check_geo_update")
        #expect(SystemTabViewModel.geoUpdateActionState(for: .updating).titleKey == "ui.action.geo_updating")
        #expect(SystemTabViewModel.geoUpdateActionState(for: .succeeded).titleKey == "ui.action.geo_updated")
        #expect(SystemTabViewModel.geoUpdateActionState(for: .failed(message: "offline")).titleKey ==
            "ui.action.geo_update_failed")
    }

    @Test func configManagementRowsExposeCompactNativeActions() {
        let kinds = ConfigManagementRowKind.allCases
        #expect(kinds.map(\.titleKey) == [
            "ui.quick.import_local_config",
            "ui.quick.configs.import_link",
            "ui.quick.reload_config_list",
            "ui.quick.update_remote_configs",
        ])
        #expect(kinds.map(\.symbol) == [
            "square.and.arrow.down",
            "link.badge.plus",
            "arrow.clockwise",
            "arrow.triangle.2.circlepath",
        ])
        #expect(kinds.map(\.trailingSymbol) == [
            "chevron.right",
            "chevron.right",
            "arrow.clockwise",
            "arrow.triangle.2.circlepath",
        ])
        #expect(kinds.map(\.showsDivider) == [true, true, true, false])
        #expect(L10n.t("ui.action.clean", language: .zhHans) == "清理")
        #expect(L10n.t("ui.action.clean", language: .en) == "Flush")
        #expect(L10n.t("ui.common.finder", language: .zhHans) == "访达")
        #expect(L10n.t("ui.common.finder", language: .en) == "Finder")
    }

    @MainActor
    @Test func nativeActionRowsStayCompactAtPanelWidth() {
        let maintenanceRow = MaintenanceActionRow(
            title: "Flush DNS Cache",
            symbol: "network.badge.shield.half.filled",
            tint: .teal,
            isEnabled: true,
            showsDivider: true)
        {} trailing: {
            MaintenancePillLabel(text: "Flush", tint: .secondary, usesNeutralFill: true)
        }
        let configRow = ConfigManagementActionRow(
            title: "Import Local Config",
            symbol: "square.and.arrow.down",
            tint: .blue,
            trailingSymbol: "chevron.right",
            showsDivider: true)
        {}

        func height(of row: some View) -> CGFloat {
            let host = NSHostingView(rootView: row.frame(width: MenuBarLayoutTokens.contentWidth - 20))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }

        let maintenanceHeight = height(of: maintenanceRow)
        let configHeight = height(of: configRow)
        #expect(maintenanceHeight >= 31 && maintenanceHeight <= 36)
        #expect(configHeight >= 30 && configHeight <= 32.5)
    }

    @MainActor
    @Test func attachedMenuFitsRequestedOuterBoundsIncludingPadding() {
        let host = NSHostingView(rootView: AttachedPopoverSurface(width: 320, maxHeight: 180) {
            VStack {
                ForEach(0..<12) { index in
                    Text("A long proxy node name \(index)").frame(height: 40)
                }
            }
        })
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        #expect(abs(host.fittingSize.width - 320) < 0.5)
        #expect(host.fittingSize.height <= 180 && host.fittingSize.height > 0)
    }

    @Test func selectionSummaryFormatsOnlyResolvedChains() {
        #expect(AppViewModel.formattedSelectionSummary(chain: []) == nil)
        #expect(AppViewModel.formattedSelectionSummary(chain: ["DIRECT"]) == nil)
        #expect(AppViewModel.formattedSelectionSummary(chain: ["HK", "香港-IEPL-01"]) ==
            ProxySelectionSummary(inlineText: "香港-IEPL-01", fullChainText: "HK → 香港-IEPL-01"))
        #expect(AppViewModel.formattedSelectionSummary(chain: ["PROXY", "HK", "香港-IEPL-01"]) ==
            ProxySelectionSummary(inlineText: "HK › 香港-IEPL-01", fullChainText: "PROXY → HK → 香港-IEPL-01"))
    }

    @MainActor
    @Test func runtimeNodeMenuResolvesGroupTypesAndStopsAtCycles() throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        let nodes = [ProxyGroup(name: "PROXY", type: "Selector", now: "HK", all: ["HK"]),
                     ProxyGroup(name: "HK", type: "URLTest", now: "DIRECT", all: ["DIRECT", "PROXY"]),
                     ProxyGroup(name: "DIRECT", type: "Direct", all: []),
                     ProxyGroup(name: "Empty", type: "Selector", now: "DIRECT", all: []),
                     ProxyGroup(name: "Undecided", type: "Selector", all: ["DIRECT"])]
        var response = Dictionary(uniqueKeysWithValues: nodes.map { ($0.name, $0) })
        model.applyProxyGroupsResponse(ProxyGroupsResponse(proxies: response), proxyProviders: [:])
        #expect(model.proxyNodeTypes["HK"] == "URLTest" && model.proxyNodeTypes["PROXY"] == "Selector")
        #expect(model.resolvedProxySelectionSummary(for: "PROXY")?.inlineText == "HK › DIRECT")
        for name in ["DIRECT", "Empty", "Undecided"] {
            #expect(model.resolvedProxySelectionSummary(for: name) == nil)
        }
        response["HK"] = ProxyGroup(name: "HK", type: "URLTest", now: "PROXY", all: ["DIRECT", "PROXY"])
        model.applyProxyGroupsResponse(ProxyGroupsResponse(proxies: response), proxyProviders: [:])
        #expect(model.resolvedProxySelectionSummary(for: "PROXY")?.fullChainText == "PROXY → HK")
    }

    @MainActor
    @Test func headerMenuKeepsLowFrequencyActionsAndGuards() throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.model.cancelPolling(); environment.clean() }
        let model = environment.model
        model.uiLanguage = .en
        func item(_ title: String, switching: Bool = false) throws -> NSMenuItem {
            let menu = CompactMenu(items: CompactMenuItem.panelActions(model: model, isSwitchingMachine: switching))
            return try #require(menu.menu.items.first { $0.title == title })
        }
        #expect(try item("Restart Core").isEnabled == model.isRuntimeRunning)
        #expect(try item("Quit MihoLens").isEnabled)
        #expect(try item("Open WebUI").isEnabled)
        #expect(try !item("Open WebUI", switching: true).isEnabled)

        let machine = RemoteMachine(name: "HomeNAS", host: "127.0.0.2")
        model.remoteMachineStore.addMachine(machine)
        model.remoteMachineStore.selectTarget(.remote(machine))
        try #require(model.isRemoteTarget)
        #expect(try !item("Restart Core").isEnabled)
        #expect(try item("Quit MihoLens").isEnabled)
    }

    @MainActor
    @Test func listMenusShowAndToggleViewOptions() throws {
        let environment = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore())
        defer { environment.model.cancelPolling(); environment.clean() }
        let model = environment.model
        model.uiLanguage = .en
        var values = ["sort": false, "history": true, "hide": true, "group": false, "hits": true]
        func binding(_ key: String) -> Binding<Bool> {
            Binding(get: { values[key]! }, set: { values[key] = $0 })
        }
        func perform(_ title: String, in items: [CompactMenuItem], expecting state: NSControl.StateValue) throws {
            let menu = CompactMenu(items: items)
            let index = try #require(menu.menu.items.firstIndex { $0.title == title })
            #expect(menu.menu.items[index].state == state)
            menu.performAction(at: index)
        }
        func groupItems() -> [CompactMenuItem] {
            CompactMenuItem.proxyGroupActions(model: model, sortByLatency: binding("sort"),
                                              showHistory: binding("history"), hideHidden: binding("hide"))
        }
        try perform("Sort Nodes by Latency", in: groupItems(), expecting: .off)
        try perform("Show Last 4 Latencies", in: groupItems(), expecting: .on)
        try perform("Show hidden proxy groups", in: groupItems(), expecting: .off)
        #expect(values["sort"] == true && values["history"] == false && values["hide"] == false)
        try perform("Check IP Quality…", in: groupItems(), expecting: .off)
        #expect(model.networkCheckContext != nil)

        var refreshed = 0
        func ruleItems() -> [CompactMenuItem] {
            CompactMenuItem.ruleActions(model: model, groupByPolicy: binding("group"), sortByHits: binding("hits")) { refreshed += 1 }
        }
        try perform("Group by policy", in: ruleItems(), expecting: .off)
        try perform("Sort by Hits", in: ruleItems(), expecting: .on)
        try perform("Refresh Rules", in: ruleItems(), expecting: .off)
        #expect(values["group"] == true && values["hits"] == false && refreshed == 1)
    }

    @Test func nodeNameTipFitsPanelEdges() {
        let panel = CGSize(width: 232, height: 380)
        let tip = CGSize(width: 227, height: 54)
        let top = NodeNameTipLayout(row: CGRect(x: 0, y: 50, width: 232, height: 40))
        let bottom = NodeNameTipLayout(row: CGRect(x: 0, y: 340, width: 232, height: 40))
        #expect(top.origin(for: tip, in: panel) == CGPoint(x: 5, y: 92))
        #expect(bottom.origin(for: tip, in: panel) == CGPoint(x: 5, y: 284))
    }

    @MainActor
    @Test(arguments: [CGFloat(248), CGFloat(320)])
    func nodeMenuRowsFitSurfaceAtSingleAndDoubleLineHeights(width: CGFloat) throws {
        let longSelection = String(repeating: "香港-IEPL-高速-01 › ", count: 8) + "DIRECT"
        let longName = "pq-🇸🇬AWS 新加坡 02｜移动联通推荐"
        var frames: [String: CGRect] = [:]
        let surface = AttachedPopoverSurface(width: width, maxHeight: 260) {
            ForEach(["DIRECT", longName, "PROXY"], id: \.self) { name in
                let nested = name == "PROXY"
                ProxyGroupPopoverNodeItem(title: name, typeText: nested ? "Selector" : "Hysteria2",
                                          resolvedSelectionText: nested ? longSelection : nil, delayText: "42 ms",
                                          delaySamples: [42], latestSample: nil, language: .en, isTesting: nested,
                                          selected: nested, testLatencyLabel: "Test Latency", onTestLatency: {}, action: {})
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("menu")) } action: { frames[name] = $0 }
            }
        }.coordinateSpace(name: "menu")
        let host = NSHostingView(rootView: surface)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        #expect(abs(host.fittingSize.width - width) < 0.5)
        for name in ["DIRECT", longName, "PROXY"] {
            let frame = try #require(frames[name])
            #expect(abs(frame.height - (name == "PROXY" ? 46 : 40)) < 0.5)
            #expect(abs(frame.minX - 8) < 0.5 && abs(frame.maxX - (width - 8)) < 0.5)
        }
        var item = ProxyGroupPopoverNodeItem(title: longName, typeText: "Vless", delayText: "42 ms",
                                              delaySamples: [], latestSample: nil, language: .en, isTesting: false,
                                              selected: false, testLatencyLabel: "Test", onTestLatency: {}, action: nil)
        #expect(item.fullNameTip == longName)
        item.resolvedSelectionText = "DIRECT"
        #expect(item.fullNameTip == longName + " → DIRECT\nVless · 42 ms")
        item.selectionChainHelpText = "Parent → " + longName + " → DIRECT"
        #expect(item.fullNameTip == "Parent → " + longName + " → DIRECT\nVless · 42 ms")
    }

    @MainActor
    @Test func expandedPanelFitsShortScreensAndScreenEdges() {
        let context = PanelAnchorContext(visibleFrame: CGRect(x: 0, y: 0, width: 1024, height: 320),
                                         anchorFrameOnScreen: CGRect(x: 1000, y: 320, width: 24, height: 24), hostWindowFrame: nil)
        let maximum = context.maximumHeightBelowMenuBar(screenPadding: 6, verticalSpacing: 3)
        let layout = PopoverLayoutModel(maxPanelHeight: maximum, preferredPanelHeight: 900)
        let placement = context.menuBarDropdownPlacement(panelSize: CGSize(width: MenuBarLayoutTokens.panelWidth, height: layout.resolvedPanelHeight),
            options: MenuBarDropdownPlacementOptions(horizontalPadding: 6, verticalSpacing: 3, screenPadding: 6,
                                                     lockedOriginX: nil, preserveHorizontalPosition: false))
        #expect(context.visibleFrame.contains(placement.frame))
        #expect(placement.frame.width == 376 && layout.resolvedPanelHeight <= maximum)
        layout.updateMaximumPanelHeight(240)
        #expect(layout.resolvedPanelHeight == 240)
    }

    @MainActor
    @Test func `compact quick toggle keeps single and double row cards equally short`() {
        let singleRow = QuickToggleTile(
            title: "System Proxy",
            state: "Off",
            tint: .blue,
            isOn: .constant(false),
            disabled: false)
        {
            IconBadge(symbol: "network", tint: .blue)
        } accessory: {
            EmptyView()
        }

        let doubleRow = QuickToggleTile(
            title: "TUN Mode",
            state: "On",
            tint: .teal,
            isOn: .constant(true),
            disabled: false)
        {
            IconBadge(symbol: "shield.lefthalf.filled", tint: .teal)
        } accessory: {
            Menu {
                Button("system") {}
                Button("gvisor") {}
            } label: {
                Text("system").font(.appMono(size: MenuBarLayoutTokens.FontSize.caption))
                    + Text(" ⌄").font(.app(size: 9))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .controlSize(.mini)
            .fixedSize()
        }

        func height(of card: some View) -> CGFloat {
            let host = NSHostingView(rootView: card.frame(width: 172))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }

        let singleHeight = height(of: singleRow)
        let doubleHeight = height(of: doubleRow)
        #expect(singleHeight > 0 && singleHeight <= 48)
        #expect(doubleHeight > 0 && doubleHeight <= 48)
        #expect(abs(singleHeight - doubleHeight) < 0.5)
    }

    @MainActor
    @Test func `compact menu builds items toggles submenus and dispatches actions`() throws {
        var invokedActions: [String] = []
        var toggleValues: [String: Bool] = [:]
        let menu = CompactMenu(items: [
            .action("Open") { invokedActions.append("open") },
            .action("Delete", role: .destructive) { invokedActions.append("delete") },
            .separator,
            .toggle("Alpha", isOn: true) { toggleValues["alpha"] = $0 },
            .toggle("Beta", isOn: false) { toggleValues["beta"] = $0 },
            .action("Disabled", isDisabled: true) { invokedActions.append("disabled") },
            .submenu("Edit", items: [
                .action("Group A") { invokedActions.append("group-a") },
                .action("Group B", isDisabled: true) { invokedActions.append("group-b") },
            ]),
        ])

        let items = menu.menu.items
        #expect(items.count == 7)
        #expect(items[0].title == "Open" && items[0].isEnabled)
        #expect(items[1].title == "Delete" && items[1].isEnabled)
        #expect(items[2].isSeparatorItem)
        #expect(items[3].title == "Alpha" && items[3].state == .on && items[3].isEnabled)
        #expect(items[4].title == "Beta" && items[4].state == .off && items[4].isEnabled)
        #expect(items[5].title == "Disabled" && !items[5].isEnabled)
        #expect(items[6].title == "Edit" && items[6].isEnabled)

        let submenu = try #require(items[6].submenu)
        #expect(submenu.autoenablesItems == false)
        #expect(submenu.items.map(\.title) == ["Group A", "Group B"])
        #expect(submenu.items[0].isEnabled && !submenu.items[1].isEnabled)

        menu.performAction(at: 0)
        menu.performAction(at: 1)
        menu.performAction(at: 3)
        menu.performAction(at: 4)
        menu.performAction(at: 5)
        CompactMenu.performAction(for: submenu.items[0])
        CompactMenu.performAction(for: submenu.items[1])

        #expect(invokedActions == ["open", "delete", "group-a"])
        #expect(toggleValues == ["alpha": false, "beta": true])
    }

    @MainActor
    @Test func contextMenuBuildsReadOnlyItemsAndSeparatesOnlyNonemptyGroups() throws {
        let menu = CompactMenu(items: [
            .separator, .info("Hit count: 7"), .separator, .separator,
            .submenu("Actions", items: [
                .separator, .action("Copy", symbol: "doc.on.doc", toolTip: "Copy host") {}, .separator,
            ]), .separator, .separator,
        ])
        let items = menu.menu.items
        try #require(items.count == 3)
        #expect(items[0].title == "Hit count: 7" && !items[0].isEnabled && items[0].action == nil)
        #expect(items[1].isSeparatorItem)
        let submenu = try #require(items[2].submenu)
        #expect(submenu.items.map(\.title) == ["Copy"])
        let copy = try #require(submenu.items.first)
        #expect(copy.image != nil && copy.toolTip == "Copy host")
        #expect(CompactMenu(items: [.separator, .separator]).menu.numberOfItems == 0)
    }

    @MainActor
    @Test func quickRuleContextMenuSnapshotsLocalTargetsAndDispatchesTheSelectedOne() throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        let targets = [QuickRuleTarget(type: .domain, value: "example.org"),
                       QuickRuleTarget(type: .ipv4, value: "192.0.2.1/32")]
        func snapshot() -> CompactMenu {
            CompactMenu(items: QuickRuleContextMenu.menuItems(targets: targets, appViewModel: model))
        }

        let enabled = snapshot()
        model.isReadingBrowser = true
        let disabled = snapshot()
        model.isReadingBrowser = false
        try withExtendedLifetime((enabled, disabled)) {
            #expect(enabled.menu.items.map(\.title) == [model.tr("ui.quick_rule.add")])
            let choices = try #require(enabled.menu.items.first?.submenu?.items)
            let titles = ["example.org · DOMAIN", "192.0.2.1/32 · IP-CIDR"]
            #expect(choices.map(\.title) == titles && choices.allSatisfy(\.isEnabled))
            let unavailable = try #require(disabled.menu.items.first?.submenu?.items)
            #expect(unavailable.map(\.title) == titles && unavailable.allSatisfy { !$0.isEnabled })
            for item in unavailable { CompactMenu.performAction(for: item) }
            #expect(model.quickRuleEditorContext == nil)
            for (choice, target) in zip(choices, targets) {
                CompactMenu.performAction(for: choice)
                #expect(model.quickRuleEditorContext?.target == target)
            }
        }
    }

    @MainActor
    @Test func quickRuleContextMenuOmitsEmptyTargetsAndShowsRemoteRestriction() throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        #expect(QuickRuleContextMenu.menuItems(targets: [], appViewModel: model).isEmpty)
        let machine = RemoteMachine(name: "test", host: "127.0.0.1", port: 1)
        model.remoteMachineStore.addMachine(machine)
        model.remoteMachineStore.selectTarget(.remote(machine))
        #expect(QuickRuleContextMenu.menuItems(targets: [], appViewModel: model).isEmpty)
        let menu = CompactMenu(items: QuickRuleContextMenu.menuItems(
            targets: [.init(type: .domain, value: "example.org")], appViewModel: model))
        #expect(menu.menu.items.map(\.title) == [model.tr("ui.quick_rule.add")])
        let children = try #require(menu.menu.items.first?.submenu?.items)
        #expect(children.map(\.title) == [model.tr("ui.quick_rule.local_only")])
        let notice = try #require(children.first)
        #expect(!notice.isEnabled && notice.action == nil)
        CompactMenu.performAction(for: notice)
        #expect(model.quickRuleEditorContext == nil)
    }

    @MainActor
    @Test func contextMenuOverlayOnlyHitsContextMouseDownEvents() {
        #expect(NativeContextMenuView.isContextClick(.rightMouseDown, modifiers: []))
        #expect(NativeContextMenuView.isContextClick(.leftMouseDown, modifiers: [.control, .shift]))
        #expect(!NativeContextMenuView.isContextClick(.leftMouseDown, modifiers: []))
        #expect(!NativeContextMenuView.isContextClick(.leftMouseDown, modifiers: .command))
        let passthrough: [NSEvent.EventType] = [.mouseEntered, .mouseMoved, .mouseExited, .scrollWheel,
                                                .leftMouseDragged, .leftMouseUp, .rightMouseUp, .otherMouseDown]
        for type in passthrough {
            #expect(!NativeContextMenuView.isContextClick(type, modifiers: []))
            #expect(!NativeContextMenuView.isContextClick(type, modifiers: .control))
        }
    }

    @MainActor
    @Test func hostedRowPassesClicksToItsControlAndReadsLatestProviderOnlyOnContextClick() throws {
        final class RowWindow: NSWindow {
            var testEvent: NSEvent?
            override var currentEvent: NSEvent? { self.testEvent }
        }
        struct RowControl: NSViewRepresentable {
            let button: NSButton
            func makeNSView(context: Context) -> NSButton { self.button }
            func updateNSView(_ view: NSButton, context: Context) {}
        }

        let button = NSButton(title: "Edit", target: nil, action: nil)
        var requests: [Int] = []
        func row(_ version: Int) -> some View {
            RowControl(button: button).nativeContextMenu { requests.append(version); return [] }
        }
        let host = NSHostingView(rootView: row(1))
        let window = RowWindow(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 30),
            styleMask: .borderless,
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func hit(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags = []) throws -> (NSEvent, NSView) {
            let point = NSPoint(x: host.bounds.midX, y: host.bounds.midY)
            window.testEvent = NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1)
            return (try #require(window.testEvent), try #require(host.hitTest(point)))
        }

        #expect(try hit(.leftMouseDown).1 === button)
        #expect(requests.isEmpty)
        let (rightClick, originalOverlay) = try hit(.rightMouseDown)
        try #require(originalOverlay is NativeContextMenuView)
        originalOverlay.rightMouseDown(with: rightClick)
        #expect(requests == [1])
        host.rootView = row(2)
        host.layoutSubtreeIfNeeded()
        let (controlClick, updatedOverlay) = try hit(.leftMouseDown, modifiers: .control)
        try #require(updatedOverlay is NativeContextMenuView)
        #expect(requests == [1])
        updatedOverlay.mouseDown(with: controlClick)
        #expect(requests == [1, 2])
    }

    @MainActor
    @Test func `destructive menu role only tints enabled items`() {
        let menu = CompactMenu(items: [
            .action("Delete", role: .destructive) {},
            .action("Delete Disabled", role: .destructive, isDisabled: true) {},
        ])

        let enabledItem = menu.menu.items[0]
        let disabledItem = menu.menu.items[1]
        #expect(enabledItem.attributedTitle?.attribute(
            .foregroundColor,
            at: 0,
            effectiveRange: nil) as? NSColor == .systemRed)
        #expect(!disabledItem.isEnabled)
        #expect(disabledItem.attributedTitle == nil)
    }

    @MainActor
    @Test func `popup origin honors flipped and non-flipped anchors`() {
        let bounds = NSRect(x: 12, y: 20, width: 24, height: 24)

        #expect(CompactMenu.popupOrigin(for: bounds, isFlipped: true) == NSPoint(x: 12, y: 48))
        #expect(CompactMenu.popupOrigin(for: bounds, isFlipped: false) == NSPoint(x: 12, y: 16))
    }

    @MainActor
    @Test func `window suppression allows native menu windows and rejects ordinary windows`() {
        #expect(!MihoLensAppDelegate.shouldSuppressWindow(
            className: "NSMenuWindowManagerWindow", isPanel: false, hasSheetParent: false))
        #expect(!MihoLensAppDelegate.shouldSuppressWindow(
            className: "NSPopupMenuWindow", isPanel: false, hasSheetParent: false))
        #expect(MihoLensAppDelegate.shouldSuppressWindow(
            className: "NSWindow", isPanel: false, hasSheetParent: false))
        #expect(!MihoLensAppDelegate.shouldSuppressWindow(
            className: "NSWindow", isPanel: true, hasSheetParent: false))
        #expect(!MihoLensAppDelegate.shouldSuppressWindow(
            className: "NSWindow", isPanel: false, hasSheetParent: true))
    }

    @MainActor
    @Test func outsideClickDismissalGuardsAllSheetsAndPinnedState() {
        #expect(StatusItemController.shouldDismissPopoverOnOutsideClick(
            isPinned: false, hasAttachedSheet: false, hasModalEditorContext: false, isReadingBrowser: false))
        #expect(!StatusItemController.shouldDismissPopoverOnOutsideClick(
            isPinned: true, hasAttachedSheet: false, hasModalEditorContext: false, isReadingBrowser: false))
        #expect(!StatusItemController.shouldDismissPopoverOnOutsideClick(
            isPinned: false, hasAttachedSheet: true, hasModalEditorContext: false, isReadingBrowser: false))
        #expect(!StatusItemController.shouldDismissPopoverOnOutsideClick(
            isPinned: false, hasAttachedSheet: false, hasModalEditorContext: true, isReadingBrowser: false))
        #expect(!StatusItemController.shouldDismissPopoverOnOutsideClick(
            isPinned: false, hasAttachedSheet: false, hasModalEditorContext: false, isReadingBrowser: true))
    }

    @MainActor
    @Test func panelShortcutsRouteTabsSearchAndEscapePriority() {
        #expect(StatusItemController.resolveShortcutAction(
            keyCode: 18, characters: "1", modifiers: .command, isPinned: false, hasAttachedSheet: false,
            hasSidePopover: false, isEditingText: false, currentTab: .logs) == .selectTab(.proxy))
        #expect(StatusItemController.resolveShortcutAction(
            keyCode: 23, characters: "5", modifiers: .command, isPinned: false, hasAttachedSheet: false,
            hasSidePopover: false, isEditingText: false, currentTab: .proxy) == .selectTab(.system))
        #expect(StatusItemController.resolveShortcutAction(
            keyCode: 3, characters: "f", modifiers: .command, isPinned: false, hasAttachedSheet: false,
            hasSidePopover: false, isEditingText: false, currentTab: .connections) == .focusSearch)
        #expect(StatusItemController.resolveShortcutAction(
            keyCode: 3, characters: "f", modifiers: .command, isPinned: false, hasAttachedSheet: false,
            hasSidePopover: false, isEditingText: false, currentTab: .proxy) == nil)
        #expect(StatusItemController.resolveShortcutAction(
            keyCode: 53, characters: nil, modifiers: [], isPinned: false, hasAttachedSheet: false,
            hasSidePopover: true, isEditingText: true, currentTab: .proxy) == .closeSidePopover)
        #expect(StatusItemController.resolveShortcutAction(
            keyCode: 53, characters: nil, modifiers: [], isPinned: false, hasAttachedSheet: false,
            hasSidePopover: false, isEditingText: true, currentTab: .rules) == nil)
        #expect(StatusItemController.resolveShortcutAction(
            keyCode: 53, characters: nil, modifiers: [], isPinned: true, hasAttachedSheet: false,
            hasSidePopover: false, isEditingText: false, currentTab: .proxy) == nil)
        #expect(StatusItemController.resolveShortcutAction(
            keyCode: 53, characters: nil, modifiers: [], isPinned: false, hasAttachedSheet: false,
            hasSidePopover: false, isEditingText: false, currentTab: .proxy) == .closePanel)
        #expect(StatusItemController.resolveShortcutAction(
            keyCode: 18, characters: "1", modifiers: .command, isPinned: false, hasAttachedSheet: true,
            hasSidePopover: false, isEditingText: false, currentTab: .rules) == nil)
    }

    @MainActor
    @Test func statusItemQuickMenuReflectsModeTogglesAndOpenAction() throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        model.currentMode = .global
        model.isSystemProxyEnabled = true
        var opened = false
        var restarted = false
        let menu = CompactMenu(items: StatusItemController.makeQuickMenuItems(
            appViewModel: model,
            onOpenPanel: { opened = true },
            onRestartApp: { restarted = true }))

        let titles = menu.menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles.first == model.tr("ui.action.open_panel"))
        #expect(titles.dropLast().last == model.tr("ui.action.restart_app"))
        #expect(titles.last == model.tr("ui.action.quit"))
        let globalItem = try #require(menu.menu.items.first { $0.title == model.tr("ui.mode.global") })
        let ruleItem = try #require(menu.menu.items.first { $0.title == model.tr("ui.mode.rule") })
        let proxyItem = try #require(menu.menu.items.first { $0.title == model.tr("ui.quick.system_proxy") })
        #expect(globalItem.state == .on && ruleItem.state == .off)
        #expect(proxyItem.state == .on)

        menu.performAction(at: 0)
        #expect(opened)
        if let restartIndex = menu.menu.items.firstIndex(where: { $0.title == model.tr("ui.action.restart_app") }) {
            menu.performAction(at: restartIndex)
        }
        #expect(restarted)
        #expect(StatusItemController.isStatusItemContextEvent(.rightMouseUp, modifiers: []))
        #expect(StatusItemController.isStatusItemContextEvent(.leftMouseUp, modifiers: .control))
        #expect(!StatusItemController.isStatusItemContextEvent(.leftMouseUp, modifiers: []))
    }

    @MainActor
    @Test func proxyNodePopoverFiltersByNameAndTypeAndFitsSurface() {
        let nodes = (1...16).map { "Node-\($0)" } + ["HK-IEPL-01", "JP-Edge-02"]
        let types = ["HK-IEPL-01": "VLESS", "JP-Edge-02": "Trojan"]
        func filtered(_ query: String) -> [String] {
            ProxyNodeFilter(query: query).evaluate(nodes, folded: [], timedOut: [], typeForNode: { types[$0] },
                                                  delayForNode: { _ in nil }).sections.visible
        }
        #expect(filtered("  ") == nodes)
        #expect(filtered("iepl") == ["HK-IEPL-01"])
        #expect(filtered("trojan") == ["JP-Edge-02"])

        let surface = AttachedPopoverSurface(width: 320, maxHeight: 260, embedsScrollView: false) {
            ProxyGroupPopoverBody(
                nodes: nodes,
                folded: [],
                selectedNode: "HK-IEPL-01",
                typeForNode: { types[$0] },
                timedOut: [],
                delayForNode: { _ in nil },
                language: .en,
                header: { Text("PROXY").frame(height: 28) },
                row: { node in Text(node).frame(height: 40) })
        }
        let host = NSHostingView(rootView: surface)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        #expect(abs(host.fittingSize.width - 320) < 0.5)
        #expect(host.fittingSize.height <= 260 && host.fittingSize.height > 0)
    }

    @MainActor
    @Test func connectionsAndLogsPauseFreezesLiveUpdatesWhileAllowingLocalFiltering() async {
        let connVM = ConnectionsViewModel()
        let c1 = ConnectionSummary(id: "1", upload: 10, download: 20, start: nil, rule: "DOMAIN", rulePayload: "apple.com",
                                   chains: ["DIRECT"], metadata: ConnectionMetadata(network: "tcp", sourceIP: nil, destinationIP: nil,
                                                                                    host: "apple.com", process: nil, processPath: nil,
                                                                                    sourcePort: nil, destinationPort: nil, dnsMode: nil,
                                                                                    sniffHost: nil, inboundName: nil))
        let c2 = ConnectionSummary(id: "2", upload: 30, download: 40, start: nil, rule: "DOMAIN", rulePayload: "github.com",
                                   chains: ["PROXY"], metadata: ConnectionMetadata(network: "udp", sourceIP: nil, destinationIP: nil,
                                                                                   host: "github.com", process: nil, processPath: nil,
                                                                                   sourcePort: nil, destinationPort: nil, dnsMode: nil,
                                                                                   sniffHost: nil, inboundName: nil))
        let search: @Sendable (ConnectionSummary) -> String = { $0.metadata?.host ?? "" }
        await connVM.updateVisibleConnections(from: [c1], searchText: search).value
        #expect(connVM.visibleConnections.map(\.id) == ["1"])

        connVM.togglePause(currentConnections: [c1])
        await connVM.updateVisibleConnections(from: [c1, c2], searchText: search).value
        #expect(connVM.visibleConnections.map(\.id) == ["1"])

        connVM.filterText = "nonexistent"
        await connVM.updateVisibleConnections(from: [c1, c2], searchText: search).value
        #expect(connVM.visibleConnections.isEmpty && connVM.hasActiveFilters)
        connVM.resetFilters()
        connVM.removePausedConnections(ids: ["1"])
        await connVM.updateVisibleConnections(from: [c1, c2], searchText: search).value
        #expect(connVM.visibleConnections.isEmpty)

        connVM.togglePause(currentConnections: [c1, c2])
        await connVM.updateVisibleConnections(from: [c1, c2], searchText: search).value
        #expect(connVM.visibleConnections.map(\.id) == ["1", "2"])

        let logVM = LogsViewModel()
        let l1 = AppErrorLogEntry(source: .mihomo, level: "INFO", message: "first log")
        let l2 = AppErrorLogEntry(source: .miholens, level: "ERROR", message: "second log")
        logVM.updateVisibleLogs(from: [l1], searchTextContent: { $0.message }, normalizedLevel: { $0 }, levelFilter: { _ in .info })
        logVM.togglePause(currentLogs: [l1])
        logVM.updateVisibleLogs(from: [l1, l2], searchTextContent: { $0.message }, normalizedLevel: { $0 }, levelFilter: { _ in .info })
        #expect(logVM.visibleLogs.count == 1)
        logVM.searchText = "missing"
        logVM.updateVisibleLogs(from: [l1, l2], searchTextContent: { $0.message }, normalizedLevel: { $0 }, levelFilter: { _ in .info })
        #expect(logVM.visibleLogs.isEmpty && logVM.hasActiveFilters)
        logVM.resetFilters()
        logVM.togglePause(currentLogs: [l1, l2])
        logVM.updateVisibleLogs(from: [l1, l2], searchTextContent: { $0.message }, normalizedLevel: { $0 }, levelFilter: { _ in .info })
        #expect(logVM.visibleLogs.count == 2)
    }

    @Test func rulesGroupExpansionAutoExpandsWhenFilteringAndRestoresManualState() {
        var state = RulesGroupExpansionState()
        #expect(!state.isExpanded("PROXY", isFiltering: false))
        state.toggle("DIRECT", isFiltering: false)
        #expect(state.isExpanded("DIRECT", isFiltering: false))
        #expect(!state.isExpanded("PROXY", isFiltering: false))

        // Filtering auto-expands every matched policy group
        #expect(state.isExpanded("PROXY", isFiltering: true))
        #expect(state.isExpanded("DIRECT", isFiltering: true))

        // User can still manually collapse a group during filtering
        state.toggle("PROXY", isFiltering: true)
        #expect(!state.isExpanded("PROXY", isFiltering: true))

        // Clearing filters restores manual state without polluting manualExpanded
        state.resetFilterOverrides()
        #expect(!state.isExpanded("PROXY", isFiltering: false))
        #expect(state.isExpanded("DIRECT", isFiltering: false))
    }

    @MainActor
    @Test func copyActionsPresentUnifiedBannerAndCopyFilteredLogSubset() throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model

        model.copyConnectionHost("example.com")
        #expect(model.statusItemBanner?.title == model.tr("ui.banner.copied.title"))
        #expect(model.statusItemBanner?.primaryDetail == "example.com")

        model.copySubscriptionURL("https://example.com/sub.yaml")
        #expect(model.statusItemBanner?.primaryDetail == model.tr("ui.banner.copied.subscription_url"))

        let filteredEntry = AppErrorLogEntry(source: .mihomo, level: "ERROR", message: "only filtered entry")
        model.copyLogs([filteredEntry], filtered: true)
        #expect(model.statusItemBanner?.primaryDetail == model.tr("ui.banner.copied.logs", 1))
    }

    @MainActor
    @Test func systemProxyExceptionsDraftTracksUnsavedChanges() throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model

        #expect(!model.hasPendingSystemProxyExceptionsChanges)
        model.systemProxyNewException = "corp.internal"
        model.addSystemProxyExceptionDraft()
        #expect(model.hasPendingSystemProxyExceptionsChanges)
    }

    @MainActor
    @Test func remoteMachineManagerSheetFitsStandardModalDimensions() throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        let view = RemoteMachineManagerView(
            store: model.remoteMachineStore,
            localControllerDisplay: "127.0.0.1:9090",
            onSwitchTarget: { _ in })
            .environmentObject(model)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        #expect(abs(host.fittingSize.width - MenuBarLayoutTokens.Sheet.width) < 0.5)
        #expect(abs(host.fittingSize.height - 520) < 0.5)
    }

    @MainActor
    @Test func appIconVariantsLoadPersistAndGuardBundleSync() throws {
        #expect(AppIconVariant.allCases == [.obsidian, .silver, .sage, .slate, .sand, .terracotta])
        for variant in AppIconVariant.allCases {
            #expect(BrandIcon.image(for: variant) != nil)
            #expect(!L10n.t(variant.titleKey, language: .zhHans).isEmpty)
            #expect(!L10n.t(variant.titleKey, language: .en).isEmpty)
        }

        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        #expect(model.appIconVariant == .obsidian)

        model.setAppIconVariant(.sage)
        #expect(model.appIconVariant == .sage)
        #expect(model.defaults.string(forKey: model.appIconVariantKey) == "sage")
        #expect(model.loadPersistedAppIconVariant() == .sage)
        #expect(BrandIcon.activeVariant == .sage)

        model.defaults.set("invalid-icon", forKey: model.appIconVariantKey)
        #expect(model.loadPersistedAppIconVariant() == .obsidian)

        #expect(BrandIcon.shouldSyncBundleIcon(bundleURL: URL(fileURLWithPath: "/Applications/MihoLens.app"), isWritable: true))
        #expect(!BrandIcon.shouldSyncBundleIcon(bundleURL: URL(fileURLWithPath: "/Volumes/MihoLens/MihoLens.app"), isWritable: false))
        #expect(!BrandIcon.shouldSyncBundleIcon(bundleURL: URL(fileURLWithPath: "/tmp/MihoLensTests.xctest"), isWritable: true))

        // Restore default active variant for subsequent tests.
        BrandIcon.applyApplicationIcon(.obsidian, syncBundleIcon: false)
    }
}
