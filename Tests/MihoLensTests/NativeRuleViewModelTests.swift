import AppKit
import Foundation
import SwiftUI
import Testing
import Yams

@testable import MihoLens

final class RuleTestCore: MihomoControlling, @unchecked Sendable {
    var status: CoreLifecycleStatus { .stopped }
    var isRunning: Bool { false }
    var detectedBinaryPath: String? { nil }
    func validateConfigAsync(configPath: String) async throws {
        _ = try Yams.load(yaml: String(contentsOfFile: configPath, encoding: .utf8))
    }
    func startAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus {
        throw QuickRuleError.invalidConfig
    }
    func restartAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus {
        throw QuickRuleError.invalidConfig
    }
    func stop() {}
    func stopAsync() async {}
}

@MainActor
struct NativeRuleTestEnvironment {
    let home: URL
    let defaults: UserDefaults
    let model: AppViewModel
    let config: URL
    init(realCoreBinary: String? = nil, coreOverride: (any MihomoControlling)? = nil, defaults: UserDefaults? = nil,
         systemProxy: any SystemProxyServicing = SystemProxyService(),
         session: URLSession = URLSession(configuration: .ephemeral), reopening home: URL? = nil) throws {
        self.home = home ?? FileManager.default.temporaryDirectory.appendingPathComponent("native-rule-ui-\(UUID().uuidString)")
        let working = WorkingDirectoryManager(homeDirectory: self.home)
        try working.bootstrapDirectories()
        self.config = working.configDirectoryURL.appendingPathComponent("personal.yaml")
        let template = Data(
            """
            proxy-groups:
              - {name: 香港节点, type: select, proxies: [DIRECT], hidden: true}
              - {name: OpenAI, type: select, proxies: [DIRECT]}
            rule-providers:
              examples: {type: http, behavior: domain, format: mrs, url: 'https://example.com/rules.mrs'}
            rules:
              - DOMAIN-SUFFIX,example.com,OpenAI # miholens:custom
              - RULE-SET,examples,OpenAI
              - MATCH,DIRECT
            """.utf8
        )
        if home == nil { try template.write(to: self.config, options: .withoutOverwriting) }
        let configService = ConfigService(
            configManager: ConfigDirectoryManager(workingDirectoryManager: working),
            configImportService: ConfigImportService(downloadSession: session))
        configService.setConfigDirectory(working.configDirectoryURL)
        configService.selectConfig(self.config)
        self.defaults = defaults ?? UserDefaults(suiteName: "miholens.native-rule-tests.\(UUID().uuidString)")!
        let core: any MihomoControlling
        if let coreOverride {
            core = coreOverride
        } else if let realCoreBinary {
            try FileManager.default.copyItem(
                at: URL(fileURLWithPath: realCoreBinary), to: working.managedMihomoBinaryURL)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: working.managedMihomoBinaryURL.path)
            core = MihomoProcessManager(workingDirectoryManager: working)
        } else {
            core = RuleTestCore()
        }
        let dependencies = AppDependencies(
            processManager: core, configService: configService,
            systemProxyService: systemProxy, tunPermissionService: TunPermissionService(),
            launchAtLoginService: AppLaunchService(), workingDirectoryManager: working,
            networkReachabilityMonitor: NetworkReachabilityMonitor(), ssidMonitorService: SSIDMonitorService(),
            remoteMachineStore: RemoteMachineStore(session: session, defaults: self.defaults),
            proxyGroupIconCache: ProxyGroupIconCache(iconDirectory: working.iconDirectoryURL, session: session),
            miholensLogStore: AppLogStore(logFileURL: working.logsDirectoryURL.appendingPathComponent("app.log")),
            mihomoLogStore: AppLogStore(logFileURL: working.logsDirectoryURL.appendingPathComponent("core.log")))
        self.model = AppViewModel(dependencies: dependencies, defaults: self.defaults, controllerURLSession: session)
        self.model.selectedConfigName = self.config.lastPathComponent
        self.model.refreshNativeRuleDocument()
    }
    func clean() { try? FileManager.default.removeItem(at: self.home) }
}

