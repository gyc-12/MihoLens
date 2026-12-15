import Darwin
import Foundation
import Testing

@testable import MihoLens

@MainActor
struct NativeRuleReloadIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func retainsPIDAndEstablishedTCPWhileNewConnectionsUseEditedPolicy() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let apiPort = try self.availablePort()
        var proxyPort = try self.availablePort()
        while proxyPort == apiPort { proxyPort = try self.availablePort() }
        let fixture = try QuickRuleFixture(
            yaml: """
                mixed-port: \(proxyPort)
                external-controller: 127.0.0.1:\(apiPort)
                mode: rule
                log-level: silent
                ipv6: false
                tcp-concurrent: false
                tun: {enable: false, stack: system, mtu: 1500}
                rules:
                  - NETWORK,tcp,DIRECT
                  - MATCH,DIRECT
                """)
        defer { fixture.clean() }
        let core = Process()
        core.executableURL = URL(fileURLWithPath: binary)
        core.arguments = ["-d", fixture.root.path, "-f", fixture.config.path]
        core.standardOutput = FileHandle.nullDevice
        core.standardError = FileHandle.nullDevice
        try core.run()
        defer {
            if core.isRunning {
                core.terminate()
                core.waitUntilExit()
            }
        }
        let pid = core.processIdentifier
        let client = MihomoAPIService(controller: "127.0.0.1:\(apiPort)", secret: nil)
        var ready = false
        for _ in 0..<80 {
            if let _: VersionInfo = try? await client.request(.version) {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(ready)
        try await client.requestNoResponse(
            .patchConfigs(body: [
                "ipv6": .bool(true), "tcp-concurrent": .bool(true),
                "tun": .object(["enable": .bool(false), "stack": .string("gvisor"), "mtu": .int(9000)]),
            ]))
        let runtime: [String: JSONValue] = try await client.request(.getConfigs)
        let service = NativeRuleService(homeDirectory: fixture.root)
        let document = try service.read(configURL: fixture.config)
        let entry = document.entries[0]
        let edit = try service.prepare(
            document: document, entry: entry, raw: try entry.syntax!.replacingTarget("REJECT"), isCustom: entry.isCustom
        )
        let payload = try fixture.service.reloadPayload(edit.updatedData, runtime: runtime)
        let previous = try fixture.service.reloadPayload(edit.originalData, runtime: runtime)
        let probe = Process()
        let output = Pipe()
        let readyFile = fixture.root.appendingPathComponent("probe-ready")
        let doneFile = fixture.root.appendingPathComponent("reload-done")
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Scripts/probe_native_rule_reload.py")
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        probe.arguments = [script.path, String(proxyPort), readyFile.path, doneFile.path]
        probe.standardOutput = output
        probe.standardError = output
        try probe.run()
        defer {
            if probe.isRunning {
                probe.terminate()
                probe.waitUntilExit()
            }
        }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: readyFile.path) || !probe.isRunning { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(FileManager.default.fileExists(atPath: readyFile.path))
        _ = try await fixture.service.commit(
            edit,
            validate: { path in
                let validation = Process()
                validation.executableURL = URL(fileURLWithPath: binary)
                validation.arguments = ["-d", fixture.root.path, "-f", path, "-t"]
                validation.standardOutput = FileHandle.nullDevice
                validation.standardError = FileHandle.nullDevice
                try validation.run()
                for _ in 0..<100 {
                    if !validation.isRunning { break }
                    try await Task.sleep(for: .milliseconds(30))
                }
                if validation.isRunning { validation.terminate() }
                validation.waitUntilExit()
                try #require(validation.terminationStatus == 0)
            }, didWrite: {},
            apply: {
                try await client.requestNoResponse(.putConfigs(force: false, path: "", payload: payload))
            },
            restoreRuntime: {
                try await client.requestNoResponse(.putConfigs(force: false, path: "", payload: previous))
            })
        try Data("done".utf8).write(to: doneFile)
        for _ in 0..<100 {
            if !probe.isRunning { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        if probe.isRunning { probe.terminate() }
        probe.waitUntilExit()
        let report = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        print("Independent native rule reload probe: \(report)")
        #expect(probe.terminationStatus == 0)
        #expect(core.isRunning && core.processIdentifier == pid)
        let updated: RulesSummary = try await client.request(.rules)
        #expect(updated.rules.first?.proxy == "REJECT")
        let after: [String: JSONValue] = try await client.request(.getConfigs)
        #expect(
            (after["tun"]?.foundationObject as? NSDictionary) == (runtime["tun"]?.foundationObject as? NSDictionary))
        #expect(after["ipv6"]?.foundationObject as? Bool == true)
        #expect(after["tcp-concurrent"]?.foundationObject as? Bool == true)
        #expect(after["mixed-port"]?.foundationObject as? Int == Int(proxyPort))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func specialRulesCorrespondToRuntimeAndValidateAfterPolicyEdits() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let port = try self.availablePort()
        let fixture = try QuickRuleFixture(
            yaml: """
                mixed-port: 0
                external-controller: 127.0.0.1:\(port)
                log-level: silent
                rule-providers:
                  local: {type: file, behavior: domain, format: text, path: ./domains.txt}
                sub-rules:
                  nested: ['MATCH,DIRECT']
                  another: ['MATCH,REJECT']
                rules:
                  - DOMAIN-SUFFIX,example.com,DIRECT
                  - DST-PORT,443,DIRECT
                  - RULE-SET,local,DIRECT
                  - IP-CIDR,192.0.2.0/24,DIRECT,no-resolve
                  - AND,((DOMAIN,a.example),(DST-PORT,443)),DIRECT
                  - SUB-RULE,(NETWORK,tcp),nested
                  - MATCH,DIRECT
                """)
        defer { fixture.clean() }
        try Data("+.example.com\n".utf8).write(to: fixture.root.appendingPathComponent("domains.txt"))
        let core = Process()
        core.executableURL = URL(fileURLWithPath: binary)
        core.arguments = ["-d", fixture.root.path, "-f", fixture.config.path]
        core.standardOutput = FileHandle.nullDevice
        core.standardError = FileHandle.nullDevice
        try core.run()
        defer {
            if core.isRunning {
                core.terminate()
                core.waitUntilExit()
            }
        }
        let client = MihomoAPIService(controller: "127.0.0.1:\(port)", secret: nil)
        var ready = false
        for _ in 0..<80 {
            if let _: VersionInfo = try? await client.request(.version) {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(ready)
        let service = NativeRuleService(homeDirectory: fixture.root)
        let document = try service.read(configURL: fixture.config)
        let rules: RulesSummary = try await client.request(.rules)
        print("Special rule correspondence: \(rules.rules)")
        #expect(document.matchesRuntime(rules.rules))
        for entry in document.entries {
            let target = entry.syntax?.targetsSubRule == true ? "another" : "REJECT"
            let edit = try service.prepare(
                document: document, entry: entry, raw: try entry.syntax!.replacingTarget(target), isCustom: true)
            let staged = try fixture.service.validationFiles(for: edit)
            defer { staged.files.forEach { try? FileManager.default.removeItem(at: $0) } }
            let validation = Process()
            validation.executableURL = URL(fileURLWithPath: binary)
            validation.arguments = ["-d", fixture.root.path, "-f", staged.config.path, "-t"]
            validation.standardOutput = FileHandle.nullDevice
            validation.standardError = FileHandle.nullDevice
            try validation.run()
            for _ in 0..<100 {
                if !validation.isRunning { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            if validation.isRunning { validation.terminate() }
            validation.waitUntilExit()
            #expect(validation.terminationStatus == 0)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func appSaveEntryPointAndDirectoryMonitorDoNotRestartCore() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let environment = try NativeRuleTestEnvironment(realCoreBinary: binary)
        defer { environment.clean() }
        let model = environment.model
        let controller = "127.0.0.1:\(try self.availablePort())"
        try Data("mixed-port: 0\nlog-level: silent\ntun: {enable: false}\nrules: ['MATCH,DIRECT']\n".utf8).write(
            to: environment.config)
        model.refreshNativeRuleDocument()
        let status = try await model.processManager.startAsync(
            configPath: environment.config.path, controller: controller)
        defer {
            model.stopConfigDirectoryMonitoring()
            if let managed = model.processManager as? MihomoProcessManager {
                managed.onLog = nil
                managed.onTermination = nil
            }
            model.processManager.stopImmediately()
        }
        let client = MihomoAPIService(controller: controller, secret: nil)
        var ready = false
        for _ in 0..<80 {
            if let _: VersionInfo = try? await client.request(.version) {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(ready)
        model.controller = controller
        model.defaults.set(environment.config.path, forKey: model.lastSuccessfulConfigPathKey)
        let initial: RulesSummary = try await client.request(.rules)
        model.ruleItems = initial.rules
        try #require(model.nativeRulesMatchRuntime)
        model.startConfigDirectoryMonitoringIfNeeded()
        let document = try #require(model.nativeRuleDocument)
        let result = try await model.saveNativeRule(
            document: document, entry: document.entries[0], raw: "MATCH,REJECT", isCustom: true)
        #expect(result.applied)
        #expect(model.nativeRulesMatchRuntime)
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.processManager.status == status)
        #expect(!model.pendingConfigChangeRestart)
        let rules: RulesSummary = try await client.request(.rules)
        #expect(rules.rules.first?.proxy == "REJECT")
        let marked = try #require(model.nativeRuleDocument)
        _ = try await model.saveNativeRule(
            document: marked, entry: marked.entries[0], raw: marked.entries[0].raw, isCustom: false)
        #expect(model.processManager.status == status)
        #expect(model.displayedRuleItems.first?.nativeEntry?.isCustom == false)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func offlineStarterAndPortableCoreSwitchesUseAnIsolatedMihomo() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let env = try NativeRuleTestEnvironment(realCoreBinary: binary)
        let model = env.model
        defer {
            model.cancelOwnedTasks()
            model.stopConfigDirectoryMonitoring()
            model.processManager.stopImmediately()
            env.clean()
        }
        model.seedBundledConfigIfNeeded()
        let stock = env.config.deletingLastPathComponent().appendingPathComponent("MihoLens.yaml")
        try await model.processManager.validateConfig(configPath: stock.path)
        let home = stock.deletingLastPathComponent().deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("GeoSite.dat").path))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("Country.mmdb").path))
        // An interrupted download may have left a partial GeoSite database in the old home.
        let partial = Data([0x0a, 0xcb, 0x1f, 0x0a])
        let geo = home.appendingPathComponent("GeoSite.dat")
        try partial.write(to: geo)
        try await model.processManager.validateConfig(configPath: stock.path)
        #expect(try Data(contentsOf: geo) == partial)
        // All proxy inbounds stay disabled. Only an ephemeral loopback controller is used.
        let controller = "127.0.0.1:\(try self.availablePort())"
        let data = Data("""
        mixed-port: 0
        bind-address: 127.0.0.1
        allow-lan: false # LAN
        ipv6: false # independent from DNS
        tcp-concurrent: false
        dns: {enable: false, ipv6: false}
        tun: {enable: false}
        rules: ['MATCH,DIRECT']
        """.utf8)
        try data.write(to: env.config)
        model.controller = controller
        model.settingsMixedPort = "0"
        model.statusBarDisplayMode = .iconOnly
        model.trafficStatisticsEnabled = false
        let stale = model.currentEditableSettingsSnapshot()
        func launch() async throws -> CoreLifecycleStatus {
            let status = try await model.processManager.startAsync(configPath: env.config.path, controller: controller)
            model.controller = controller
            model.apiClient = MihomoAPIService(controller: controller, secret: nil)
            let client = try model.clientOrThrow()
            try await CoreLifecycleCoordinator.waitForController(client, process: model.processManager, expected: status)
            model.rememberAppliedProviderConfig(url: env.config, data: try Data(contentsOf: env.config))
            model.defaults.set(env.config.path, forKey: model.lastSuccessfulConfigPathKey)
            return status
        }
        let status = try await launch()
        model.startConfigDirectoryMonitoringIfNeeded()
        for flag in [AppViewModel.EditableCoreSetting.allowLan, .ipv6, .tcpConcurrent] {
            await model.applyEditableCoreSetting(flag, to: true)
            try #require(model.settingsErrorMessage == nil, "\(model.settingsErrorMessage ?? "")")
            #expect(model.boolValue(for: flag))
        }
        let saved = try String(contentsOf: env.config, encoding: .utf8)
        #expect(saved.contains("allow-lan: true # LAN") && saved.contains("ipv6: true # independent"))
        #expect(saved.contains("tcp-concurrent: true") && saved.contains("dns: {enable: false, ipv6: false}"))
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.processManager.status == status && !model.pendingConfigChangeRestart)
        model.stopConfigDirectoryMonitoring()
        await model.processManager.stopAsync()
        _ = try await launch()
        model.applyEditableSettingsSnapshotToUI(stale)
        let state = try await model.fetchRuntimeConfigSnapshot()
        #expect(state.allowLan == true && state.ipv6 == true && state.tcpConcurrent == true)
        #expect(state.mixedPort == 0 && state.tunEnabled == false)
        #expect(try !NativeDNSSettingsService().read(configURL: env.config).dnsIPv6)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func nativeSettingsRoundTripThroughActualStartupAndRestart() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let env = try NativeRuleTestEnvironment(realCoreBinary: binary, systemProxy: SimulatedProxy())
        let model = env.model
        defer {
            model.cancelOwnedTasks()
            model.stopConfigDirectoryMonitoring()
            model.processManager.stopImmediately()
            env.clean()
        }
        let control = try availablePort()
        let initial = """
        external-controller: 127.0.0.1:\(control)
        allow-lan: false
        bind-address: 127.0.0.1
        mixed-port: 0  # local
        mode: rule
        log-level: info
        ipv6: false
        tun: {enable: false, stack: mixed}
        dns: {enable: false, ipv6: false}
        rules: ['MATCH,DIRECT']
        """
        try Data(initial.utf8).write(to: env.config)
        model.settingsMixedPort = "45678"
        model.currentMode = .global
        model.settingsLogLevel = "debug"
        model.persistEditableSettingsSnapshot()
        model.statusBarDisplayMode = .iconOnly
        model.trafficStatisticsEnabled = false
        model.autoCloseConnectionsOnSwitch = false
        model.activeMenuTab = .system
        await model.startCore(trigger: .auto)
        try #require(model.processManager.isRunning && model.apiStatus == .healthy)
        let pid = model.processManager.status
        #expect(model.settingsMixedPort == "0" && model.currentMode == .rule && model.settingsLogLevel == "info")
        model.startConfigDirectoryMonitoringIfNeeded()
        await model.switchMode(to: .direct)
        try #require(model.currentMode == .direct, "\(model.settingsErrorMessage ?? "mode not applied")")
        await model.applyEditableCoreSetting(.logLevel, to: "warning")
        try #require(model.settingsLogLevel == "warning", "\(model.settingsErrorMessage ?? "log level not applied")")
        let inbound = try availablePort()
        model.settingsMixedPort = String(inbound)
        await model.applyProxyPorts()
        try #require(model.mixedPort == Int(inbound), "\(model.settingsErrorMessage ?? "port not applied")")
        let saved = try String(contentsOf: env.config, encoding: .utf8)
        #expect(saved.contains("mixed-port: \(inbound)  # local") && saved.contains("mode: direct"))
        #expect(saved.contains("log-level: warning") && !saved.contains("socks-port:"))
        model.settingsMixedPort = "0"
        await model.applyProxyPorts()
        #expect(model.mixedPort == 0)
        await model.applyNativeDNSIPv6(true)
        try #require(model.nativeDNSSnapshot?.dnsIPv6 == true, "\(model.settingsErrorMessage ?? "dns not persisted")")
        #expect(!model.settingsIPv6)
        try await Task.sleep(for: .milliseconds(650))
        #expect(model.processManager.status == pid && !model.pendingConfigChangeRestart)
        model.stopConfigDirectoryMonitoring()
        model.settingsMixedPort = "45678"
        model.settingsLogLevel = "debug"
        model.currentMode = .global
        await model.restartCore()
        let actual = try await model.fetchRuntimeConfigSnapshot()
        #expect(model.processManager.status != pid && model.processManager.isRunning)
        #expect(actual.mode?.lowercased() == "direct" && actual.logLevel == "warning" && actual.mixedPort == 0)
        #expect(actual.allowLan == false && actual.tunEnabled == false && actual.ipv6 == false)
        #expect(model.settingsMixedPort == "0" && model.currentMode == .direct && model.settingsLogLevel == "warning")
        #expect(try NativeDNSSettingsService().read(configURL: env.config).dnsIPv6)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func customRuleDeletionAppliesToMatchingCoreOnlyAndKeepsPID() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let env = try NativeRuleTestEnvironment(realCoreBinary: binary)
        let model = env.model
        defer {
            model.cancelOwnedTasks()
            model.stopConfigDirectoryMonitoring()
            model.processManager.stopImmediately()
            env.clean()
        }
        let controller = "127.0.0.1:\(try availablePort())"
        let data = Data("""
        mixed-port: 0
        allow-lan: false
        mode: rule
        log-level: silent
        tun: {enable: false}
        rules:
          - DOMAIN,a.example,REJECT # miholens:custom
          - MATCH,DIRECT # miholens:custom
        """.utf8)
        try data.write(to: env.config)
        model.refreshNativeRuleDocument()
        let status = try await model.processManager.startAsync(configPath: env.config.path, controller: controller)
        model.controller = controller
        let client = MihomoAPIService(controller: controller, secret: nil)
        model.apiClient = client
        try await CoreLifecycleCoordinator.waitForController(client, process: model.processManager, expected: status)
        model.defaults.set(env.config.path, forKey: model.lastSuccessfulConfigPathKey)
        model.rememberAppliedProviderConfig(url: env.config, data: data)
        let before: RulesSummary = try await client.request(.rules)
        model.ruleItems = before.rules
        try #require(model.nativeRulesMatchRuntime)
        let entry = try #require(model.displayedRuleItems.first?.nativeEntry)
        model.startConfigDirectoryMonitoringIfNeeded()
        let result = try await model.deleteNativeRule(entry, revision: model.nativeRuleDocumentRevision) { _, _ in true }
        #expect(result?.applied == true)
        let after: RulesSummary = try await client.request(.rules)
        #expect(after.rules.count == 1 && after.rules.first?.proxy == "DIRECT")
        #expect(model.displayedRuleItems.count == 1 && model.nativeRulesMatchRuntime)
        #expect(model.appliedProviderConfig?.data == (try Data(contentsOf: env.config)))
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.processManager.status == status && !model.pendingConfigChangeRestart)
        model.stopConfigDirectoryMonitoring()
        // A second local file must never be applied to the first file's running core.
        let other = env.config.deletingLastPathComponent().appendingPathComponent("other.yaml")
        try Data("rules:\n  - MATCH,DIRECT # miholens:custom\n".utf8).write(to: other)
        model.reloadConfigFileList()
        model.commitSelection(other)
        model.refreshNativeRuleDocument()
        let second = try #require(model.displayedRuleItems.first?.nativeEntry)
        let saved = try await model.deleteNativeRule(second, revision: model.nativeRuleDocumentRevision) { _, _ in true }
        #expect(saved?.applied == false)
        #expect(try String(contentsOf: other, encoding: .utf8) == "rules: []\n")
        let unchanged: RulesSummary = try await client.request(.rules)
        #expect(unchanged.rules.count == 1 && unchanged.rules.first?.proxy == "DIRECT")
        #expect(model.processManager.status == status)

        // Deleting the final entry in the *active* file must also clear the core's rules.
        model.commitSelection(env.config)
        model.refreshNativeRuleDocument()
        let final = try #require(model.displayedRuleItems.first?.nativeEntry)
        let cleared = try await model.deleteNativeRule(final, revision: model.nativeRuleDocumentRevision) { _, _ in true }
        let empty: RulesSummary = try await client.request(.rules)
        #expect(cleared?.applied == true && empty.rules.isEmpty && model.displayedRuleItems.isEmpty)
        #expect(try String(contentsOf: env.config, encoding: .utf8).hasSuffix("rules: []"))
        #expect(model.processManager.status == status)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func ruleListLiveMainFileInlineAndSubruleUseOneIsolatedCore() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let env = try NativeRuleTestEnvironment(realCoreBinary: binary)
        let model = env.model
        defer {
            model.cancelOwnedTasks()
            model.stopConfigDirectoryMonitoring()
            model.processManager.stopImmediately()
            env.clean()
        }
        let controller = "127.0.0.1:\(try availablePort())"
        let local = model.workingDirectoryManager.rootDirectoryURL.appendingPathComponent("conditions.yaml")
        try Data("payload:\n  - 'DOMAIN,first.example' # original\n".utf8).write(to: local)
        let config = Data("""
        mixed-port: 0
        allow-lan: false
        mode: rule
        log-level: silent
        tun: {enable: false}
        rule-providers:
          local: {type: file, behavior: classical, path: ./conditions.yaml}
          embedded:
            type: inline
            behavior: domain
            payload: ['base.example']
        sub-rules:
          nested: ['MATCH,DIRECT']
        rules:
          - RULE-SET,local,DIRECT
          - RULE-SET,embedded,DIRECT
          - SUB-RULE,(NETWORK,tcp),nested
          - MATCH,DIRECT
        """.utf8)
        try config.write(to: env.config)
        model.refreshNativeRuleDocument()
        let status = try await model.processManager.startAsync(configPath: env.config.path, controller: controller)
        model.controller = controller
        let client = MihomoAPIService(controller: controller, secret: nil)
        model.apiClient = client
        try await CoreLifecycleCoordinator.waitForController(client, process: model.processManager, expected: status)
        model.defaults.set(env.config.path, forKey: model.lastSuccessfulConfigPathKey)
        model.rememberAppliedProviderConfig(url: env.config, data: config)
        let before: RulesSummary = try await client.request(.rules)
        model.ruleItems = before.rules
        try #require(model.nativeRulesMatchRuntime)
        model.startConfigDirectoryMonitoringIfNeeded()
        model.openNativeRuleInsertion()
        let draft = try #require(model.nativeRuleEditorContext)
        let saved = try await model.saveNativeRule(document: draft.document, entry: draft.entry, raw: "DST-PORT,443,REJECT",
                                                    isCustom: false, insertionIndex: 1, session: draft.session, revision: draft.revision)
        try #require(saved.applied)
        let changed: RulesSummary = try await client.request(.rules)
        #expect(changed.rules.count == 5 && changed.rules[1].proxy == "REJECT")
        let added = try #require(model.displayedRuleItems[1].nativeEntry)
        try #require(!added.isCustom)
        let removed = try await model.deleteNativeRule(added, revision: model.nativeRuleDocumentRevision) { _, _ in true }
        #expect(removed?.applied == true && model.displayedRuleItems.count == 4)

        for (source, value) in [(RuleListSource.provider("local"), "DOMAIN,added.example"),
                                (.provider("embedded"), "extra.example"), (.subrule("nested"), "DOMAIN,nested.example,REJECT")] {
            model.openRuleLibrary(source)
            let context = try #require(model.ruleLibraryContext)
            let list = try await model.loadRuleList(source, context: context)
            try #require(list.writable)
            let result = try await model.saveRuleList(list, change: .insert(at: 0, value: value), session: context.session,
                                                      revision: model.nativeRuleDocumentRevision)
            #expect(result?.applied == true && result?.backupURL != nil)
            let current = try await model.loadRuleList(source, context: context)
            #expect(current.entries?.first == value)
            if !source.isSubrule {
                let providers: ProviderSummary = try await client.request(.ruleProviders)
                #expect(providers.providers[source.name]?.ruleCount == 2)
            }
        }
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.processManager.status == status && !model.pendingConfigChangeRestart && !model.isQuickRuleSaving)
        #expect(try String(contentsOf: local, encoding: .utf8).contains("# original"))
        #expect(model.appliedProviderConfig?.data == (try Data(contentsOf: env.config)))
    }

    private func availablePort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, size) }
        }
        guard bound == 0 else { throw CocoaError(.fileReadUnknown) }
        var length = size
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard result == 0 else { throw CocoaError(.fileReadUnknown) }
        return UInt16(bigEndian: address.sin_port)
    }
}