@MainActor
struct NativeRuleViewModelTests {
    @Test func stoppedCoreShowsRulesAndSavingRemainsNative() async throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        #expect(model.canEditQuickRules)
        #expect(model.displayedRuleItems.count == 3)
        #expect(model.ruleItems.isEmpty)
        #expect(!model.nativeRulesMatchRuntime)
        let document = try #require(model.nativeRuleDocument)
        #expect(document.policies.contains("香港节点"))
        let result = try await model.saveNativeRule(
            document: document, entry: document.entries[0], raw: "DOMAIN-SUFFIX,example.com,香港节点", isCustom: true)
        #expect(!result.applied)
        #expect(result.backupURL != nil)
        #expect(model.displayedRuleItems.first?.proxy == "香港节点")
        #expect(model.nativeRuleSavingIndex == nil && !model.isQuickRuleSaving)
        #expect(!model.pendingConfigChangeRestart)
        let text = try String(contentsOf: environment.config, encoding: .utf8)
        #expect(text.contains("# miholens:custom"))
        #expect(text.contains("RULE-SET,examples,OpenAI"))
        #expect(model.configFileSignatureSnapshot[environment.config.lastPathComponent] != nil)
    }

    @Test func externalChangeRejectsSnapshotAndRefreshesVisibleDocument() async throws {
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        let old = try #require(model.nativeRuleDocument)
        try Data("rules: ['MATCH,REJECT']\n".utf8).write(to: environment.config)
        do {
            _ = try await model.saveNativeRule(
                document: old, entry: old.entries[0], raw: "DOMAIN-SUFFIX,example.com,DIRECT", isCustom: true)
            Issue.record("Expected a snapshot conflict")
        } catch {
            if case .contextChanged = error as? QuickRuleError {} else { Issue.record("Unexpected error: \(error)") }
        }
        #expect(model.displayedRuleItems.count == 1)
        #expect(model.displayedRuleItems.first?.proxy == "REJECT")
        #expect(!model.isQuickRuleSaving)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"] != nil))
    func renderNativeRulesForVisualReview() async throws {
        let directory = URL(
            fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let environment = try NativeRuleTestEnvironment()
        defer { environment.clean() }
        let model = environment.model
        let document = try #require(model.nativeRuleDocument)
        let context = NativeRuleEditorContext(document: document, entry: document.entries[1], isSubscription: true)
        let add = NativeRuleEditorContext.insertion(document: document, at: 1, raw: "DST-PORT,443,DIRECT",
                                                   isSubscription: false, session: nil, revision: nil)
        model.controller = "127.0.0.1:1"
        model.statusBarDisplayMode = .iconOnly
        for language in AppLanguage.allCases {
            model.uiLanguage = language
            for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                try await self.render(
                    NativeRuleEditorView(context: context).environmentObject(model).environment(\.colorScheme, scheme)
                        .defaultAppStorage(model.defaults),
                    size: CGSize(width: MenuBarLayoutTokens.Sheet.width, height: MenuBarLayoutTokens.Sheet.tallHeight), scheme: scheme,
                    path: directory.appendingPathComponent("native-editor-\(language.rawValue)-\(name).png"))
                try await self.render(
                    ScrollView { RulesTabView().environmentObject(model).environmentObject(model.proxyStore) }
                        .environment(
                            \.colorScheme, scheme).defaultAppStorage(model.defaults),
                    size: CGSize(width: MenuBarLayoutTokens.contentWidth, height: 480), scheme: scheme,
                    path: directory.appendingPathComponent("native-rules-\(language.rawValue)-\(name).png"))
                try await self.render(
                    NativeRuleEditorView(context: add).environmentObject(model).environment(\.colorScheme, scheme)
                        .defaultAppStorage(model.defaults),
                    size: CGSize(width: MenuBarLayoutTokens.Sheet.width, height: MenuBarLayoutTokens.Sheet.tallHeight), scheme: scheme,
                    path: directory.appendingPathComponent("native-add-\(language.rawValue)-\(name).png"))
            }
        }
        let inline = "rule-providers:\n  examples: {type: inline, behavior: domain, payload: ['one.example', 'two.example']}\nrules: ['RULE-SET,examples,DIRECT']\n"
        try Data(inline.utf8).write(to: environment.config)
        model.refreshNativeRuleDocument()
        model.openRuleLibrary(.provider("examples"))
        let library = try #require(model.ruleLibraryContext)
        for language in AppLanguage.allCases {
            model.uiLanguage = language
            try await self.render(
                RuleLibraryView(context: library).environmentObject(model).environment(\.colorScheme, .light)
                    .defaultAppStorage(model.defaults),
                size: CGSize(width: MenuBarLayoutTokens.Sheet.width, height: MenuBarLayoutTokens.Sheet.tallHeight), scheme: .light,
                path: directory.appendingPathComponent("native-library-\(language.rawValue)-light.png"))
        }
    }

    private func render<Content: View>(_ content: Content, size: CGSize, scheme: ColorScheme, path: URL) async throws {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let host = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(240))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: path)
    }
}

extension NativeRuleViewModelTests {
    @Test func nativeSnapshotReusesBytesAndDiscardsStaleSelection() async throws {
        let env = try NativeRuleTestEnvironment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        await model.scheduleNativeSnapshot()?.value
        let first = try #require(model.presentedSnapshotID)
        await model.scheduleNativeSnapshot()?.value
        #expect(model.presentedSnapshotID == first)
        let old = try #require(model.nativeRuleDocument)
        let bytes = Data("dns: {enable: true, ipv6: true}\nsniffer: {enable: true}\nrules: ['MATCH,DIRECT']\n".utf8)
        try bytes.write(to: env.config)
        await model.scheduleNativeSnapshot()?.value
        #expect(model.presentedSnapshotID != first)
        #expect(model.nativeRuleDocument?.originalData == bytes && model.nativeProxyProviderDocument?.data == bytes)
        #expect(model.nativeDNSSnapshot?.dnsIPv6 == true && model.nativeSnifferSnapshot?.settings.enable == true)
        do {
            _ = try model.nativeRuleService.prepare(document: old, entry: old.entries[0], raw: "MATCH,DIRECT", isCustom: false)
            Issue.record("Accepted stale edit")
        } catch QuickRuleError.contextChanged {}
        let other = env.config.deletingLastPathComponent().appendingPathComponent("other.yaml")
        try old.originalData.write(to: other)
        model.reloadConfigFileList()
        let stale = model.scheduleNativeSnapshot()
        model.commitSelection(other)
        await stale?.value
        await model.nativeSnapshotTask?.value
        #expect(model.nativeRuleDocument?.configURL.lastPathComponent == "other.yaml")
        #expect(model.nativeRuleDocument?.originalData == old.originalData)
    }
}
