import AppKit
import Foundation
import os
import SwiftUI
import Testing

@testable import MihoLens

/// Used only by the serialized suite below. All controller traffic goes through this URLProtocol.
private final class TestController: URLProtocol, @unchecked Sendable {
    enum Reply {
        case http(Int, Data = Data())
        case offline
        case hold
        case afterTargetChange(Data, @MainActor @Sendable () -> Void)
    }

    struct State {
        var calls: [String] = []
        var requests: [URLRequest] = []
        var held: TestController?
        var replies: [String: Reply] = [
            "GET /proxies": .http(200, Data(#"{"proxies":{}}"#.utf8)),
            "GET /providers/proxies": .http(200, Data(#"{"providers":{}}"#.utf8)),
            "GET /version": .http(200, Data(#"{"version":"test"}"#.utf8)),
            "GET /configs": .http(200, Data("{}".utf8)),
        ]
    }

    static let state = OSAllocatedUnfairLock(initialState: State())
    static var calls: [String] { state.withLock { $0.calls } }

    static func reply(_ reply: Reply, to call: String) { state.withLock { $0.replies[call] = reply } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {
        Self.state.withLock { if $0.held === self { $0.held = nil } }
    }

    static func releaseHeldRequest(status: Int = 204, data: Data = Data()) {
        let pending = state.withLock { state in
            defer { state.held = nil }
            return state.held
        }
        if let pending, let url = pending.request.url {
            pending.finish(url, status: status, data: data)
        }
    }

    override func startLoading() {
        guard let url = request.url, let method = request.httpMethod else { return }
        // Keep mocked streams open until cancellation; only REST calls receive canned replies.
        if url.scheme == "ws" || url.scheme == "wss" { return }
        let key = "\(method) \(url.path(percentEncoded: true))"
        let reply = Self.state.withLock { state in
            state.calls.append(key)
            state.requests.append(request)
            return state.replies[key] ?? .http(method == "GET" ? 404 : 204)
        }
        switch reply {
        case .hold:
            Self.state.withLock { $0.held = self }
        case .offline:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case let .http(status, data):
            finish(url, status: status, data: data)
        case let .afterTargetChange(data, changeTarget):
            if Thread.isMainThread {
                MainActor.assumeIsolated { changeTarget() }
            } else {
                DispatchQueue.main.sync { changeTarget() }
            }
            finish(url, status: 200, data: data)
        }
    }

    private func finish(_ url: URL, status: Int, data: Data) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized)
@MainActor
struct ProxyConnectionsUXTests {
    private func environment(systemProxy: SimulatedProxy = SimulatedProxy(),
                             core: any MihomoControlling = DiagnosticsTestCore()) throws -> NativeRuleTestEnvironment {
        TestController.state.withLock { $0 = TestController.State() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TestController.self]
        let session = URLSession(configuration: configuration)
        let environment = try NativeRuleTestEnvironment(coreOverride: core, systemProxy: systemProxy, session: session)
        let model = environment.model
        model.controller = "127.0.0.1:1"
        model.apiClient = MihomoAPIService(controller: model.controller, secret: nil, session: session)
        model.apiStatus = .healthy
        model.activeMenuTab = .connections
        model.statusBarDisplayMode = .iconOnly
        model.trafficStatisticsEnabled = false
        return environment
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func nodeSelectedAfterValidationRestoresOnlyTheFile() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let env = try environment(core: RuntimeTestCore(binary: binary))
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let original = Data("proxy-groups:\n  - {name: Group, type: select, proxies: [DIRECT, REJECT]}\nrules: ['MATCH,Group']\n".utf8)
        try original.write(to: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: original)
        model.refreshNativeProxyProviderDocument()
        let document = try #require(model.nativeProxyProviderDocument)
        let before = Data(#"{"proxies":{"Group":{"name":"Group","now":"DIRECT","all":["DIRECT","REJECT"]}}}"#.utf8)
        let changed = Data(#"{"proxies":{"Group":{"name":"Group","now":"REJECT","all":["DIRECT","REJECT"]}}}"#.utf8)
        model.applyProxyGroupsResponse(try JSONDecoder().decode(ProxyGroupsResponse.self, from: before), proxyProviders: [:])
        TestController.reply(.afterTargetChange(before) {
            TestController.reply(.http(200, changed), to: "GET /proxies")
        }, to: "GET /proxies")
        let change = NativeGroupNodeChange(group: "Group", node: "REJECT", disabled: true)
        await #expect(throws: NativeProxyProviderError.nodeCurrentlyInUse) {
            _ = try await model.saveProxyProvider(.setGroupNodeDisabled(change), document: document, fallback: nil)
        }
        #expect(TestController.calls.filter { $0 == "GET /proxies" }.count >= 2)
        #expect(!TestController.calls.contains("PUT /configs"))
        #expect(try Data(contentsOf: env.config) == original)
        #expect(model.nativeProvidersMatchRunningConfig)
    }

    @Test(arguments: [false, true])
    func coreFlagSaveRollsBackOnRejectedOrIgnoredPatch(rejected: Bool) async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let original = Data("ipv6: false # preserve\nrules: ['MATCH,DIRECT']\n".utf8)
        try original.write(to: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: original)
        TestController.reply(.http(200, Data(#"{"ipv6":false}"#.utf8)), to: "GET /configs")
        TestController.reply(.http(rejected ? 500 : 204), to: "PATCH /configs")
        await model.applyEditableCoreSetting(.ipv6, to: true)
        #expect(TestController.calls.contains("PATCH /configs"))
        #expect(model.settingsErrorMessage != nil && model.settingsSavedMessage == nil)
        #expect(try Data(contentsOf: env.config) == original)
        #expect(model.appliedProviderConfig?.data == original)
        #expect(!model.settingsIPv6 && !model.isQuickRuleSaving && !model.isCoreSettingSyncing)
    }

    @Test func coreFlagRollsBackRuntimeAndFileAfterAnUnconfirmedSuccessfulPatch() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let original = Data("ipv6: false\nrules: ['MATCH,DIRECT']\n".utf8)
        try original.write(to: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: original)
        let before = Data(#"{"ipv6":false}"#.utf8)
        let after = Data(#"{"ipv6":true}"#.utf8)
        TestController.reply(.http(200, before), to: "GET /configs")
        TestController.reply(.afterTargetChange(Data()) {
            // PATCH succeeded but the first read-back did not include the requested key.
            TestController.reply(.afterTargetChange(Data("{}".utf8)) {
                TestController.reply(.http(200, after), to: "GET /configs")
                TestController.reply(.afterTargetChange(Data()) {
                    TestController.reply(.http(200, before), to: "GET /configs")
                }, to: "PATCH /configs")
            }, to: "GET /configs")
        }, to: "PATCH /configs")
        await model.applyEditableCoreSetting(.ipv6, to: true)
        #expect(TestController.calls.filter { $0 == "PATCH /configs" }.count == 2)
        #expect(try Data(contentsOf: env.config) == original)
        #expect(model.settingsErrorMessage != nil && model.settingsSavedMessage == nil)
        #expect(model.lastSyncedEditableSettings?.ipv6 == false && !model.settingsIPv6)
    }

    @Test func coreFlagSaveRefusesStaleLocalConfigAndNeverWritesRemoteSettingsLocally() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        model.rememberAppliedProviderConfig(url: env.config, data: try Data(contentsOf: env.config))
        let external = Data("allow-lan: false\nrules: ['MATCH,DIRECT']\n".utf8)
        try external.write(to: env.config)
        await model.applyEditableCoreSetting(.allowLan, to: true)
        #expect(model.settingsErrorMessage != nil && !TestController.calls.contains("PATCH /configs"))
        #expect(try Data(contentsOf: env.config) == external)
        let machine = RemoteMachine(name: "Remote", host: "remote.invalid")
        model.remoteMachineStore.addMachine(machine)
        TestController.reply(.http(200, Data(#"{"allow-lan":false}"#.utf8)), to: "GET /configs")
        await model.switchToMachineTarget(.remote(machine))
        try #require(model.isRemoteTarget && model.canEditCoreFlags)
        await model.applyEditableCoreSetting(.allowLan, to: true)
        let patches = TestController.state.withLock { $0.requests.filter { $0.httpMethod == "PATCH" } }
        #expect(patches.count == 1 && patches.first?.url?.host == machine.host)
        #expect(try Data(contentsOf: env.config) == external)
    }

    @Test func manualProfileReplacementUsesNativeBooleansAndPortsWithoutStartingTun() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let old = try Data(contentsOf: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: old)
        let runtime = Data(#"{"allow-lan":true,"ipv6":false,"tcp-concurrent":false,"mixed-port":8123,"tun":{"enable":false}}"#.utf8)
        TestController.reply(.http(200, runtime), to: "GET /configs")
        let incoming = Data("allow-lan: false\nipv6: true\ntcp-concurrent: true\nmixed-port: 1111\ntun: {enable: true}\nrules: ['MATCH,DIRECT']\n".utf8)
        let result = try await model.importLocalConfig(incoming, named: env.config.lastPathComponent) { _, _, _ in .replace }
        #expect(result?.result == .applied)
        #expect(try Data(contentsOf: env.config) == incoming)
        let calls = TestController.state.withLock { $0.requests.filter { $0.httpMethod == "PUT" && $0.url?.path == "/configs" } }
        #expect(calls.count == 1)
    }

    @Test func nativePortDraftSurvivesHiddenPanelAndAnUnrelatedLogLevelEdit() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let data = Data("mixed-port: 7890 # primary\nlog-level: info\nrules: ['MATCH,DIRECT']\n".utf8)
        try data.write(to: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: data)
        let before = Data(#"{"mixed-port":7890,"log-level":"info"}"#.utf8)
        let edited = Data(#"{"mixed-port":7890,"log-level":"warning"}"#.utf8)
        let after = Data(#"{"mixed-port":8888,"log-level":"warning"}"#.utf8)
        TestController.reply(.http(200, before), to: "GET /configs")
        _ = try await model.fetchRuntimeConfigSnapshot()
        model.isPanelPresented = true
        model.settingsMixedPort = "8888"
        model.scheduleProxyPortsAutoSaveIfNeeded()
        let draft = try #require(model.controllerSession.proxyPortsAutoSaveTask)
        model.setPanelVisibility(false)
        TestController.reply(.afterTargetChange(Data()) {
            TestController.reply(.http(200, edited), to: "GET /configs")
            TestController.reply(.afterTargetChange(Data()) {
                TestController.reply(.http(200, after), to: "GET /configs")
            }, to: "PATCH /configs")
        }, to: "PATCH /configs")
        await model.applyEditableCoreSetting(.logLevel, to: "warning")
        await draft.value
        #expect(!draft.isCancelled)
        #expect(model.settingsLogLevel == "warning" && model.settingsMixedPort == "8888")
        #expect(TestController.calls.filter { $0 == "PATCH /configs" }.count == 2)
        let updated = try String(contentsOf: env.config, encoding: .utf8)
        #expect(updated == "mixed-port: 8888 # primary\nlog-level: warning\nrules: ['MATCH,DIRECT']\n")
    }

    @Test func nativeModeSubscriptionSyncRejectsSilentCaptureAndLANChanges() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let original = Data("allow-lan: false\ntun: {enable: false}\nmode: rule\nrules: ['MATCH,DIRECT']\n".utf8)
        try original.write(to: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: original)
        for changed in ["allow-lan: true", "tun: {enable: true}"] {
            let incoming = Data((changed + "\nrules: ['MATCH,DIRECT']\n").utf8)
            do {
                _ = try await model.replaceNativeConfig(at: env.config, fromSubscription: true) { incoming }
                Issue.record("Unexpected activation")
            } catch NativeCoreSettingsService.Failure.networkReview {}
            #expect(try Data(contentsOf: env.config) == original)
            #expect(TestController.calls.isEmpty)
        }
        let before = Data("allow-lan: true\nbind-address: '127.0.0.1'\nmixed-port: 7890".utf8)
        let widened = Data("allow-lan: true\nbind-address: '*'\nmixed-port: 7890".utf8)
        #expect(throws: (any Error).self) {
            try NativeCoreSettingsService.validateSubscriptionChange(from: before, to: widened)
        }
        let new = Data("mode: direct\nlog-level: warning\nmixed-port: 8888\nrules: ['MATCH,DIRECT']\n".utf8)
        TestController.reply(.http(200, Data(#"{"mode":"rule","mixed-port":7890}"#.utf8)), to: "GET /configs")
        TestController.reply(.afterTargetChange(Data()) {
            TestController.reply(.http(200, Data(#"{"mode":"direct","log-level":"warning","mixed-port":8888}"#.utf8)), to: "GET /configs")
        }, to: "PUT /configs")
        let result = try await model.replaceNativeConfig(at: env.config, fromSubscription: true) { new }
        #expect(result == .applied && model.currentMode == .direct)
        #expect(model.settingsLogLevel == "warning" && model.settingsMixedPort == "8888")
        #expect(try Data(contentsOf: env.config) == new)
    }

    @Test func nativeModeRejectionKeepsFileAndConnectionsAndAllowsNextAttempt() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let original = Data("mode: rule # comment\nrules: ['MATCH,DIRECT']\n".utf8)
        try original.write(to: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: original)
        TestController.reply(.http(200, Data(#"{"mode":"rule"}"#.utf8)), to: "GET /configs")
        TestController.reply(.http(204), to: "PATCH /configs")
        await model.switchMode(to: .global)
        #expect(model.currentMode == .rule && model.settingsErrorMessage != nil)
        #expect(!TestController.calls.contains("DELETE /connections"))
        #expect(try Data(contentsOf: env.config) == original)
        TestController.reply(.afterTargetChange(Data()) {
            TestController.reply(.http(200, Data(#"{"mode":"global"}"#.utf8)), to: "GET /configs")
        }, to: "PATCH /configs")
        await model.switchMode(to: .global)
        #expect(model.currentMode == .global && model.settingsErrorMessage == nil)
        #expect(TestController.calls.last == "DELETE /connections")
        #expect(try String(contentsOf: env.config, encoding: .utf8).hasPrefix("mode: global # comment"))
    }

    @Test func nativeTunCancellationDoesNotWriteOrTouchAnUnrestartedProcess() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let original = Data("tun: {enable: false, stack: mixed}\nrules: ['MATCH,DIRECT']\n".utf8)
        try original.write(to: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: original)
        let baseline = try #require(model.appliedProviderConfig)
        var prompts = 0, restarts = 0
        for newlyGranted in [true, false] {
            let ready = try await model.confirmTunRestartIfNeeded(granted: newlyGranted, baseline: baseline,
                confirm: { prompts += 1; return false }, restart: { restarts += 1 })
            #expect(!ready)
        }
        #expect(prompts == 2 && restarts == 0 && TestController.calls.isEmpty)
        do {
            _ = try await model.confirmTunRestartIfNeeded(granted: false, baseline: baseline,
                confirm: { true }, restart: { restarts += 1 })
            Issue.record("The original process is still running; TUN should not apply")
        } catch QuickRuleError.contextChanged {}
        #expect(restarts == 1 && TestController.calls.isEmpty)
        #expect(try Data(contentsOf: env.config) == original)
    }

    @Test func nativeTunDisableWritesNestedValueOnlyAfterVerification() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let original = Data("tun: {enable: true, stack: mixed, mtu: 1400}\nrules: ['MATCH,DIRECT']\n".utf8)
        try original.write(to: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: original)
        let before = Data(#"{"tun":{"enable":true,"stack":"Mixed"}}"#.utf8)
        let after = Data(#"{"tun":{"enable":false,"stack":"Mixed"}}"#.utf8)
        TestController.reply(.http(200, before), to: "GET /configs")
        _ = try await model.fetchRuntimeConfigSnapshot()
        TestController.reply(.afterTargetChange(Data()) {
            TestController.reply(.http(200, after), to: "GET /configs")
        }, to: "PATCH /configs")
        await model.toggleTunMode(false)
        #expect(!model.isTunEnabled && model.settingsErrorMessage == nil)
        #expect(try String(contentsOf: env.config, encoding: .utf8).hasPrefix("tun: {enable: false, stack: mixed, mtu: 1400}"))
    }

    @Test func startupIsReadOnlyAndFailedProviderListsAreNotReportedAsSuccess() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        for code in [200, 503] {
            let response = Data(#"{"providers":{"a":{"vehicleType":"HTTP"},"b":{"vehicleType":"File"}}}"#.utf8)
            TestController.reply(.http(code, response), to: "GET /providers/proxies")
            TestController.reply(.http(code, response), to: "GET /providers/rules")
            model.enqueueProviderRefresh(trigger: .restart)
            await model.controllerSession.providerRefreshTask?.value
            #expect(model.providerRefreshStatus.phase == (code == 200 ? .succeeded : .failed))
            #expect(!TestController.calls.contains(where: { $0.hasPrefix("PUT ") }))
        }
        TestController.reply(.http(200, Data(#"{"providers":{"a":{}}}"#.utf8)), to: "GET /providers/rules")
        TestController.reply(.http(200, Data(#"{"rules":[]}"#.utf8)), to: "GET /rules")
        await model.refreshRuleProviders()
        let manual = TestController.state.withLock { $0.requests.filter { $0.httpMethod == "PUT" } }
        #expect(manual.count == 1 && manual.first?.timeoutInterval == 60)
    }

    @Test func diagnosticsRefreshResolvesProviderOnlyNodeAndTreatsStaleTargetsSeparately() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let summary = Data(#"{"providers":{"unique":{"vehicleType":"HTTP","proxies":[{"name":"old"}]}}}"#.utf8)
        model.proxyProvidersDetail = try JSONDecoder().decode(ProviderSummary.self, from: summary).providers
        TestController.reply(.http(404), to: "GET /proxies/old/delay")
        TestController.reply(.http(200, Data(#"{"delay":42}"#.utf8)), to: "GET /providers/proxies/unique/old/healthcheck")
        await model.refreshProxyLatency(group: "Work", node: "old")
        #expect(TestController.calls.contains("GET /providers/proxies/unique/old/healthcheck"))
        #expect(model.proxyLatencyHistory["old"]?.last?.delay == 42 && model.apiStatus == .healthy)
        TestController.reply(.http(404), to: "GET /group/Work/delay")
        await model.refreshGroupLatency(ProxyGroup(name: "Work", all: ["old"]))
        #expect(TestController.calls.contains("GET /proxies"))
        #expect(model.apiStatus == .healthy && model.errorLogs.contains { $0.level == "warning" })
        model.configureStreamCoordinator()
        model.coreActionState = .stopping
        let count = model.errorLogs.count
        model.streamCoordinator.onDisconnect("traffic", "planned", true)
        #expect(model.errorLogs.count == count)
        model.coreActionState = .idle
        model.streamCoordinator.onDisconnect("traffic", "unexpected", true)
        #expect(model.errorLogs.first?.level == "error" && model.errorLogs.first?.message.contains("unexpected") == true)
    }

    private func waitForHeldRequest() async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while TestController.state.withLock({ $0.held == nil }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(TestController.state.withLock { $0.held != nil })
    }

    @Test func panelSafetyTargetChangePreservesDiskHistoryAndExplicitClearStillErasesIt() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let app = try #require(model.miholensLogStore)
        let core = try #require(model.mihomoLogStore)
        let machine = RemoteMachine(name: "New", host: "new.invalid")
        model.remoteMachineStore.addMachine(machine)
        model.appendLog(level: "info", message: "old-app-marker")
        model.appendMihomoLog(level: "info", message: "old-buffered-marker")
        await model.switchToMachineTarget(.remote(machine))
        #expect(model.isRemoteTarget && model.pendingMihomoLogs.isEmpty)
        #expect(!model.errorLogs.contains { $0.message.hasPrefix("old-") })
        app.flush(); core.flush()
        #expect(try String(contentsOf: app.logFileURL, encoding: .utf8).contains("old-app-marker"))
        #expect(try String(contentsOf: core.logFileURL, encoding: .utf8).contains("old-buffered-marker"))
        model.clearAllLogs()
        app.flush(); core.flush()
        #expect(try Data(contentsOf: app.logFileURL).isEmpty)
        #expect(try Data(contentsOf: core.logFileURL).isEmpty)
    }

    @Test(arguments: [false, true], [200, 500])
    func panelSafetyIgnoresOldMaintenanceResponses(geo: Bool, status: Int) async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let machine = RemoteMachine(name: "New", host: "new.invalid")
        model.remoteMachineStore.addMachine(machine)
        TestController.reply(.hold, to: geo ? "POST /upgrade/geo" : "POST /upgrade")
        let request = Task {
            if geo { await model.upgradeGeo() } else { await model.upgradeCore() }
        }
        try await waitForHeldRequest()
        await model.switchToMachineTarget(.remote(machine))
        #expect(model.isRemoteTarget && model.coreUpgradeState == .idle && model.geoUpdateState == .idle)
        // The incoming device may already be busy when the old device finally responds.
        model.version = "new-version"
        model.coreUpgradeState = .running
        model.geoUpdateState = .updating
        let count = model.errorLogs.count
        let body = Data(#"{"message":"already using latest version v99.1.2"}"#.utf8)
        TestController.releaseHeldRequest(status: status, data: body)
        await request.value
        #expect(model.coreUpgradeState == .running && model.geoUpdateState == .updating)
        #expect(model.version == "new-version" && model.errorLogs.count == count)
        #expect(model.coreUpgradeFeedbackClearTask == nil && model.geoUpdateFeedbackClearTask == nil)
    }

    @Test func panelSafetyCancelsDeferredVersionReadAtTargetChange() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let machine = RemoteMachine(name: "New", host: "new.invalid")
        model.remoteMachineStore.addMachine(machine)
        TestController.reply(.http(200, Data(#"{"status":"ok"}"#.utf8)), to: "POST /upgrade")
        await model.upgradeCore()
        let pending = try #require(model.controllerSession.coreVersionRefreshTask)
        #expect(model.coreUpgradeState == .succeeded)
        await model.switchToMachineTarget(.remote(machine))
        await pending.value
        #expect(model.isRemoteTarget && pending.isCancelled)
        #expect(model.controllerSession.coreVersionRefreshTask == nil && model.coreUpgradeFeedbackClearTask == nil)
        #expect(model.coreUpgradeState == .idle)
    }

    @Test(arguments: [false, true])
    func panelSafetyLogsFilterBeforeDisplayLimit(paused: Bool) {
        let vm = LogsViewModel()
        let recent = (0..<120).map { AppErrorLogEntry(source: .mihomo, level: "INFO", message: "record \($0)") }
        let older = AppErrorLogEntry(source: .miholens, level: "ERROR", message: "older record")
        let snapshot = recent + [older]
        if paused { vm.togglePause(currentLogs: snapshot) }
        func update() {
            vm.updateVisibleLogs(from: paused ? [] : snapshot, searchTextContent: { $0.message },
                                 normalizedLevel: { $0 }, levelFilter: { $0 == "ERROR" ? .error : .info })
        }
        vm.searchText = "record"
        update()
        #expect(vm.matchingLogs.count == 121 && vm.visibleLogs == recent)
        vm.selectedSources = [.miholens]
        vm.selectedLevels = [.error]
        vm.searchText = "  OLDER  "
        update()
        #expect(vm.visibleLogs == [older] && vm.matchingLogs == [older])
        vm.selectedLevels = [.info]
        update()
        #expect(vm.matchingLogs.isEmpty)
        vm.resetFilters()
        update()
        #expect(vm.matchingLogs == snapshot && vm.visibleLogs.count == 120)
    }

    @Test(arguments: [false, true])
    func providerLoopStopsAtTargetChange(rulesOnly: Bool) async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let machine = RemoteMachine(name: "New", host: "new.invalid")
        model.remoteMachineStore.addMachine(machine)
        let providers = Data(#"{"providers":{"a":{},"b":{}}}"#.utf8)
        TestController.reply(.http(200, providers), to: "GET /providers/proxies")
        TestController.reply(.http(200, providers), to: "GET /providers/rules")
        let first = rulesOnly ? "PUT /providers/rules/a" : "GET /providers/proxies"
        TestController.reply(.hold, to: first)
        let refresh: Task<Void, Never>
        if rulesOnly {
            refresh = Task { await model.refreshRuleProviders() }
        } else {
            model.enqueueProviderRefresh(trigger: .start)
            refresh = try #require(model.controllerSession.providerRefreshTask)
        }
        try await waitForHeldRequest()
        await model.switchToMachineTarget(.remote(machine))
        TestController.releaseHeldRequest()
        await refresh.value
        #expect(model.isRemoteTarget && model.controllerSession.providerRefreshTask == nil && !model.isRuleProvidersRefreshing)
        #expect(TestController.calls.filter { $0.hasPrefix("PUT") } == (rulesOnly ? [first] : []))
        let remote = TestController.state.withLock { $0.requests.filter { $0.url?.host == machine.host } }
        #expect(!remote.isEmpty && remote.allSatisfy { $0.httpMethod == "GET" && $0.url?.path.hasPrefix("/providers") == false })
    }

    @Test(arguments: [false, true])
    func returningToStoppedLocalRestoresOnlyLocalState(persisted: Bool) async throws {
        let env = try environment(core: RuleTestCore())
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let source = try String(contentsOf: env.config, encoding: .utf8)
        try Data(("mixed-port: 8123\n" + source).utf8).write(to: env.config)
        model.refreshNativeRuleDocument()
        let local = model.currentEditableSettingsSnapshot()
        if persisted { model.persistEditableSettingsSnapshot() }
        let machine = RemoteMachine(name: "Remote", host: "remote.invalid", secret: "remote-only")
        model.remoteMachineStore.addMachine(machine)
        let config = Data(#"{"mixed-port":9999,"allow-lan":true,"mode":"global","log-level":"debug"}"#.utf8)
        TestController.reply(.http(200, config), to: "GET /configs")
        await model.switchToMachineTarget(.remote(machine))
        try #require(model.isRemoteTarget && model.settingsMixedPort == "9999")
        let calls = TestController.calls
        await model.switchToMachineTarget(.local)
        #expect(TestController.calls == calls)
        #expect(model.statusText == "Stopped" && model.apiStatus == .unknown)
        #expect(model.currentEditableSettingsSnapshot() == local && model.mixedPort == 0)
        #expect(model.loadPersistedEditableSettingsSnapshot() == (persisted ? local : nil))
        #expect(model.lastSyncedEditableSettings == nil)
        #expect(model.displayedRuleItems.count == 3 && model.acquisition.mediumFrequencyTask == nil)
        model.scheduleProxyPortsAutoSaveIfNeeded()
        #expect(!model.canEditControllerSettings && model.controllerSession.proxyPortsAutoSaveTask == nil)
    }

    @Test func returningToRunningLocalReadsCurrentSettingsWithoutReplayingDefaults() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        try Data("external-controller: 127.0.0.1:1\nsecret: local-test\nrules: [MATCH]\n".utf8).write(to: env.config)
        model.settingsMixedPort = "8123"
        model.persistEditableSettingsSnapshot()
        let machine = RemoteMachine(name: "Remote", host: "remote.invalid", secret: "remote-test")
        model.remoteMachineStore.addMachine(machine)
        model.isPanelPresented = true
        await model.switchToMachineTarget(.remote(machine))
        TestController.reply(.http(200, Data(#"{"mixed-port":8765}"#.utf8)), to: "GET /configs")
        await model.switchToMachineTarget(.local)
        let requests = TestController.state.withLock { $0.requests.filter { $0.url?.host == "127.0.0.1" } }
        #expect(requests.contains { $0.url?.path == "/configs" })
        #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer local-test" })
        #expect(model.settingsMixedPort == "8765" && model.loadPersistedEditableSettingsSnapshot()?.mixedPort == "8765")
        #expect(model.apiStatus == .healthy && model.acquisition.mediumFrequencyTask != nil && model.webSocketTask(for: .connections) != nil)
    }

    @Test func localCrashDuringRemoteSessionPreservesTunIntentAndDropsRemoteSecret() async throws {
        let env = try environment(core: RuleTestCore())
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        model.isTunEnabled = true
        let machine = RemoteMachine(name: "Remote", host: "remote.invalid", secret: "remote-only")
        model.remoteMachineStore.addMachine(machine)
        await model.switchToMachineTarget(.remote(machine))
        await model.handleLocalCoreTermination(code: 1)
        try Data([0xff]).write(to: env.config)
        await model.switchToMachineTarget(.local)
        #expect(model.controllerSecret == nil && model.apiClient?.secret == nil)
        #expect(!model.isTunEnabled && model.pendingCoreFeatureRecoveryState?.tunEnabled == true)
        #expect(TestController.state.withLock { $0.requests.allSatisfy { $0.url?.host == machine.host } })
    }

    @Test(arguments: [false, true])
    func selectionProbeSurvivesManagerDismissalButStopsOnQuit(quit: Bool) async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let machine = RemoteMachine(name: "Remote", host: "remote.invalid")
        model.remoteMachineStore.addMachine(machine)
        TestController.reply(.hold, to: "GET /version")
        let selection = Task { await model.switchToMachineTarget(.remote(machine)) }
        try await waitForHeldRequest()
        TestController.reply(.http(200, Data(#"{"version":"new"}"#.utf8)), to: "GET /version")
        model.remoteMachineStore.checkAllConnectivity()
        model.remoteMachineStore.stopPeriodicConnectivityChecks()
        if quit { model.cancelOwnedTasks() }
        TestController.releaseHeldRequest(status: 200)
        await selection.value
        #expect(model.isRemoteTarget == !quit)
        #expect(TestController.calls.contains("GET /configs") == !quit)
    }

    @Test func supersededSelectionCannotBindAfterNewerSelectionFails() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let first = RemoteMachine(name: "First", host: "first.invalid")
        let second = RemoteMachine(name: "Second", host: "second.invalid")
        model.remoteMachineStore.addMachine(first)
        model.remoteMachineStore.addMachine(second)
        TestController.reply(.hold, to: "GET /version")
        let selection = Task { await model.switchToMachineTarget(.remote(first)) }
        try await waitForHeldRequest()
        TestController.reply(.offline, to: "GET /version")
        await model.switchToMachineTarget(.remote(second))
        TestController.releaseHeldRequest(status: 200)
        await selection.value
        #expect(!model.isRemoteTarget && !TestController.calls.contains("GET /configs"))
    }

    @Test(arguments: [204, 500])
    func lateProviderResultDoesNotFinishNewMachinesUpdate(status: Int) async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let machine = RemoteMachine(name: "Remote", host: "remote.invalid")
        model.remoteMachineStore.addMachine(machine)
        TestController.reply(.hold, to: "PUT /providers/proxies/shared")
        let update = Task { await model.updateProxyProvider(name: "shared") }
        try await waitForHeldRequest()
        await model.switchToMachineTarget(.remote(machine))
        model.providerUpdating.insert("shared")
        let logs = model.errorLogs
        TestController.releaseHeldRequest(status: status)
        await update.value
        #expect(model.providerUpdating.contains("shared"))
        #expect(model.errorLogs == logs)
    }

    @Test func lateModeSwitchDoesNotBlockOrFinishNewMachinesSwitch() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let machine = RemoteMachine(name: "Remote", host: "remote.invalid")
        model.remoteMachineStore.addMachine(machine)
        TestController.reply(.hold, to: "PATCH /configs")
        let origin = RemoteMachine(name: "Origin", host: "origin.invalid")
        model.remoteMachineStore.addMachine(origin)
        model.remoteMachineStore.selectTarget(.remote(origin))
        let change = Task { await model.switchMode(to: .global) }
        try await waitForHeldRequest()
        await model.switchToMachineTarget(.remote(machine))
        #expect(!model.modeSwitchInFlight)
        model.modeSwitchInFlight = true
        TestController.releaseHeldRequest(status: 500)
        await change.value
        #expect(model.modeSwitchInFlight && model.currentMode == .rule)
    }

    @Test func oldConnectionCloseCannotReopenStreamOnStoppedLocalCore() async throws {
        let env = try environment(core: RuleTestCore())
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let machine = RemoteMachine(name: "Remote", host: "remote.invalid")
        model.remoteMachineStore.addMachine(machine)
        model.isPanelPresented = true
        await model.switchToMachineTarget(.remote(machine))
        TestController.reply(.hold, to: "DELETE /connections/old")
        let close = Task { await model.closeConnection(id: "old") }
        try await waitForHeldRequest()
        await model.switchToMachineTarget(.local)
        let logs = model.errorLogs
        TestController.releaseHeldRequest()
        #expect(await close.value == false)
        #expect(model.webSocketTask(for: .connections) == nil && model.errorLogs == logs)
    }

    @Test(arguments: [false, true])
    func lateLatencyResultPreservesNewMachinesActivity(group: Bool) async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let machine = RemoteMachine(name: "Remote", host: "remote.invalid")
        model.remoteMachineStore.addMachine(machine)
        TestController.reply(.hold, to: group ? "GET /group/Work/delay" : "GET /proxies/node/delay")
        let measurement = Task {
            if group {
                await model.refreshGroupLatency(ProxyGroup(name: "Work", all: ["node"]))
            } else {
                await model.refreshProxyLatency(group: "Work", node: "node")
            }
        }
        try await waitForHeldRequest()
        await model.switchToMachineTarget(.remote(machine))
        model.groupLatencyLoading.insert("Work")
        model.proxyLatencyTesting.insert(ProxyLatencyTestKey(group: "Work", node: "node"))
        TestController.releaseHeldRequest(status: 504)
        await measurement.value
        #expect(model.groupLatencyLoading.contains("Work") && model.isProxyLatencyTesting(group: "Work", node: "node"))
    }

    @Test func changingTargetCancelsPendingLocalWrites() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let machine = RemoteMachine(name: "New", host: "new.invalid")
        model.remoteMachineStore.addMachine(machine)
        model.controllerSession.startupRefreshTask = Task { try? await Task.sleep(for: .seconds(5)) }
        let startup = try #require(model.controllerSession.startupRefreshTask)
        model.scheduleProxyPortsAutoSaveIfNeeded()
        let ports = try #require(model.controllerSession.proxyPortsAutoSaveTask)
        await model.switchToMachineTarget(.remote(machine))
        await ports.value
        #expect(model.isRemoteTarget && startup.isCancelled && ports.isCancelled)
        #expect(!TestController.calls.contains("PATCH /configs"))
    }

    @Test func activeMachineEditRebindsTransportAndReportsUnreachableAddress() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        var machine = RemoteMachine(name: "Old", host: "old.invalid")
        model.remoteMachineStore.addMachine(machine)
        model.isPanelPresented = true
        await model.switchToMachineTarget(.remote(machine))
        let initial = model.controllerSessionID
        let stream = try #require(model.webSocketTask(for: .connections))
        machine.name = "New"
        model.remoteMachineStore.machineStatuses[machine.id] = .failed(reason: "Stale timeout")
        #expect(await model.saveRemoteMachine(machine) == .saved)
        #expect(model.controllerSessionID == initial)
        machine.host = "new.invalid"
        machine.port = 9443
        machine.useHTTPS = true
        machine.secret = "test-only"
        #expect(await model.saveRemoteMachine(machine) == .saved)
        #expect(model.controllerSessionID != initial && model.controller == machine.controllerAddress)
        #expect(model.apiClient?.secret == machine.secret && model.controllerSecret == machine.secret)
        let replacement = try #require(model.webSocketTask(for: .connections))
        #expect(replacement !== stream && model.acquisition.mediumFrequencyTask != nil)
        let requests = TestController.state.withLock { $0.requests }
        #expect(requests.contains { $0.url?.absoluteString == "https://new.invalid:9443/configs" &&
            $0.value(forHTTPHeaderField: "Authorization") == "Bearer test-only" })
        machine.host = "unreachable.invalid"
        TestController.reply(.offline, to: "GET /configs")
        TestController.reply(.offline, to: "GET /version")
        let failedResult = await model.saveRemoteMachine(machine)
        guard case .rebindFailed = failedResult else {
            Issue.record("Expected rebindFailed, got \(failedResult)")
            return
        }
        #expect(model.apiStatus == .failed && model.apiClient?.controller == machine.controllerAddress)
        #expect(!model.remoteMachineStore.statusFor(machine.id).isConnected)
        let failedSession = model.controllerSessionID
        TestController.reply(.http(200, Data(#"{"version":"restored"}"#.utf8)), to: "GET /version")
        TestController.reply(.http(200, Data("{}".utf8)), to: "GET /configs")
        #expect(await model.saveRemoteMachine(machine) == .saved)
        #expect(model.controllerSessionID != failedSession && model.apiStatus == .healthy)
        #expect(model.remoteMachineStore.statusFor(machine.id).isConnected)
    }

    @Test(arguments: [false, true])
    func restartOnlyRestoresProxyWhenStillAvailable(takenOver: Bool) async throws {
        let proxy = SimulatedProxy()
        let env = try environment(systemProxy: proxy)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let ports = AppViewModel.resolveSystemProxyPorts(mixedPort: 7890, httpPort: nil, socksPort: nil)
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: ports)
        await model.stopCore()
        if takenOver { try await proxy.enable(host: "company.invalid", ports: ports) }
        TestController.reply(.http(200, Data(#"{"mixed-port":7890}"#.utf8)), to: "GET /configs")
        await model.restoreCoreFeaturesAfterStartupIfNeeded()
        #expect(proxy.snapshot.host == (takenOver ? "company.invalid" : "127.0.0.1"))
        #expect(proxy.snapshot.current == ports)
        #expect((model.managedProxyTarget == nil) == takenOver)
        #expect(model.pendingCoreFeatureRecoveryState == nil)
        model.shutdownForTermination()
        #expect((proxy.snapshot.current != nil) == takenOver)
    }

    @Test func failedRemoteBindingDiscardsSettingsAndAllowsRetryAfterOtherRefreshes() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let machine = RemoteMachine(name: "Remote", host: "remote.invalid")
        model.remoteMachineStore.addMachine(machine)
        model.settingsMixedPort = "12345"
        model.mixedPort = 12345
        model.isTunEnabled = true
        TestController.reply(.offline, to: "GET /configs")
        await model.switchToMachineTarget(.remote(machine))
        let failedSession = model.controllerSessionID
        #expect(!model.isRuntimeRunning && !model.isTunEnabled && !model.isTunToggleEnabled)
        #expect(model.mixedPort == 0 && model.settingsMixedPort != "12345")
        model.scheduleProxyPortsAutoSaveIfNeeded()
        #expect(model.controllerSession.proxyPortsAutoSaveTask == nil)
        await model.applyProxyPorts(autoSaved: true)
        #expect(!TestController.calls.contains("PATCH /configs"))
        await model.runRefresh {}
        #expect(model.apiStatus == .failed)
        TestController.reply(.http(200, Data(#"{"mixed-port":8888}"#.utf8)), to: "GET /configs")
        #expect(await model.saveRemoteMachine(machine) == .saved)
        #expect(model.controllerSessionID != failedSession && model.isRuntimeRunning && model.isTunToggleEnabled)
        #expect(model.settingsMixedPort == "8888" && model.controllerSession.proxyPortsAutoSaveTask == nil)
    }

    @Test func machineChangeBlockedDuringCoreSettingsAndTunOperations() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let machine = RemoteMachine(name: "New", host: "new.invalid")
        model.remoteMachineStore.addMachine(machine)
        let session = model.controllerSessionID
        model.coreActionState = .starting
        await model.switchToMachineTarget(.remote(machine))
        model.coreActionState = .idle
        model.settingsSyncingKey = "ports"
        await model.switchToMachineTarget(.remote(machine))
        model.settingsSyncingKey = nil
        model.isTunSyncing = true
        await model.switchToMachineTarget(.remote(machine))
        #expect(model.controllerSessionID == session && TestController.calls.isEmpty)
    }

    @Test func terminalCommandUsesOnlyAvailableProtocols() {
        func command(mixed: Int? = nil, http: Int? = nil, socks: Int? = nil, host: String = "127.0.0.1") -> String? {
            let ports = AppViewModel.resolveSystemProxyPorts(mixedPort: mixed, httpPort: http, socksPort: socks)
            return AppViewModel.terminalProxyCommand(host: host, ports: ports)
        }
        #expect(command(mixed: 7890, http: 8080, socks: 1080) ==
            "export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890 all_proxy=socks5://127.0.0.1:7890")
        #expect(command(http: 8080) == "export https_proxy=http://127.0.0.1:8080 http_proxy=http://127.0.0.1:8080")
        #expect(command(socks: 1080) == "export all_proxy=socks5://127.0.0.1:1080")
        #expect(command(mixed: 0, http: -1, socks: 65536) == nil)
        #expect(command(http: 8080, host: " ") == nil)
        for host in ["2001:db8::1", "[2001:db8::1]"] {
            #expect(command(http: 8080, socks: 1080, host: host) ==
                "export https_proxy=http://[2001:db8::1]:8080 http_proxy=http://[2001:db8::1]:8080 all_proxy=socks5://[2001:db8::1]:1080")
        }
    }

    @Test func managedCommandUsesRemoteHostAndRuntimePort() throws {
        let env = try environment()
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        let remote = RemoteMachine(name: "Remote", host: "proxy.example.org", port: 9443, useHTTPS: true)
        model.remoteMachineStore.addMachine(remote)
        model.remoteMachineStore.selectTarget(.remote(remote))
        model.controller = remote.controllerAddress
        model.mixedPort = 0
        model.port = 0
        model.socksPort = 1080
        let command = AppViewModel.terminalProxyCommand(host: model.managedEndpointProxyCommandHostDisplay(),
                                                       ports: model.currentSystemProxyPortsFromState())
        #expect(command == "export all_proxy=socks5://proxy.example.org:1080")
    }

    @Test func stoppedLocalCoreDoesNotSchedulePolling() async throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        model.controller = "127.0.0.1:1"
        model.isLatestAppReleaseCheckInFlight = true
        model.setPanelVisibility(true)
        model.startPolling()
        await Task.yield()
        #expect(model.acquisition.mediumFrequencyTask == nil && model.acquisition.lowFrequencyTask == nil)
        #expect(model.streamCoordinator.streamWebSocketTasks.isEmpty)
    }

    @Test func openingProxyPanelFetchesEachEndpointOnce() async throws {
        let env = try environment()
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        model.isLatestAppReleaseCheckInFlight = true
        model.activeMenuTab = .proxy
        TestController.reply(.http(200, Data(#"{"providers":{}}"#.utf8)), to: "GET /providers/rules")
        TestController.reply(.http(200, Data(#"{"rules":[{"type":"MATCH","proxy":"DIRECT"}]}"#.utf8)), to: "GET /rules")

        model.setPanelVisibility(true)
        #expect(model.acquisition.mediumFrequencyTask != nil && model.acquisition.lowFrequencyTask != nil)
        #expect(Set(model.streamCoordinator.streamWebSocketTasks.keys) == ["connections", "memory", "traffic"])
        await model.acquisition.activatedTabTask?.value
        let firstOpen = TestController.calls
        #expect(firstOpen.sorted() == ["GET /configs", "GET /providers/proxies", "GET /proxies", "GET /version"])
        #expect(model.version == "test" && model.ruleItems.isEmpty)

        model.setPanelVisibility(false)
        #expect(model.acquisition.mediumFrequencyTask == nil && model.acquisition.lowFrequencyTask == nil)
        #expect(model.acquisition.activatedTabTask == nil)
        model.setPanelVisibility(true)
        await model.acquisition.activatedTabTask?.value
        let reopened = Array(TestController.calls.dropFirst(firstOpen.count))
        #expect(reopened.sorted() == ["GET /configs", "GET /providers/proxies", "GET /proxies"])

        model.setActiveMenuTab(.rules)
        await model.acquisition.activatedTabTask?.value
        let rulesTab = TestController.calls.dropFirst(firstOpen.count + reopened.count)
        #expect(rulesTab.sorted() == ["GET /providers/rules", "GET /rules"])
        #expect(model.ruleItems.count == 1)

        model.setPanelVisibility(false)
        model.setActiveMenuTab(.proxy)
        #expect(model.acquisition.activatedTabTask == nil)
    }

    @Test func periodicProviderReadsAreSeparatedFromFastNodeRefresh() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        model.activeMenuTab = .proxy
        model.isPanelPresented = true
        let initial = Data(#"{"providers":{"Fixture":{"name":"Fixture","vehicleType":"HTTP","proxies":[{"name":"Provider node","type":"Trojan"}]}}}"#.utf8)
        let updated = Data(#"{"providers":{"Fixture":{"name":"Fixture","vehicleType":"HTTP","proxies":[{"name":"Provider node","type":"SS"}]}}}"#.utf8)
        TestController.reply(.http(200, initial), to: "GET /providers/proxies")
        await model.refreshFromAPI(includeSlowCalls: true)
        #expect(TestController.calls.filter { $0 == "GET /providers/proxies" }.count == 1)
        #expect(model.proxyNodeTypes["Provider node"] == "Trojan")

        TestController.reply(.http(200, updated), to: "GET /providers/proxies")
        let earlier = TestController.calls.count
        await model.refreshMediumFrequency(includeProxyProviderMetadata: false)
        #expect(TestController.calls.dropFirst(earlier).sorted() == ["GET /configs", "GET /proxies"])
        #expect(model.proxyNodeTypes["Provider node"] == "Trojan")

        let later = TestController.calls.count
        await model.refreshLowFrequency()
        #expect(Array(TestController.calls.dropFirst(later)) == ["GET /providers/proxies"])
        await model.refreshMediumFrequency(includeProxyProviderMetadata: false)
        #expect(model.proxyNodeTypes["Provider node"] == "SS")

        model.setPanelVisibility(false)
        #expect(model.controllerSession.proxyProviderMetadata == nil)
        let afterClose = TestController.calls.count
        await model.refreshLowFrequency()
        #expect(TestController.calls.count == afterClose)
    }

    @Test func closingRulesPanelCancelsItsInFlightRefresh() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        model.isLatestAppReleaseCheckInFlight = true
        model.activeMenuTab = .rules
        TestController.reply(.http(200, Data(#"{"providers":{}}"#.utf8)), to: "GET /providers/rules")
        TestController.reply(.hold, to: "GET /rules")

        model.setPanelVisibility(true)
        let activation = try #require(model.acquisition.activatedTabTask)
        let deadline = ContinuousClock.now + .seconds(2)
        while !TestController.state.withLock({ $0.held != nil }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(TestController.state.withLock { $0.held != nil })
        model.setPanelVisibility(false)
        await activation.value
        #expect(activation.isCancelled && model.acquisition.activatedTabTask == nil)
        #expect(model.ruleItems.isEmpty)
        #expect(!TestController.calls.contains("GET /providers/proxies"))

        TestController.reply(.http(200, Data(#"{"rules":[{"type":"MATCH","proxy":"DIRECT"}]}"#.utf8)), to: "GET /rules")
        model.setPanelVisibility(true)
        await model.acquisition.activatedTabTask?.value
        #expect(model.ruleItems.count == 1)
    }

    @Test func delayedVersionDoesNotDelayNodeAndSettingsPresentation() async throws {
        let env = try environment()
        let model = env.model
        defer {
            model.cancelOwnedTasks()
            env.clean()
        }
        model.isLatestAppReleaseCheckInFlight = true
        model.activeMenuTab = .proxy
        model.apiStatus = .unknown
        TestController.reply(.hold, to: "GET /version")
        TestController.reply(.http(200, Data(#"{"ipv6":true}"#.utf8)), to: "GET /configs")
        TestController.reply(.http(200, Data(#"{"proxies":{"Test Group":{"name":"Test Group","type":"Selector","now":"DIRECT","all":["DIRECT"]}}}"#.utf8)),
                             to: "GET /proxies")

        model.setPanelVisibility(true)
        let deadline = ContinuousClock.now + .seconds(2)
        while (!model.settingsIPv6 || model.proxyGroups.isEmpty
                || !TestController.state.withLock({ $0.held != nil })) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.settingsIPv6)
        #expect(model.proxyGroups.first?.name == "Test Group")
        #expect(model.apiStatus == .healthy)
        #expect(model.version == "-")
        try #require(TestController.state.withLock { $0.held != nil })
        TestController.releaseHeldRequest(status: 200, data: Data(#"{"version":"checked"}"#.utf8))
        await model.acquisition.activatedTabTask?.value
        #expect(model.version == "checked")
    }

    @Test func coreVersionChecksExpireAndScopeToControllerSession() async throws {
        let env = try environment()
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        let versionRequests = { TestController.calls.filter { $0 == "GET /version" }.count }
        await model.refreshFromAPI(includeSlowCalls: false)
        #expect(model.version == "test" && versionRequests() == 1)

        TestController.reply(.http(200, Data(#"{"version":"changed"}"#.utf8)), to: "GET /version")
        await model.refreshFromAPI(includeSlowCalls: false)
        #expect(model.version == "test" && versionRequests() == 1)
        model.controllerSession.coreVersionRead?.nextCheck = ContinuousClock.now - .seconds(1)
        await model.refreshFromAPI(includeSlowCalls: false)
        #expect(model.version == "changed" && versionRequests() == 2)

        TestController.reply(.http(200, Data(#"{"version":"manual"}"#.utf8)), to: "GET /version")
        await model.refreshFromAPI(includeSlowCalls: true, forceVersionCheck: true)
        #expect(model.version == "manual" && versionRequests() == 3)

        model.invalidateControllerSession()
        TestController.reply(.http(200, Data(#"{"version":"new-process"}"#.utf8)), to: "GET /version")
        await model.refreshFromAPI(includeSlowCalls: false)
        #expect(model.version == "new-process" && versionRequests() == 4)

        let remote = RemoteMachine(name: "Fixture", host: "127.0.0.1", port: 2)
        model.cancelPolling()
        model.invalidateControllerSession()
        model.remoteMachineStore.addMachine(remote)
        model.remoteMachineStore.selectTarget(.remote(remote))
        model.controller = remote.controllerAddress
        model.lastSyncedEditableSettings = nil
        TestController.reply(.http(200, Data(#"{"version":"new-target"}"#.utf8)), to: "GET /version")
        await model.refreshFromAPI(includeSlowCalls: false)
        #expect(model.version == "new-target" && versionRequests() == 5)
        #expect(model.remoteMachineStore.machineStatuses[remote.id] == .connected(version: "new-target"))
    }

    @Test func supersededCoreVersionDoesNotOverwriteTheNewController() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        TestController.reply(.afterTargetChange(Data(#"{"version":"old-controller"}"#.utf8), {
            model.cancelPolling()
            model.invalidateControllerSession()
            model.controller = "127.0.0.1:2"
            model.ensureAPIClient()
        }), to: "GET /version")
        await model.refreshFromAPI(includeSlowCalls: false)
        #expect(model.version == "-")
        TestController.reply(.http(200, Data(#"{"version":"other-controller"}"#.utf8)), to: "GET /version")
        await model.refreshFromAPI(includeSlowCalls: false)
        #expect(model.version == "other-controller")
    }

    @Test func automaticAppReleaseChecksBackOffButManualChecksDoNot() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let release = try JSONDecoder().decode(AppReleaseInfo.self, from:
            Data(#"{"tag_name":"v9.0.0","html_url":"https://example.invalid/releases/9","draft":false,"prerelease":false}"#.utf8))
        let start = ContinuousClock.now
        var calls = 0
        let success: (String) async throws -> AppReleaseInfo = { _ in
            calls += 1
            return release
        }
        let failure: (String) async throws -> AppReleaseInfo = { _ in
            calls += 1
            throw URLError(.notConnectedToInternet)
        }

        await model.refreshLatestAppRelease(force: false, now: start, fetch: success)
        await model.refreshLatestAppRelease(force: false, now: start + .seconds(1), fetch: success)
        await model.refreshLatestAppRelease(force: false, now: start + .seconds(6 * 60 * 60 - 1), fetch: success)
        #expect(calls == 1 && model.availableAppUpdate == release)
        let afterSuccess = start + .seconds(6 * 60 * 60)
        await model.refreshLatestAppRelease(force: false, now: afterSuccess, fetch: failure)
        await model.refreshLatestAppRelease(force: false, now: afterSuccess + .seconds(299), fetch: success)
        #expect(calls == 2 && model.availableAppUpdate == release)
        await model.refreshLatestAppRelease(force: false, now: afterSuccess + .seconds(300), fetch: success)
        #expect(calls == 3)
        await model.refreshLatestAppRelease(now: afterSuccess + .seconds(301), fetch: success)
        #expect(calls == 4)
    }

    @Test func networkBounceRestoresOnlyRequiredPolling() async throws {
        let env = try environment()
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        model.isPanelPresented = true
        model.startPolling()
        model.lifecycle.writer = .rules
        model.handleNetworkReachabilityStatus(.offline)
        let deadline = ContinuousClock.now + .seconds(2)
        while !model.shouldResumeCoreAfterNetworkRecovery && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.shouldResumeCoreAfterNetworkRecovery)
        #expect(model.acquisition.mediumFrequencyTask != nil)
        model.cancelPolling()
        model.lifecycle.writer = nil
        model.handleNetworkReachabilityStatus(.online)
        await model.networkAutoStartTask?.value
        #expect(!model.shouldResumeCoreAfterNetworkRecovery)
        #expect(model.acquisition.mediumFrequencyTask != nil && model.acquisition.lowFrequencyTask != nil)
        #expect(model.webSocketTask(for: .connections) != nil)
        #expect(model.webSocketTask(for: .logs) == nil)
        model.handleNetworkReachabilityStatus(.offline)
        model.handleNetworkReachabilityStatus(.online)
        await model.networkAutoStartTask?.value
        #expect(model.acquisition.mediumFrequencyTask != nil)
    }

    @Test func cancelledAndSupersededRefreshPreserveHealthAndError() async throws {
        let env = try environment()
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        model.apiStatus = .unknown
        model.lastAPIRefreshErrorFingerprint = "prior"
        await model.runRefresh { throw CancellationError() }
        #expect(model.apiStatus == .unknown)
        await model.runRefresh { throw URLError(.cancelled) }
        #expect(model.apiStatus == .unknown)
        await model.runRefresh { model.cancelPolling() }
        #expect(model.apiStatus == .unknown)
        await model.runRefresh {
            model.cancelPolling()
            throw URLError(.timedOut)
        }
        #expect(model.apiStatus == .unknown && model.lastAPIRefreshErrorFingerprint == "prior")
        await model.runRefresh { throw URLError(.timedOut) }
        #expect(model.apiStatus == .degraded)
        await model.runRefresh {}
        #expect(model.apiStatus == .healthy && model.lastAPIRefreshErrorFingerprint == nil)
    }

    private func connection(_ id: String, chains: [String] = [], host: String? = nil, process: String? = nil,
                            network: String = "tcp", upload: Int64 = 0) -> ConnectionSummary {
        ConnectionSummary(id: id, upload: upload, download: nil, start: nil, rule: nil, rulePayload: nil, chains: chains,
                          metadata: ConnectionMetadata(network: network, sourceIP: nil, destinationIP: nil, host: host, process: process))
    }

    private func selectionReply(group: String = "Work", now: String = "new", fixed: String = "") throws {
        let proxy: [String: Any] = ["name": group, "type": "URLTest", "all": ["old", "new"],
                                     "now": now, "fixed": fixed]
        let data = try JSONSerialization.data(withJSONObject: ["proxies": [group: proxy]])
        TestController.reply(.http(200, data), to: "GET /proxies")
    }

    @Test func unavailableSelectionAndUnpinDoNotDisconnectUnchangedMember() async throws {
        let env = try environment()
        defer { env.clean() }
        let model = env.model
        model.proxyGroups = [ProxyGroup(name: "Work", type: "URLTest", now: "old", all: ["old", "new"])]
        model.connectionsStore.applySnapshot([connection("keep", chains: ["old", "Work"])])
        try selectionReply(now: "old", fixed: "new")
        await model.switchProxy(group: "Work", target: "new")
        #expect(model.proxyGroups.first?.fixed == "new")
        try selectionReply(now: "old")
        #expect(await model.restoreAutomaticSelection(group: "Work"))
        #expect(model.proxyGroups.first?.fixed == nil)
        #expect(model.proxyGroups.first?.reportsFixed == true)
        #expect(TestController.calls == ["PUT /proxies/Work", "GET /proxies", "DELETE /proxies/Work", "GET /proxies"])
        #expect(!(await model.restoreAutomaticSelection(group: "Work")))
    }

    @Test func selectorUsesCompleteLiveSnapshotAndIgnoresIndividualCloseFailures() async throws {
        let env = try environment()
        defer { env.clean() }
        let model = env.model
        let group = "组/A 100%"
        model.proxyGroups = [ProxyGroup(name: group, now: "old", all: ["old", "new"])]
        try selectionReply(group: group)
        let direct = (0..<125).map { connection("direct-\($0)", chains: ["DIRECT"]) }
        model.connectionsStore.applySnapshot(direct + [
            connection("other", chains: ["old", group + "2"]), connection("no-chain"),
            connection("expired", chains: ["old", group]), connection("live", chains: ["old", "nested", group]),
        ])
        TestController.reply(.http(404), to: "DELETE /connections/expired")
        await model.switchProxy(group: group, target: "new")
        let calls = TestController.calls
        #expect(calls.first == "PUT /proxies/%E7%BB%84%2FA%20100%25")
        #expect(calls.filter { $0.hasPrefix("DELETE ") }.sorted() == ["DELETE /connections/expired", "DELETE /connections/live"])
        #expect(!calls.contains("GET /connections"))
        #expect(calls.contains("GET /proxies"))
        #expect(model.errorLogs.allSatisfy { $0.level != "error" })
    }

    @Test(arguments: [false, true])
    func selectorFetchesOneSnapshotWhenStreamIsEmptyOrStale(stale: Bool) async throws {
        let env = try environment()
        defer { env.clean() }
        let model = env.model
        env.model.proxyGroups = [ProxyGroup(name: "Work", now: "old", all: ["old", "new"])]
        try selectionReply()
        model.connectionsStore.applySnapshot(stale ? [connection("stale", chains: ["Work"])] : [])
        if stale { model.cancelStream(.connections) }
        let fresh = [connection("fresh", chains: ["Work"]), connection("other", chains: ["Working"])]
        TestController.reply(.http(200, try JSONEncoder().encode(["connections": fresh])), to: "GET /connections")
        await model.switchProxy(group: "Work", target: "new")
        let calls = TestController.calls
        #expect(calls == ["GET /connections", "PUT /proxies/Work", "GET /proxies", "DELETE /connections/fresh"])
        #expect(calls.filter { $0 == "GET /connections" }.count == 1)
        #expect(calls.filter { $0.hasPrefix("DELETE ") }.count == 1)
    }

    @Test func snapshotFailureLeavesSwitchSuccessfulAndDoesNotRetry() async throws {
        let env = try environment()
        defer { env.clean() }
        env.model.proxyGroups = [ProxyGroup(name: "Work", now: "old", all: ["old", "new"])]
        try selectionReply()
        TestController.reply(.offline, to: "GET /connections")
        await env.model.switchProxy(group: "Work", target: "new")
        #expect(TestController.calls.filter { $0 == "GET /connections" }.count == 1)
        #expect(!TestController.calls.contains { $0.hasPrefix("DELETE ") })
        #expect(TestController.calls.contains("GET /proxies"))
        #expect(env.model.errorLogs.allSatisfy { $0.level != "error" })
    }

    @Test func targetChangeDuringSnapshotReadDiscardsPendingDisconnects() async throws {
        let env = try environment()
        defer { env.clean() }
        let model = env.model
        env.model.proxyGroups = [ProxyGroup(name: "Work", now: "old", all: ["old", "new"])]
        try selectionReply()
        let previousClient = try model.clientOrThrow()
        let snapshot = try JSONEncoder().encode(["connections": [connection("same-id", chains: ["Work"])]])
        TestController.reply(.afterTargetChange(snapshot) {
            model.clearProxyPresentation()
            model.controllerSecret = "new-test-target"
            model.ensureAPIClient()
        }, to: "GET /connections")
        await model.switchProxy(group: "Work", target: "next")
        #expect(TestController.calls == ["GET /connections"])
        #expect(previousClient !== model.apiClient && previousClient.secret == nil)
    }

    @Test func throttledStreamDisconnectInvalidatesCacheAndBulkCloseVisitsEveryID() async throws {
        let env = try environment()
        defer { env.clean() }
        let model = env.model
        model.connectionsStore.applySnapshot([connection("cached", chains: ["Work"])])
        model.streamCoordinator.onDisconnect("connections", "offline", false)
        #expect(!model.connectionsStore.hasLiveSnapshot && model.errorLogs.isEmpty)
        let ids = (1...16).map { "c\($0)" }
        TestController.reply(.http(404), to: "DELETE /connections/c3")
        await model.closeConnections(ids: ids)
        #expect(TestController.calls.sorted() == ids.map { "DELETE /connections/\($0)" }.sorted())
    }

    @Test func disabledPreferenceRepeatedSelectionAndFailedSwitchSkipCleanup() async throws {
        let env = try environment()
        defer { env.clean() }
        let model = env.model
        #expect(model.autoCloseConnectionsOnSwitch)
        model.proxyGroups = [ProxyGroup(name: "Work", now: "same", all: ["same", "other"])]
        try selectionReply(now: "same")
        await model.switchProxy(group: "Work", target: "same")
        model.autoCloseConnectionsOnSwitch = false
        let reopened = try NativeRuleTestEnvironment(defaults: env.defaults)
        defer { reopened.clean() }
        #expect(!reopened.model.autoCloseConnectionsOnSwitch)
        await model.switchProxy(group: "Work", target: "other")
        #expect(!TestController.calls.contains { $0.contains("/connections") })
        model.autoCloseConnectionsOnSwitch = true
        TestController.reply(.http(400), to: "PUT /proxies/Work")
        await model.switchProxy(group: "Work", target: "invalid")
        #expect(TestController.calls.filter { $0 == "PUT /proxies/Work" }.count == 3)
        #expect(!TestController.calls.contains { $0.hasPrefix("DELETE /connections") })
        #expect(model.errorLogs.contains { $0.level == "error" })
    }

    @Test func modeClosesAllOnlyAfterSuccessAndKeepsModeOnCleanupFailure() async throws {
        let env = try environment()
        defer { env.clean() }
        let model = env.model
        model.currentMode = .rule
        let origin = RemoteMachine(name: "Origin", host: "origin.invalid")
        model.remoteMachineStore.addMachine(origin)
        model.remoteMachineStore.selectTarget(.remote(origin))
        TestController.reply(.http(503), to: "DELETE /connections")
        await model.switchMode(to: .global)
        await model.switchMode(to: .global)
        #expect(TestController.calls == ["PATCH /configs", "DELETE /connections"])
        #expect(model.currentMode == .global && model.errorLogs.allSatisfy { $0.level != "error" })
        model.autoCloseConnectionsOnSwitch = false
        await model.switchMode(to: .direct)
        #expect(model.currentMode == .direct)
        model.autoCloseConnectionsOnSwitch = true
        TestController.reply(.http(400), to: "PATCH /configs")
        await model.switchMode(to: .rule)
        #expect(model.currentMode == .direct)
        #expect(TestController.calls == ["PATCH /configs", "DELETE /connections", "PATCH /configs", "PATCH /configs"])
    }

    @Test func historyDiffsCompleteSnapshotsAndRetainsLatestSummaryAndTime() throws {
        let store = ConnectionsStore()
        let first = (0..<220).map { connection("id-\($0)") }
        store.applySnapshot(first)
        store.applySnapshot(Array(first.reversed()))
        #expect(store.connectionsCount == 220 && store.closedConnections.isEmpty)
        let latest = connection("id-219", upload: 900)
        store.applySnapshot(Array(first.dropLast()) + [latest])
        let time = Date(timeIntervalSince1970: 1000)
        store.applySnapshot([latest], at: time)
        #expect(store.closedConnections.count == 200 && store.closedConnections.allSatisfy { $0.closedAt == time })
        store.applySnapshot([], at: time.addingTimeInterval(1))
        let closed = try #require(store.closedConnections.first)
        #expect(closed.summary == latest && closed.closedAt == time.addingTimeInterval(1))
        store.applySnapshot([])
        #expect(store.closedConnections.first?.id == closed.id && store.closedConnections.count == 200)
        store.applySnapshot([latest])
        store.applySnapshot([])
        #expect(store.closedConnections[0].id != closed.id && store.closedConnections[1].id == closed.id)
    }

    @Test func clearingHistoryAndReleasingPanelRebuildTheBaseline() {
        let store = ConnectionsStore()
        let a = connection("a"), b = connection("b")
        store.applySnapshot([a, b])
        store.applySnapshot([a])
        store.clearHistory()
        #expect(store.hasLiveSnapshot && store.connections == [a] && store.closedConnections.isEmpty)
        store.applySnapshot([b])
        #expect(store.closedConnections.isEmpty)
        store.applySnapshot([a])
        let closed = store.closedConnections
        #expect(closed.map(\.summary.id) == ["b"])
        store.releaseActiveSnapshot()
        #expect(!store.hasLiveSnapshot && store.connections.isEmpty && store.closedConnections == closed)
        store.applySnapshot([b])
        #expect(store.closedConnections == closed)
    }

    @Test func configChangeCoreStopAndRemoteSwitchResetHistoryAndRejectOldTargetFrames() async throws {
        let env = try environment()
        defer { env.clean() }
        let model = env.model
        let store = model.connectionsStore
        func seed() -> UUID {
            store.applySnapshot([connection("a"), connection("b")])
            store.applySnapshot([connection("a")])
            return store.sessionID
        }
        model.syncConfigDisplayState()
        let original = seed()
        model.syncConfigDisplayState()
        #expect(store.sessionID == original && !store.closedConnections.isEmpty)
        let next = env.config.deletingLastPathComponent().appendingPathComponent("other.yaml")
        try Data("rules: ['MATCH,DIRECT']".utf8).write(to: next)
        model.configService.selectConfig(next)
        model.syncConfigDisplayState()
        #expect(store.sessionID != original && store.closedConnections.isEmpty && store.connections.isEmpty)
        let beforeStop = seed()
        await model.stopCore()
        #expect(store.sessionID != beforeStop && store.closedConnections.isEmpty && !store.hasLiveSnapshot)
        let beforeRemote = seed()
        let local = model.currentTrafficStatsTargetID
        let remote = RemoteMachine(name: "Test", host: "127.0.0.1", port: 1)
        model.remoteMachineStore.addMachine(remote)
        await model.switchToMachineTarget(.remote(remote))
        defer { model.cancelPolling() }
        #expect(model.isRemoteTarget && store.sessionID != beforeRemote && store.closedConnections.isEmpty)
        let frame = try JSONEncoder().encode(["connections": [connection("old")]])
        model.isPanelPresented = true
        await model.handleConnectionsPayload(frame, targetID: local)
        #expect(store.connections.isEmpty)
        await model.handleConnectionsPayload(frame, targetID: model.currentTrafficStatsTargetID)
        while model.acquisition.decoding { await Task.yield() }
        #expect(store.connectionsCount == 1 && store.closedConnections.isEmpty)
        await model.handleConnectionsPayload(Data("{}".utf8), targetID: model.currentTrafficStatsTargetID)
        while model.acquisition.decoding { await Task.yield() }
        #expect(!store.hasLiveSnapshot && store.connectionsCount == 1 && store.closedConnections.isEmpty)
    }

    @Test func filteringAndSortingUseEveryMatchAndPausedActionsOnlyTargetLiveIDs() async {
        let list = ConnectionsViewModel()
        let work = (0..<132).map { connection("w\($0)", host: "work.test", upload: Int64($0)) }
        let others = [connection("udp", host: "work.test", network: "udp"), connection("other", host: "else.test")]
        let all = work + others
        list.filterText = "Work"
        list.transportFilter = .tcp
        list.sortOption = .uploadDesc
        func update(_ live: [ConnectionSummary], closed: [ClosedConnectionRecord] = []) async {
            await list.updateVisibleConnections(from: live, closed: closed) { $0.metadata?.host ?? "" }.value
        }
        await update(all)
        #expect(list.visibleRows.count == 120 && list.visibleRows.first?.connection.id == "w131")
        #expect(list.filteredActiveIDs == work.map(\.id))
        list.togglePause(currentConnections: all)
        await update([work[130]] + others + [connection("new", host: "work.test")])
        #expect(list.filteredActiveIDs == ["w130"])

        let time = Date(timeIntervalSince1970: 100)
        let closed = [ClosedConnectionRecord(summary: work[0], closedAt: time),
                      ClosedConnectionRecord(summary: others[0], closedAt: time),
                      ClosedConnectionRecord(summary: work[1], closedAt: time.addingTimeInterval(10))]
        list.section = .closed
        list.sortOption = .newest
        await update(all, closed: closed)
        #expect(list.visibleRows.map(\.connection.id) == ["w1", "w0"] && list.filteredActiveIDs.isEmpty)
        #expect(list.visibleRows.first?.closedAt == closed.last?.closedAt)
        list.sortOption = .oldest
        await update(all, closed: closed)
        #expect(list.visibleRows.map(\.connection.id) == ["w0", "w1"])
    }

    @Test func rowMenuUsesExactAppAndDomainAndOffersInspectAndCopyOnHistory() throws {
        let env = try environment()
        defer { env.clean() }
        let model = env.model
        let first = connection("first", host: "Example.com", process: "Browser")
        let sameApp = connection("app", host: "sub.example.com", process: "Browser")
        let sameHost = connection("host", host: "example.COM", process: "Browser Helper")
        model.connectionsStore.applySnapshot([first, sameApp, sameHost, connection("unknown")])
        var batch: [String] = []
        func menu(_ row: ConnectionListRow) -> CompactMenu {
            CompactMenu(items: ConnectionsTabView.makeRowMenu(for: row, appViewModel: model,
                closeOne: { _ in Issue.record("Unexpected individual close") }, closeBatch: { batch = $0 }))
        }
        let active = menu(ConnectionListRow(active: first))
        let processTitle = model.tr("ui.connections.close_process"), hostTitle = model.tr("ui.connections.close_host")
        CompactMenu.performAction(for: try #require(active.menu.item(withTitle: processTitle)))
        #expect(batch == ["first", "app"])
        CompactMenu.performAction(for: try #require(active.menu.item(withTitle: hostTitle)))
        #expect(batch == ["first", "host"])
        batch = []
        model.connectionsStore.resetSession()
        CompactMenu.performAction(for: try #require(active.menu.item(withTitle: hostTitle)))
        #expect(batch.isEmpty)
        let blank = menu(ConnectionListRow(active: connection("unknown")))
        #expect(blank.menu.item(withTitle: processTitle) == nil && blank.menu.item(withTitle: hostTitle) == nil)

        let row = ConnectionListRow(closed: ClosedConnectionRecord(summary: first, closedAt: Date()))
        let history = menu(row)
        for title in [processTitle, hostTitle, model.tr("ui.action.close_connection")] {
            #expect(history.menu.item(withTitle: title) == nil)
        }
        for key in ["ui.action.copy_host", "ui.action.copy_connection_id", "ui.app_rule.for_process"] {
            #expect(history.menu.item(withTitle: model.tr(key)) != nil)
        }
        CompactMenu.performAction(for: try #require(history.menu.item(withTitle: model.tr("ui.diagnostics.connection_details"))))
        #expect(model.connectionDetailContext == row)
    }

    @Test func globalExitIsFirstInBothSurfacesOnlyInGlobalMode() throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let ordinary = (1...8).map { ProxyGroup(name: "Group \($0)", type: "Selector", now: "DIRECT", all: ["DIRECT"]) }
        let auto = ProxyGroup(name: "自动选择", type: "URLTest", now: "东京 02", all: ["东京 02", "东京 03"])
        let global = ProxyGroup(name: "GLOBAL", type: "Selector", now: auto.name, all: ordinary.map(\.name) + [auto.name])
        let snapshot = ordinary + [auto, global]
        model.applyProxyGroupsResponse(
            ProxyGroupsResponse(proxies: Dictionary(uniqueKeysWithValues: snapshot.map { ($0.name, $0) })), proxyProviders: [:])
        let originalOrder = model.proxyGroups
        #expect(originalOrder.last?.name == "GLOBAL")
        let panel = ProxyGroupsViewModel()
        func present(_ mode: CoreMode) -> [NSMenuItem] {
            model.currentMode = mode
            panel.updateFilteredProxyGroups(from: model.proxyGroups, hideHiddenGroups: true, currentMode: mode)
            let menu = CompactMenu(items: StatusItemController.makeQuickMenuItems(appViewModel: model) {})
            return menu.menu.items.filter { $0.submenu != nil }
        }

        let shortcuts = present(.global)
        #expect(panel.sections.global?.name == "GLOBAL")
        #expect(panel.sections.groups.map(\.name) == ordinary.map(\.name) + [auto.name])
        #expect(model.globalExitSummary() == ProxySelectionSummary(inlineText: "自动选择 › 东京 02",
                                                                   fullChainText: "GLOBAL → 自动选择 → 东京 02"))
        #expect(shortcuts.count == 6)
        let pinned = try #require(shortcuts.first)
        #expect(pinned.title == "GLOBAL · 自动选择 › 东京 02")
        #expect(pinned.submenu?.items.map(\.title) == global.all)
        #expect(pinned.submenu?.item(withTitle: auto.name)?.state == .on)
        #expect(shortcuts.dropFirst().map(\.title) == ordinary.prefix(5).map { $0.name + " · DIRECT" })

        for mode in [CoreMode.rule, .direct] {
            let normal = present(mode)
            #expect(panel.sections.global == nil && model.globalExitSummary() == nil)
            #expect(panel.sections.groups.map(\.name) == ordinary.map(\.name) + [auto.name])
            #expect(normal.map(\.title) == ordinary.prefix(6).map { $0.name + " · DIRECT" })
        }
        #expect(model.proxyGroups == originalOrder)
        model.proxyGroups = [global, auto] + ordinary
        #expect(present(.global).filter { $0.title.hasPrefix("GLOBAL · ") }.count == 1)
        #expect(TestController.calls.isEmpty)
    }

    @Test func globalExitFollowsChangesAndRejectsUnresolvedSelections() throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        model.currentMode = .global
        let panel = ProxyGroupsViewModel()
        func update(_ groups: [ProxyGroup], hideHidden: Bool = true) {
            model.proxyGroups = groups
            panel.updateFilteredProxyGroups(from: groups, hideHiddenGroups: hideHidden, currentMode: .global)
        }
        let global = ProxyGroup(name: "GLOBAL", type: "Selector", now: "Work", all: ["Work", "DIRECT"])
        let work = ProxyGroup(name: "Work", type: "Selector", now: "Auto", all: ["Auto"])
        let auto = ProxyGroup(name: "Auto", type: "URLTest", now: "Tokyo", all: ["Tokyo"])
        update([work, auto])
        #expect(panel.sections.global == nil && model.globalExitSummary() == nil)
        update([global, work, auto])
        #expect(model.globalExitSummary()?.inlineText == "Work › Auto › Tokyo")
        update([global, work, ProxyGroup(name: "Auto", type: "URLTest", now: "Osaka", all: ["Osaka"])])
        #expect(model.globalExitSummary()?.inlineText == "Work › Auto › Osaka")
        update([global, work, ProxyGroup(name: "Auto", type: "URLTest", all: ["Osaka"])])
        #expect(model.globalExitSummary() == nil)
        // Empty groups are absent from the list, but their type still identifies an unresolved selection.
        model.proxyStore.proxyNodeTypes["Auto"] = "URLTest"
        update([global, work])
        #expect(model.globalExitSummary() == nil)
        update([global, work, ProxyGroup(name: "Auto", type: "Selector", now: "Work", all: ["Work"])])
        #expect(model.globalExitSummary() == nil)
        update([ProxyGroup(name: "GLOBAL", type: "Selector", now: "GLOBAL", all: ["GLOBAL"])])
        #expect(model.globalExitSummary() == nil)
        update([ProxyGroup(name: "GLOBAL", type: "Selector", all: ["DIRECT"])])
        #expect(model.globalExitSummary() == nil)
        update([ProxyGroup(name: "GLOBAL", type: "Selector", now: "DIRECT", all: ["DIRECT"])])
        #expect(model.globalExitSummary()?.inlineText == "DIRECT" && panel.sections.groups.isEmpty)

        let longName = String(repeating: "Automatic ", count: 5) + "Japan"
        update([ProxyGroup(name: "GLOBAL", type: "Selector", now: longName, all: [longName]),
                ProxyGroup(name: longName, type: "URLTest", now: "Tokyo 02", all: ["Tokyo 02"])])
        let longMenu = CompactMenu(items: StatusItemController.makeQuickMenuItems(appViewModel: model) {})
        let shortcut = try #require(longMenu.menu.items.first { $0.submenu != nil })
        #expect(shortcut.title.hasSuffix("Tokyo 02") && shortcut.title.contains("…"))
        #expect(shortcut.submenu?.item(withTitle: longName)?.state == .on)

        let hidden = ProxyGroup(name: "GLOBAL", type: "Selector", now: "DIRECT", all: ["DIRECT"], hidden: true)
        update([hidden, work])
        #expect(panel.sections.global == nil && panel.sections.groups == [work])
        let menu = CompactMenu(items: StatusItemController.makeQuickMenuItems(appViewModel: model) {})
        #expect(menu.menu.items.filter { $0.submenu != nil }.map(\.title) == ["Work · Auto"])
        update([hidden, work], hideHidden: false)
        #expect(panel.sections.global == hidden && panel.sections.groups == [work])
        #expect(TestController.calls.isEmpty)
    }

    @Test func quickMenuShowsSixEligibleSelectorsInOrderAndReflectsProxyPorts() async throws {
        let env = try environment()
        defer { env.clean() }
        let model = env.model
        let longName = String(repeating: "节点", count: 20)
        let regular = (0..<7).map { ProxyGroup(name: "Group \($0)", type: "Selector", now: nil, all: ["A"]) }
        model.proxyGroups = [ProxyGroup(name: "hidden", type: "Selector", all: ["A"], hidden: true),
                             ProxyGroup(name: "auto", type: "URLTest", all: ["A"]),
                             ProxyGroup(name: "empty", type: "Selector", all: []),
                             ProxyGroup(name: "Work", type: "Selector", now: longName, all: [longName, "B"])] + regular
        func menu() -> CompactMenu { CompactMenu(items: StatusItemController.makeQuickMenuItems(appViewModel: model) {}) }
        let copy = model.tr("ui.quick.copy_terminal")
        model.mixedPort = 0
        model.port = nil
        model.socksPort = nil
        let disabled = menu()
        #expect(disabled.menu.item(withTitle: copy)?.isEnabled == false)
        model.socksPort = 1080
        let enabled = menu()
        #expect(enabled.menu.item(withTitle: copy)?.isEnabled == true)
        let groups = enabled.menu.items.filter { $0.submenu != nil }
        #expect(groups.count == 6)
        #expect(groups.dropFirst().map(\.title) == (0..<5).map { "Group \($0)" })
        let first = try #require(groups.first)
        #expect(first.title.hasPrefix("Work · ") && first.title.hasSuffix("…"))
        #expect(first.submenu?.items.map(\.title) == [longName, "B"])
        #expect(first.submenu?.items.map(\.state) == [.on, .off])
        let selected = try #require(first.submenu?.item(withTitle: longName))
        try selectionReply(now: longName)
        CompactMenu.performAction(for: selected)
        let success = model.tr("log.action.success", model.tr("log.action_name.switch_proxy", "Work", longName))
        let timeout = ContinuousClock.now.advanced(by: .seconds(3))
        while model.errorLogs.first?.message != success, ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.errorLogs.first?.message == success && TestController.calls.first == "PUT /proxies/Work")
    }

    @Test func nodeFiltersCombineProtocolSearchAvailabilityAndTimeoutFolding() {
        let nodes = ["untested", "timed-out", "zero", "negative", "measured", "late-unknown", "positive"]
        let types = ["untested": "Shadowsocks", "timed-out": "ss", "zero": "Trojan", "negative": "Trojan",
                     "measured": "Hysteria2", "late-unknown": "SS", "positive": "hy2"]
        func evaluate(_ filter: ProxyNodeFilter, _ delays: [String: Int], nodes names: [String]? = nil) -> ProxyNodeFilter.Result {
            filter.evaluate(names ?? nodes, folded: ["timed-out"], timedOut: ["timed-out"],
                            typeForNode: { types[$0] }, delayForNode: { delays[$0] })
        }
        let all = evaluate(ProxyNodeFilter(), [:])
        #expect(all.protocols == ["SS", "Trojan", "Hysteria2"] && all.sections.folded == ["timed-out"])
        #expect(evaluate(ProxyNodeFilter(query: "timed-out"), [:]).sections.visible == ["timed-out"])
        var filter = ProxyNodeFilter(onlyAvailable: true)
        var delays = ["zero": 0, "negative": -10]
        #expect(evaluate(filter, delays).sections.visible == ["untested", "measured", "late-unknown", "positive"])
        delays["measured"] = 15
        delays["positive"] = 20
        #expect(evaluate(filter, delays).sections.visible == ["measured", "positive"])
        filter.selectedProtocol = "SS"
        #expect(evaluate(filter, delays).sections.visible.isEmpty)
        filter.query = "untested"
        #expect(evaluate(filter, delays).sections.visible.isEmpty)
        filter = ProxyNodeFilter(selectedProtocol: "Trojan")
        let single = evaluate(filter, [:], nodes: ["untested", "late-unknown"])
        #expect(single.protocols == ["SS"] && single.selectedProtocol == nil && single.sections.visible.count == 2)
        #expect(ProxyNodeFilter.protocolName("url-test") == ProxyNodeFilter.protocolName("Selector"))
        #expect(ProxyNodeFilter.protocolName("  ") == nil)
    }

    @Test func dialerUsesRuntimeThenCurrentLocalYAMLAndDropsPreviousMappings() throws {
        let env = try environment()
        defer { env.clean() }
        let model = env.model
        let yaml = Data("""
        proxies:
          - {name: leaf, type: ss, dialer-proxy: File}
          - {name: localOnly, type: ss, dialer-proxy: FileOnly}
        proxy-groups:
          - {name: Work, type: select, proxies: [leaf, localOnly], dialer-proxy: Relay}
        """.utf8)
        try yaml.write(to: env.config)
        model.refreshNativeProxyProviderDocument()
        model.rememberAppliedProviderConfig(url: env.config, data: yaml)
        let body = #"{"proxies":{"Work":{"name":"Work","all":["leaf","localOnly"],"dialer-proxy":"  "},"leaf":{"name":"leaf","dialer-proxy":"  Runtime  "}}}"#
        let runtime = try JSONDecoder().decode(ProxyGroupsResponse.self, from: Data(body.utf8))
        #expect(runtime.proxies["Work"]?.dialerProxy == nil && runtime.proxies["leaf"]?.dialerProxy == "Runtime")
        model.applyProxyGroupsResponse(runtime, proxyProviders: [:])
        #expect(model.proxyStore.proxyDialerProxies == ["leaf": "Runtime", "Work": "Relay", "localOnly": "FileOnly"])
        try Data("rules: ['MATCH,DIRECT']".utf8).write(to: env.config)
        model.refreshNativeProxyProviderDocument()
        model.applyProxyGroupsResponse(runtime, proxyProviders: [:])
        #expect(model.proxyStore.proxyDialerProxies == ["leaf": "Runtime"])
        try yaml.write(to: env.config)
        model.refreshNativeProxyProviderDocument()
        let remote = RemoteMachine(name: "Remote", host: "127.0.0.1", port: 1)
        model.remoteMachineStore.addMachine(remote)
        model.remoteMachineStore.selectTarget(.remote(remote))
        model.applyProxyGroupsResponse(runtime, proxyProviders: [:])
        #expect(model.proxyStore.proxyDialerProxies == ["leaf": "Runtime"])
        model.applyProxyGroupsResponse(ProxyGroupsResponse(proxies: [:]), proxyProviders: [:])
        #expect(model.proxyStore.proxyDialerProxies.isEmpty)
    }

    @Test func nestedProxyGroupResolverSeparatesManualSelectionFromFallbackInspection() {
        let jpManual = ProxyGroup(name: "JP-手动", type: "Selector", now: "JP-01", all: ["JP-01", "JP-02", "PROXY"])
        let jpAuto = ProxyGroup(name: "JP", type: "URLTest", now: "JP-01", all: ["JP-01", "JP-02"])
        let balanced = ProxyGroup(name: "Balanced", type: "LoadBalance", now: "JP-01", all: ["JP-01", "JP-02"])
        let emptyManual = ProxyGroup(name: "Empty-手动", type: "Selector", all: [])
        let emptyFallback = ProxyGroup(name: "Empty-Auto", type: "Fallback", all: [])
        let fallback = ProxyGroup(name: "AI-799-US", type: "Fallback", now: "799-US-slow", all: ["799-US-slow", "799-US-T1"])
        let proxy = ProxyGroup(name: "AI", type: "Selector", now: fallback.name, all: [fallback.name, jpManual.name])
        let groups = [proxy, jpManual, jpAuto, balanced, emptyManual, emptyFallback, fallback]

        func resolve(_ name: String, ancestors: Set<String> = ["AI"]) -> NestedProxyGroupResolver.Target? {
            NestedProxyGroupResolver.resolve(named: name, in: groups, ancestors: ancestors)
        }
        #expect(resolve(fallback.name)?.group == fallback)
        #expect(resolve(fallback.name)?.memberInteraction == .inspect)
        #expect(resolve(jpManual.name)?.group == jpManual)
        #expect(resolve(jpManual.name)?.memberInteraction == .select)
        for name in [jpAuto.name, balanced.name, emptyManual.name, emptyFallback.name, proxy.name] {
            #expect(resolve(name) == nil)
        }
        #expect(resolve(fallback.name, ancestors: [fallback.name]) == nil)
        #expect(resolve(jpManual.name, ancestors: [proxy.name, fallback.name]) == nil)
    }

    @Test func cascadeLayoutAndSideLockAdaptToAvailableScreenSpace() throws {
        #expect(AttachedCascadeLayout.resolve(isExpanded: false, side: .right, sideAvailableWidth: 800) == .single(width: 320))
        #expect(AttachedCascadeLayout.resolve(isExpanded: true, side: .right, sideAvailableWidth: 800) == .split(side: .right, primaryWidth: 320, secondaryWidth: 304))
        #expect(AttachedCascadeLayout.resolve(isExpanded: true, side: .left, sideAvailableWidth: 600) == .split(side: .left, primaryWidth: 320, secondaryWidth: 279))
        #expect(AttachedCascadeLayout.resolve(isExpanded: true, side: .right, sideAvailableWidth: 500) == .drillDown(width: 320))

        let context = PanelAnchorContext(
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            anchorFrameOnScreen: CGRect(x: 820, y: 500, width: 320, height: 40),
            hostWindowFrame: CGRect(x: 800, y: 200, width: 360, height: 640))
        // Right side has 280pt (< 625pt), left side has 800pt; locking .right keeps side pinned instead of jumping.
        let locked = try #require(context.sideAttachedPlacement(
            contentSize: CGSize(width: 320, height: 500),
            preferredWidth: 320,
            maximumHeight: 600,
            screenPadding: 6,
            edgeOverlap: 1,
            preferredSide: .right))
        #expect(locked.attachmentSide == .right)
        #expect(locked.sideAvailableWidth == 275)

        let expandedLeft = try #require(context.sideAttachedPlacement(
            contentSize: CGSize(width: 625, height: 500),
            preferredWidth: 625,
            maximumHeight: 600,
            screenPadding: 6,
            edgeOverlap: 1,
            preferredSide: .left))
        #expect(expandedLeft.attachmentSide == .left)
        #expect(expandedLeft.frame.width == 625)
        #expect(expandedLeft.frame.maxX == 801)
    }
}

private final class RuntimeTestCore: MihomoControlling, Sendable {
    private let running = OSAllocatedUnfairLock(initialState: true)
    let validations = OSAllocatedUnfairLock(initialState: [Data]())
    var isRunning: Bool { running.withLock { $0 } }
    var status: CoreLifecycleStatus { isRunning ? .running(pid: 42) : .stopped }
    let detectedBinaryPath: String?
    init(binary: String? = nil) { self.detectedBinaryPath = binary }
    func validateConfigAsync(configPath: String) async throws {
        let bytes = try Data(contentsOf: URL(fileURLWithPath: configPath))
        validations.withLock { $0.append(bytes) }
        if String(decoding: bytes, as: UTF8.self).contains("invalid-candidate") { throw QuickRuleError.invalidConfig }
    }
    func startAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus {
        running.withLock { $0 = true }
        return status
    }
    func restartAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus {
        stopImmediately()
        throw URLError(.cannotConnectToHost)
    }
    func stop() { running.withLock { $0 = false } }
    func stopAsync() async { stopImmediately() }
}

extension ProxyConnectionsUXTests {
    @Test func subscriptionMenuTracksFailureAndRetriesThroughAutomaticUpdate() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let name = env.config.lastPathComponent
        let original = try Data(contentsOf: env.config)
        let source = RemoteConfigSubscription(urlString: "https://feed.invalid/profile", autoUpdateEnabled: true)
        model.syncConfigDisplayState()
        model.remoteConfigSubscriptions[name] = source
        TestController.reply(.http(200, Data("invalid: yaml".utf8)), to: "GET /profile")
        await model.updateAllRemoteConfigFiles()
        #expect(model.remoteConfigMenuState(for: name).phase == .failed)
        #expect(try Data(contentsOf: env.config) == original)
        #expect(TestController.calls == ["GET /version", "GET /profile"])
        let replacement = Data("rules: ['MATCH,DIRECT']\n".utf8)
        model.remoteConfigSubscriptions[name] = source
        TestController.reply(.http(200, replacement), to: "GET /profile")
        await model.performDueRemoteConfigAutoUpdatesIfNeeded()
        #expect(model.remoteConfigMenuState(for: name).phase == .idle)
        #expect(model.remoteConfigSubscriptions[name]?.lastUpdateCheckAt != nil)
        #expect(try Data(contentsOf: env.config) == replacement)
        #expect(TestController.calls.filter { $0 == "PUT /configs" }.count == 1)
    }

    @Test func subscriptionReplacementDetectsConcurrentEditsAndValidatesNewImports() async throws {
        let core = RuntimeTestCore()
        let env = try environment(core: core)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let changed = Data("rules: ['MATCH,REJECT']\n".utf8)
        let candidate = Data("rules: ['MATCH,DIRECT']\n".utf8)
        do {
            _ = try await model.replaceNativeConfig(at: env.config) {
                try changed.write(to: env.config)
                return candidate
            }
            Issue.record("Overwrote a concurrent edit")
        } catch QuickRuleError.contextChanged {}
        #expect(try Data(contentsOf: env.config) == changed)
        let new = env.config.deletingLastPathComponent().appendingPathComponent("added.yaml")
        for invalid in ["not: a-config", "rules: [invalid-candidate]"] {
            await #expect(throws: QuickRuleError.self) {
                try await model.replaceNativeConfig(at: new) { Data(invalid.utf8) }
            }
            #expect(!FileManager.default.fileExists(atPath: new.path))
        }
        let result = try await model.replaceNativeConfig(at: new) { candidate }
        #expect(result == .saved && TestController.calls.isEmpty)
        #expect(try Data(contentsOf: new) == candidate)
        #expect(core.validations.withLock { $0.count } == 2)
        #expect(model.configFileSignatureSnapshot["added.yaml"] != nil)
        #expect(!model.isQuickRuleSaving)
    }

    @Test func customRuleDeletionRejectedReloadRestoresFileAndRuntime() async throws {
        let env = try environment()
        let model = env.model
        defer { TestController.releaseHeldRequest(); model.cancelOwnedTasks(); env.clean() }
        let original = Data("rules:\n  - MATCH,DIRECT # miholens:custom\n".utf8)
        try original.write(to: env.config)
        model.defaults.set(env.config.path, forKey: model.lastSuccessfulConfigPathKey)
        model.rememberAppliedProviderConfig(url: env.config, data: original)
        model.refreshNativeRuleDocument()
        let entry = try #require(model.nativeRuleDocument?.entries.first)
        let revision = model.nativeRuleDocumentRevision
        TestController.reply(.http(200, Data(#"{"rules":[{"type":"Match","payload":"","proxy":"DIRECT"}]}"#.utf8)), to: "GET /rules")
        TestController.reply(.hold, to: "PUT /configs")
        let task = Task { try await model.deleteNativeRule(entry, revision: revision) { _, _ in true } }
        try await waitForHeldRequest()
        #expect(try Data(contentsOf: env.config) == Data("rules: []\n".utf8))
        #expect(!model.canEditQuickRules && !model.canChangeMachineTarget)
        TestController.reply(.http(204), to: "PUT /configs")
        TestController.releaseHeldRequest(status: 500)
        await #expect(throws: APIError.self) { try await task.value }
        #expect(TestController.calls.filter { $0 == "PUT /configs" }.count == 2)
        #expect(try Data(contentsOf: env.config) == original)
        #expect(model.appliedProviderConfig?.data == original && model.nativeRuleDocument?.entries == [entry])
        #expect(!model.isQuickRuleSaving && model.nativeRuleSavingIndex == nil && model.nativeRuleSaveNotice == nil)
    }

    @Test func customRuleDeletionDoesNotActivateUnrelatedUnappliedChanges() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let applied = Data("ipv6: true\nrules:\n  - MATCH,DIRECT # miholens:custom\n".utf8)
        let changed = Data("ipv6: false\nrules:\n  - MATCH,DIRECT # miholens:custom\n".utf8)
        try changed.write(to: env.config)
        model.defaults.set(env.config.path, forKey: model.lastSuccessfulConfigPathKey)
        model.rememberAppliedProviderConfig(url: env.config, data: applied)
        model.refreshNativeRuleDocument()
        let entry = try #require(model.nativeRuleDocument?.entries.first)
        let saved = try await model.deleteNativeRule(entry, revision: model.nativeRuleDocumentRevision) { _, _ in true }
        #expect(saved?.applied == false && TestController.calls.isEmpty)
        #expect(try Data(contentsOf: env.config) == Data("ipv6: false\nrules: []\n".utf8))
        #expect(model.appliedProviderConfig?.data == applied)
    }

    @Test func activeReplacementRollsBackRejectedReloadAndKeepsBackup() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let original = try Data(contentsOf: env.config)
        let candidate = Data("rules: ['MATCH,DIRECT']\n".utf8)
        model.rememberAppliedProviderConfig(url: env.config, data: original)
        TestController.reply(.hold, to: "PUT /configs")
        let task = Task { try await model.replaceNativeConfig(at: env.config) { candidate } }
        try await waitForHeldRequest()
        #expect(try Data(contentsOf: env.config) == candidate)
        #expect(model.isQuickRuleSaving && !model.canChangeMachineTarget)
        TestController.reply(.http(204), to: "PUT /configs")
        TestController.releaseHeldRequest(status: 500)
        await #expect(throws: APIError.self) { try await task.value }
        #expect(TestController.calls == ["GET /configs", "PUT /configs", "PUT /configs"])
        #expect(try Data(contentsOf: env.config) == original)
        #expect(model.appliedProviderConfig?.data == original && !model.isQuickRuleSaving)
        let files = try FileManager.default.contentsOfDirectory(at: env.config.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        let backup = try #require(files.first { $0.lastPathComponent.contains(".miholens-backup-") })
        #expect(try Data(contentsOf: backup) == original)
        let result = try await model.replaceNativeConfig(at: env.config) { candidate }
        #expect(result == .applied && model.appliedProviderConfig?.data == candidate)
        let unchanged = try await model.replaceNativeConfig(at: env.config) { candidate }
        #expect(unchanged == .unchanged)
    }

    @Test func selectionCommitsOnlyAfterControllerIsReadyAndCoalescesPendingChoices() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let directory = env.config.deletingLastPathComponent()
        let first = directory.appendingPathComponent("first.yaml")
        let latest = directory.appendingPathComponent("latest.yaml")
        for file in [first, latest] {
            try Data("external-controller: 127.0.0.1:1\nrules: ['MATCH,DIRECT']\n".utf8).write(to: file)
        }
        model.reloadConfigFileList()
        model.coreActionState = .starting
        await model.selectConfigFile(named: first.lastPathComponent)
        await model.selectConfigFile(named: latest.lastPathComponent)
        #expect(model.lifecycle.pendingSelection?.lastPathComponent == latest.lastPathComponent)
        model.coreActionState = .idle
        TestController.reply(.hold, to: "GET /configs")
        let switching = Task { await model.applyPendingSelection() }
        try await waitForHeldRequest()
        #expect(model.isSelectedRoutingConfig(env.config) && model.selectedConfigName == env.config.lastPathComponent)
        #expect(model.lifecycle.phase == .connecting && !model.canChangeMachineTarget)
        TestController.reply(.http(200, Data("{}".utf8)), to: "GET /configs")
        TestController.releaseHeldRequest(status: 200, data: Data("{}".utf8))
        await switching.value
        #expect(model.isSelectedRoutingConfig(latest) && model.activeConfigURL == model.canonicalProviderPath(latest))
        #expect(model.defaults.string(forKey: model.selectedConfigKey) == latest.lastPathComponent)
        #expect(model.lifecycle.pendingSelection == nil && !model.isCoreActionProcessing)
        let calls = TestController.calls
        try await model.performConfigDeletion(named: latest.lastPathComponent) { choices in
            #expect(choices.map(\.lastPathComponent) == [first.lastPathComponent, env.config.lastPathComponent])
            return .cancel
        } offerRecovery: { _ in Issue.record("Unexpected recovery"); return false }
        #expect(model.isSelectedRoutingConfig(latest) && FileManager.default.fileExists(atPath: latest.path))
        #expect(TestController.calls == calls)
        // Explicitly choose the second item, not the first in filename order.
        try await model.performConfigDeletion(named: latest.lastPathComponent) { _ in
            .handover(env.config)
        } offerRecovery: { _ in Issue.record("Unexpected recovery"); return false }
        #expect(!FileManager.default.fileExists(atPath: latest.path))
        #expect(model.isSelectedRoutingConfig(env.config) && model.activeConfigURL == model.canonicalProviderPath(env.config))
    }

    @Test(arguments: [false, true])
    func failedHandoverProtectsRunningFileAndClearsStoppedSession(recover: Bool) async throws {
        let core = RuntimeTestCore()
        let env = try environment(core: core)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        model.defaults.set(env.config.path, forKey: model.lastSuccessfulConfigPathKey)
        model.rememberAppliedProviderConfig(url: env.config, data: try Data(contentsOf: env.config))
        let source = RemoteConfigSubscription(urlString: "https://feed.invalid/profile")
        model.remoteConfigSubscriptions[env.config.lastPathComponent] = source
        await #expect(throws: NSError.self) {
            try await model.performConfigDeletion(named: env.config.lastPathComponent) { _ in
                Issue.record("No replacement is available")
                return .delete
            } offerRecovery: { _ in false }
        }
        #expect(core.isRunning && FileManager.default.fileExists(atPath: env.config.path))
        let next = env.config.deletingLastPathComponent().appendingPathComponent("next.yaml")
        try Data("rules: ['MATCH,DIRECT']\n".utf8).write(to: next)
        model.reloadConfigFileList()
        #expect(model.configService.selectedConfig?.path == env.config.path)
        var offered = false
        try await model.performConfigDeletion(named: env.config.lastPathComponent) { _ in .handover(next) } offerRecovery: { message in
            #expect(!message.isEmpty && !core.isRunning)
            offered = true
            return recover
        }
        #expect(offered && FileManager.default.fileExists(atPath: env.config.path))
        #expect(model.remoteConfigSubscriptions[env.config.lastPathComponent] == source)
        #expect(model.isSelectedRoutingConfig(env.config))
        #expect(model.selectedConfigName == env.config.lastPathComponent)
        if recover {
            #expect(core.isRunning && model.activeConfigURL == model.canonicalProviderPath(env.config))
            #expect(model.appliedProviderConfig?.data == (try Data(contentsOf: env.config)))
            return
        }
        #expect(model.appliedProviderConfig == nil && !model.isRuntimeRunning && !model.isCoreActionProcessing)
        #expect(model.apiStatus == .failed && model.runtimeVisualStatus == .failed)
        #expect(model.primaryCoreActionLabel == model.tr("app.primary.start"))
        #expect(model.acquisition.mediumFrequencyTask == nil && model.acquisition.lowFrequencyTask == nil)
    }

    @Test func configSafetyRejectsStaleDeleteAndAllowsInactiveDeletion() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let other = env.config.deletingLastPathComponent().appendingPathComponent("other.yml")
        let changed = Data("rules: ['MATCH,REJECT']\n".utf8)
        try Data("rules: ['MATCH,DIRECT']\n".utf8).write(to: other)
        model.reloadConfigFileList()
        await #expect(throws: QuickRuleError.self) {
            try await model.performConfigDeletion(named: other.lastPathComponent) { _ in
                try? changed.write(to: other)
                return .delete
            } offerRecovery: { _ in false }
        }
        #expect(try Data(contentsOf: other) == changed)
        try await model.performConfigDeletion(named: other.lastPathComponent) { choices in
            #expect(choices.isEmpty)
            return .delete
        } offerRecovery: { _ in false }
        #expect(!FileManager.default.fileExists(atPath: other.path))
        #expect(model.isSelectedRoutingConfig(env.config) && TestController.calls.isEmpty)
    }

    @Test func configSafetyLocalImportPreservesSubscriptionOnNoOpCancelAndCopy() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let name = env.config.lastPathComponent
        let original = try Data(contentsOf: env.config)
        let data = Data("rules: ['MATCH,DIRECT']\n".utf8)
        let directory = env.config.deletingLastPathComponent()
        let occupied = directory.appendingPathComponent("personal-2.yaml")
        try original.write(to: occupied)
        let source = RemoteConfigSubscription(urlString: "https://feed.invalid/profile", autoUpdateEnabled: true, lastUpdateCheckAt: Date())
        model.remoteConfigSubscriptions[name] = source
        model.persistRemoteConfigSubscriptions()
        let unchanged = try await model.importLocalConfig(original, named: name) { _, _, _ in
            Issue.record("Identical import must not ask to overwrite")
            return .replace
        }
        #expect(unchanged?.result == .unchanged)
        let cancelled = try await model.importLocalConfig(data, named: name) { _, _, _ in .cancel }
        #expect(cancelled == nil)
        let copy = try await model.importLocalConfig(data, named: name) { conflict, suggestion, subscribed in
            #expect(conflict == name && suggestion == "personal-3.yaml" && subscribed)
            return .saveCopy
        }
        #expect(copy?.result == .saved && copy?.name == "personal-3.yaml")
        #expect(try Data(contentsOf: directory.appendingPathComponent("personal-3.yaml")) == data)
        #expect(try Data(contentsOf: env.config) == original)
        #expect(try Data(contentsOf: occupied) == original)
        #expect(model.remoteConfigSubscriptions[name] == source && model.loadPersistedRemoteConfigSubscriptions()[name] == source)
        #expect(model.isSelectedRoutingConfig(env.config) && TestController.calls.isEmpty)
    }

    @Test func configSafetyLocalImportDoesNotOverwriteAConcurrentCopy() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let directory = env.config.deletingLastPathComponent()
        let candidate = Data("rules: ['MATCH,DIRECT']\n".utf8)
        let external = Data("rules: ['MATCH,REJECT']\n".utf8)
        await #expect(throws: QuickRuleError.self) {
            try await model.importLocalConfig(candidate, named: env.config.lastPathComponent) { _, suggestion, subscribed in
                #expect(!subscribed)
                try? external.write(to: directory.appendingPathComponent(suggestion))
                return .saveCopy
            }
        }
        #expect(try Data(contentsOf: directory.appendingPathComponent("personal-2.yaml")) == external)
        #expect(TestController.calls.isEmpty)
    }

    @Test func configSafetyLocalImportUnlinksOnlyAfterSuccessfulReplacement() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let name = env.config.lastPathComponent
        let original = try Data(contentsOf: env.config)
        let candidate = Data("rules: ['MATCH,DIRECT']\n".utf8)
        let source = RemoteConfigSubscription(urlString: "https://feed.invalid/profile", autoUpdateEnabled: true, lastUpdateCheckAt: Date())
        model.remoteConfigSubscriptions[name] = source
        model.persistRemoteConfigSubscriptions()
        TestController.reply(.http(500), to: "PUT /configs")
        await #expect(throws: (any Error).self) {
            try await model.importLocalConfig(candidate, named: name) { _, _, _ in .replace }
        }
        #expect(try Data(contentsOf: env.config) == original)
        #expect(model.remoteConfigSubscriptions[name] == source && model.loadPersistedRemoteConfigSubscriptions()[name] == source)
        TestController.reply(.http(204), to: "PUT /configs")
        let result = try await model.importLocalConfig(candidate, named: name) { _, _, subscribed in
            #expect(subscribed)
            return .replace
        }
        #expect(result?.result == .applied && result?.name == name)
        #expect(try Data(contentsOf: env.config) == candidate)
        #expect(model.remoteConfigSubscriptions[name] == nil && model.loadPersistedRemoteConfigSubscriptions()[name] == nil)
    }

    @Test func controllerReadinessRequiresMatchingProcessAndReadableConfigs() async throws {
        let core = RuntimeTestCore()
        let env = try environment(core: core)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let client = try model.clientOrThrow()
        TestController.reply(.offline, to: "GET /configs")
        await #expect(throws: (any Error).self) {
            try await CoreLifecycleCoordinator.waitForController(client, process: core, expected: core.status, timeout: .zero)
        }
        TestController.reply(.http(401, Data(#"{"message":"unauthorized"}"#.utf8)), to: "GET /configs")
        let started = ContinuousClock.now
        await #expect(throws: APIError.self) {
            try await CoreLifecycleCoordinator.waitForController(client, process: core, expected: core.status, timeout: .seconds(5))
        }
        #expect(ContinuousClock.now - started < .seconds(2))
        TestController.reply(.http(200, Data("{}".utf8)), to: "GET /configs")
        try await CoreLifecycleCoordinator.waitForController(client, process: core, expected: core.status, timeout: .zero)
        let beforeStop = TestController.calls
        core.stopImmediately()
        await #expect(throws: URLError.self) {
            try await CoreLifecycleCoordinator.waitForController(client, process: core, expected: .running(pid: 42), timeout: .zero)
        }
        #expect(TestController.calls == beforeStop && !model.isRuntimeRunning)
    }

    @Test func pauseResumeCancelsStaleRefreshAndResumesLiveUpdates() async {
        let vm = ConnectionsViewModel()
        vm.filterText = "example"
        let old = [connection("old-1", host: "old.example"), connection("old-2", host: "old.example")]
        let live = [connection("live-1", host: "live.example")]
        vm.togglePause(currentConnections: old)
        let staleTask = vm.updateVisibleConnections(from: old) { $0.metadata?.host ?? "" }
        // Immediately resume before stale paused refresh completes.
        vm.togglePause(currentConnections: live)
        await staleTask.value
        await vm.updateVisibleConnections(from: live) { $0.metadata?.host ?? "" }.value
        #expect(vm.visibleConnections.map(\.id) == ["live-1"])
        #expect(vm.filteredActiveIDs == ["live-1"])
    }

    @Test func controllerValidationHandlesIPv6BracketsSchemeStrippingAndYAMLSecrets() throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        let yamlIPv6 = "\u{FEFF}external-controller: \"[::]:9090\"\nsecret: first\nsecret: \"  quoted\\\"secret  \"\n"
        let launchIPv6 = model.applyExternalControllerFromSelectedConfigFile(
            configPath: env.config.path, data: Data(yamlIPv6.utf8))
        #expect(launchIPv6 == "[::]:9090")
        #expect(model.controller == "[::1]:9090")
        #expect(model.controllerSecret == "  quoted\"secret  ")

        let yamlLoopbackIPv6 = "external-controller: \"http://[::1]:9091\"\nsecret: 123456\n"
        let launchLoopback = model.applyExternalControllerFromSelectedConfigFile(
            configPath: env.config.path, data: Data(yamlLoopbackIPv6.utf8))
        #expect(launchLoopback == "[::1]:9091")
        #expect(model.controller == "[::1]:9091")
        #expect(model.controllerSecret == "123456")
        #expect(!model.errorLogs.contains { $0.message.contains("not loopback") && $0.message.contains("::1") })
    }

    @Test func webDAVValidatesInactiveConfigurationsBeforeWritingAnyFile() async throws {
        let core = RuntimeTestCore()
        let env = try environment(core: core)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let dir = try #require(model.configService.configDirectory)
        let backup = WebDAVBackup(schemaVersion: 1, createdAt: Date(), appVersion: "1", hostName: "fixture", files: [
            .init(name: "domains.yaml", content: Data("payload: [example.com]".utf8), localSections: []),
            .init(name: "first.yaml", content: Data("mode: direct".utf8), localSections: []),
            .init(name: "second.yaml", content: Data("rules: [invalid-candidate]".utf8), localSections: [])
        ])
        let plan = try await WebDAVBackupStore().preview(backup, directory: dir)
        await #expect(throws: QuickRuleError.self) { try await model.restoreWebDAVBackup(plan) }
        #expect(core.validations.withLock { $0.count } == 2)
        #expect(plan.files.allSatisfy { !FileManager.default.fileExists(atPath: $0.url.path) })
        #expect(TestController.calls.isEmpty && !model.isQuickRuleSaving)
    }
}

extension ProxyConnectionsUXTests {
    @Test func dailyClearingLastPortDoesNotStrandManagedProxy() async throws {
        let proxy = SimulatedProxy()
        let env = try environment(systemProxy: proxy)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let data = Data("mixed-port: 7890\nport: 0\nsocks-port: 0\nrules: ['MATCH,DIRECT']\n".utf8)
        try data.write(to: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: data)
        let old = Data(#"{"mixed-port":7890,"port":0,"socks-port":0,"mode":"rule","log-level":"info"}"#.utf8)
        let changed = Data(#"{"mixed-port":0,"port":0,"socks-port":0,"mode":"rule","log-level":"info"}"#.utf8)
        TestController.reply(.http(200, old), to: "GET /configs")
        _ = try await model.fetchRuntimeConfigSnapshot()
        let ports = AppViewModel.resolveSystemProxyPorts(mixedPort: 7890, httpPort: nil, socksPort: nil)
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: ports)
        try #require(model.isSystemProxyEnabled && proxy.snapshot.current == ports)
        TestController.reply(.afterTargetChange(Data()) {
            TestController.reply(.http(200, changed), to: "GET /configs")
        }, to: "PATCH /configs")
        model.settingsMixedPort = ProxyPortsPresentation.storedText("")
        model.scheduleProxyPortsAutoSaveIfNeeded()
        let pending = try #require(model.controllerSession.proxyPortsAutoSaveTask)
        await pending.value
        #expect(try Data(contentsOf: env.config) == data)
        #expect(model.mixedPort == 7890 && model.settingsMixedPort == "7890")
        #expect(model.isSystemProxyEnabled && proxy.snapshot.current == ports)
        #expect(model.settingsFailure == .lastProxyPort)
        #expect(model.settingsErrorMessage == model.tr("app.settings.error.last_proxy_port"))
        #expect(model.settingsSavedMessage == nil)
        #expect(SystemTabViewModel.feedbackState(session: model) == nil)
        model.uiLanguage = .en
        #expect(model.settingsErrorMessage == model.tr("app.settings.error.last_proxy_port"))
        #expect(!TestController.calls.contains("PATCH /configs"))

        // An intentional replacement still works, even with the proxy enabled.
        let backup = Data(#"{"mixed-port":0,"port":8110,"socks-port":0,"mode":"rule","log-level":"info"}"#.utf8)
        TestController.reply(.afterTargetChange(Data()) {
            TestController.reply(.http(200, backup), to: "GET /configs")
        }, to: "PATCH /configs")
        model.settingsMixedPort = "0"
        model.settingsPort = "8110"
        await model.applyProxyPorts()
        let http = AppViewModel.resolveSystemProxyPorts(mixedPort: 0, httpPort: 8110, socksPort: nil)
        let saved = try String(contentsOf: env.config, encoding: .utf8)
        #expect(saved.contains("mixed-port: 0") && saved.contains("\nport: 8110"))
        #expect(model.mixedPort == 0 && model.port == 8110)
        #expect(model.settingsErrorMessage == nil && proxy.snapshot.current == http)
    }

    @Test func dailyLastPortCheckIsScopedToTheManagedMachine() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let localFile = try Data(contentsOf: env.config)
        let ports = SystemProxyPorts.resolve(mixedPort: nil, httpPort: nil, socksPort: 1080)
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: ports)
        let remote = RemoteMachine(name: "Test", host: "remote.invalid")
        model.remoteMachineStore.addMachine(remote)
        model.remoteMachineStore.selectTarget(.remote(remote))
        model.controller = remote.controllerAddress
        model.ensureAPIClient()
        #expect(!model.requiresSystemProxyListener)
        try await model.enableManagedSystemProxy(host: remote.host, ports: ports)
        let data = Data(#"{"mixed-port":0,"port":0,"socks-port":1080,"mode":"rule","log-level":"info"}"#.utf8)
        TestController.reply(.http(200, data), to: "GET /configs")
        _ = try await model.fetchRuntimeConfigSnapshot()
        try #require(model.requiresSystemProxyListener && model.canEditCoreFlags)
        model.settingsSocksPort = "0"
        await model.applyProxyPorts()
        #expect(model.settingsFailure == .lastProxyPort && model.settingsSocksPort == "1080")
        #expect(!TestController.calls.contains("PATCH /configs"))
        #expect(try Data(contentsOf: env.config) == localFile)
        let managed = try #require(model.managedProxyTarget)
        try await model.clearManagedSystemProxy(managed)
        #expect(model.settingsFailure == nil)
    }

    @Test func dailyNoProxyAllowsDisablingLastPortButLiveReloadRequiresAListener() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let data = Data("mixed-port: 7890\nredir-port: 8010\nrules: ['MATCH,DIRECT']\n".utf8)
        try data.write(to: env.config)
        model.rememberAppliedProviderConfig(url: env.config, data: data)
        let old = Data(#"{"mixed-port":7890,"redir-port":8010,"mode":"rule","log-level":"info"}"#.utf8)
        let disabled = Data(#"{"mixed-port":0,"redir-port":8010,"mode":"rule","log-level":"info"}"#.utf8)
        TestController.reply(.http(200, old), to: "GET /configs")
        _ = try await model.fetchRuntimeConfigSnapshot()
        TestController.reply(.afterTargetChange(Data()) {
            TestController.reply(.http(200, disabled), to: "GET /configs")
        }, to: "PATCH /configs")
        model.settingsMixedPort = "0"
        await model.applyProxyPorts()
        let saved = try Data(contentsOf: env.config)
        #expect(model.settingsErrorMessage == nil && model.mixedPort == 0)
        #expect(String(decoding: saved, as: UTF8.self).contains("mixed-port: 0"))
        let service = QuickRuleService(homeDirectory: env.config.deletingLastPathComponent())
        #expect(throws: NativeCoreSettingsService.Failure.self) {
            _ = try service.reloadPayload(saved, runtime: [:], requireProxyListener: true)
        }
        _ = try service.reloadPayload(data, runtime: [:], requireProxyListener: true)
        _ = try service.reloadPayload(saved, runtime: [:])
    }
}

extension ProxyConnectionsUXTests {
    @Test func dailyProfileSwitchDropsStaleSettingsNotice() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let b = env.config.deletingLastPathComponent().appendingPathComponent("office.yaml")
        let first = Data("external-controller: 127.0.0.1:1\nmixed-port: 7890\nlog-level: info\nrules: ['MATCH,DIRECT']\n".utf8)
        let second = Data("external-controller: 127.0.0.1:1\nmixed-port: 8123\nlog-level: error\nrules: ['MATCH,DIRECT']\n".utf8)
        try first.write(to: env.config)
        try second.write(to: b)
        model.reloadConfigFileList()
        model.rememberAppliedProviderConfig(url: env.config, data: first)
        let before = Data(#"{"mixed-port":7890,"log-level":"info","mode":"rule"}"#.utf8)
        let after = Data(#"{"mixed-port":7890,"log-level":"warning","mode":"rule"}"#.utf8)
        let office = Data(#"{"mixed-port":8123,"log-level":"error","mode":"rule"}"#.utf8)
        TestController.reply(.http(200, before), to: "GET /configs")
        _ = try await model.fetchRuntimeConfigSnapshot()
        TestController.reply(.afterTargetChange(Data()) {
            TestController.reply(.http(200, after), to: "GET /configs")
        }, to: "PATCH /configs")
        await model.applyEditableCoreSetting(.logLevel, to: "warning")
        try #require(model.settingsSavedMessage != nil)
        let saved = try String(contentsOf: env.config, encoding: .utf8)
        #expect(saved.contains("log-level: warning"))
        TestController.reply(.http(200, office), to: "GET /configs")
        TestController.reply(.http(200, Data(#"{"providers":{}}"#.utf8)), to: "GET /providers/rules")
        TestController.reply(.http(200, Data(#"{"rules":[]}"#.utf8)), to: "GET /rules")
        await model.selectConfigFile(named: b.lastPathComponent)
        try #require(model.isSelectedRoutingConfig(b))
        #expect(model.settingsSavedMessage == nil && model.settingsErrorMessage == nil)
        #expect(model.controllerSession.settingsFeedbackClearTask == nil)
        #expect(model.settingsLogLevel == "error" && model.settingsMixedPort == "8123")
        #expect(try Data(contentsOf: b) == second)
    }
}

extension ProxyConnectionsUXTests {
    @Test func dailySelectionKeepsUnconfirmedRowsAndReportsTrueCounts() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let rows = [connection("a"), connection("b"), connection("c")]
        let list = ConnectionsViewModel()
        list.togglePause(currentConnections: rows)
        TestController.reply(.http(500), to: "DELETE /connections/a")
        TestController.reply(.offline, to: "DELETE /connections/b")
        await list.disconnect(.selection(["a", "b"]), using: model)
        #expect(list.pausedTotalCount == 3)
        let none = model.tr("log.connections.batch_result", 0, 2)
        #expect(model.errorLogs.first?.message == none && model.errorLogs.first?.level == "error")
        #expect(model.statusItemBanner?.primaryDetail == none)

        await list.disconnect(.selection(["b", "c", "c"]), using: model)
        await list.updateVisibleConnections(from: rows) { $0.id }.value
        #expect(list.visibleRows.map(\.id) == ["a", "b"])
        #expect(TestController.calls.filter { $0 == "DELETE /connections/c" }.count == 1)
        let partial = model.tr("log.connections.batch_result", 1, 1)
        #expect(model.errorLogs.first?.message == partial && model.statusItemBanner?.primaryDetail == partial)
        TestController.reply(.http(204), to: "DELETE /connections/b")
        await list.disconnect(.selection(["b"]), using: model)
        #expect(list.pausedTotalCount == 1)
        #expect(model.errorLogs.first?.message == model.tr("log.connections.batch_result", 1, 0))
        #expect(model.errorLogs.first?.level == "info")
    }

    @Test func dailyPausedSingleAndAllWaitForSuccessAndDoNotChangeANewSnapshot() async throws {
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let list = ConnectionsViewModel()
        let rows = [connection("a"), connection("b")]
        list.togglePause(currentConnections: rows)
        TestController.reply(.http(500), to: "DELETE /connections")
        TestController.reply(.offline, to: "DELETE /connections/a")
        await list.disconnect(.all, using: model)
        await list.disconnect(.one("a"), using: model)
        #expect(list.pausedTotalCount == 2)

        TestController.reply(.hold, to: "DELETE /connections/a")
        let pending = Task { await list.disconnect(.one("a"), using: model) }
        try await waitForHeldRequest()
        #expect(list.pausedTotalCount == 2)
        list.togglePause(currentConnections: [])
        list.togglePause(currentConnections: rows)
        TestController.releaseHeldRequest()
        await pending.value
        #expect(list.pausedTotalCount == 2)
        await list.disconnect(.one("b"), using: model)
        #expect(list.pausedTotalCount == 1)
        TestController.reply(.http(204), to: "DELETE /connections")
        await list.disconnect(.all, using: model)
        #expect(list.pausedTotalCount == 0)
    }
}

extension ProxyConnectionsUXTests {
    @Test func dailyHoverRequiresDwellAndPreservesTheSecondaryColumnPath() async throws {
        let intent = SubgroupHoverIntent()
        var expanded: String?
        func hover(_ node: String, _ hovering: Bool, nested: Bool = true) {
            intent.update(node: node, nested: nested, hovering: hovering, expanded: expanded) { expanded = $0 }
        }

        hover("JP", true)
        let departed = try #require(intent.task)
        try await Task.sleep(for: .milliseconds(30))
        hover("JP", false)
        await departed.value
        #expect(departed.isCancelled && expanded == nil)

        hover("JP", true)
        hover("US", true)
        let dwell = try #require(intent.task)
        hover("JP", false) // late mouse exit from a different row
        await dwell.value
        #expect(expanded == "US")
        hover("US", false)
        #expect(expanded == "US")

        hover("direct", true, nested: false)
        let collapse = try #require(intent.task)
        hover("direct", false, nested: false)
        #expect(!collapse.isCancelled)
        intent.cancel() // pointer reached the secondary column
        await collapse.value
        #expect(expanded == "US")
        hover("direct", true, nested: false)
        await intent.task?.value
        #expect(expanded == nil)
    }
}

extension ProxyConnectionsUXTests {
    // Never order the window on screen or send system events. Exercise the actual SwiftUI
    // tree with a synthetic controller and a temporary defaults suite.
    @MainActor
    private final class OffscreenPanel {
        let window: NSWindow
        let host: NSView

        init(_ content: some View, size: CGSize) {
            let frame = NSRect(origin: .zero, size: size)
            host = NSHostingView(rootView: content.frame(width: size.width, height: size.height, alignment: .topLeading))
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = frame
        }

        func close() {
            window.contentView = nil
            window.close()
        }

        func find<T: NSView>(_ type: T.Type, in view: NSView? = nil, matching: (T) -> Bool = { _ in true }) -> T? {
            let parent = view ?? host
            if let candidate = parent as? T, matching(candidate) { return candidate }
            for child in parent.subviews {
                if let result = find(type, in: child, matching: matching) { return result }
            }
            return nil
        }

        func settle() async throws -> NSScrollView {
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(65))
            }
            host.layoutSubtreeIfNeeded()
            return try #require(find(NSScrollView.self) { ($0.documentView?.frame.height ?? 0) > $0.contentSize.height + 35 })
        }

        func waitForSelection() async throws -> NSScrollView {
            let deadline = ContinuousClock.now + .seconds(3)
            var last: NSScrollView?
            repeat {
                host.layoutSubtreeIfNeeded()
                last = find(NSScrollView.self) { ($0.documentView?.frame.height ?? 0) > 2000 }
                if let last, last.documentVisibleRect.minY > 2000 { return last }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            let visible = last?.documentVisibleRect ?? .zero
            let height = last?.documentView?.frame.height ?? 0
            try #require(visible.minY > 2000, "Initial selection missing, visible \(visible), height \(height)")
            return try #require(last)
        }

        func scroll(_ view: NSScrollView, to y: CGFloat) {
            view.contentView.scroll(to: NSPoint(x: 0, y: y))
            view.reflectScrolledClipView(view.contentView)
        }
    }

    @Test func scrollIndicatorGuardTouchesOnlyItsOwnScrollView() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let outer = try #require(window.contentView)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 150, height: 150))
        let sibling = NSScrollView(frame: NSRect(x: 160, y: 0, width: 150, height: 150))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 320))
        let marker = PanelScrollIndicatorGuard.Marker()
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        sibling.hasVerticalScroller = true
        outer.addSubview(scroll)
        outer.addSubview(sibling)
        document.addSubview(marker)
        try await Task.sleep(for: .milliseconds(20))
        #expect(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller)
        #expect(sibling.hasVerticalScroller)
    }

    @Test(arguments: [420.0, 640.0])
    func dailyTabSwitchRemembersEachPageIndependently(height: Double) async throws {
        _ = NSApplication.shared
        let env = try environment()
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        model.activeMenuTab = .system
        model.isPanelPresented = false
        let groups = (0..<14).map { ProxyGroup(name: "Manual-\($0)", type: "Selector", now: "a", all: ["a", "b"]) }
        let dict = Dictionary(uniqueKeysWithValues: groups.map { group in
            (group.name, ["name": group.name, "type": "Selector", "now": "a", "all": group.all] as [String: Any])
        })
        let payload = try JSONSerialization.data(withJSONObject: ["proxies": dict])
        TestController.reply(.http(200, payload), to: "GET /proxies")
        model.proxyGroups = groups
        let size = CGSize(width: MenuBarLayoutTokens.panelWidth, height: height)
        let layout = PopoverLayoutModel(maxPanelHeight: size.height, preferredPanelHeight: size.height)
        let content = MenuBarRootView()
            .environmentObject(model).environmentObject(model.proxyStore).environmentObject(model.trafficStore)
            .environmentObject(model.connectionsStore).environmentObject(model.logsStore).environmentObject(model.remoteMachineStore)
            .environmentObject(layout).environment(\.proxyGroupIconCache, model.proxyGroupIconCache).defaultAppStorage(model.defaults)
        let panel = OffscreenPanel(content, size: size)
        defer { panel.close() }
        let first = try await panel.settle()
        #expect(!first.hasVerticalScroller && !first.hasHorizontalScroller)
        panel.scroll(first, to: 250)
        let system = try await panel.settle()
        try #require(abs(system.documentVisibleRect.minY - 250) < 2)
        model.setActiveMenuTab(.proxy)
        let proxy = try await panel.settle()
        #expect(proxy !== first)
        #expect(!proxy.hasVerticalScroller && !proxy.hasHorizontalScroller)
        #expect(abs(proxy.documentVisibleRect.minY) < 2)
        panel.scroll(proxy, to: 180)
        let scrolled = try await panel.settle()
        try #require(abs(scrolled.documentVisibleRect.minY - 180) < 2)
        model.setActiveMenuTab(.system)
        let back = try await panel.settle()
        #expect(abs(back.documentVisibleRect.minY - 250) < 2)
        model.setActiveMenuTab(.proxy)
        let again = try await panel.settle()
        #expect(abs(again.documentVisibleRect.minY - 180) < 2)

        // Unlike the static tabs, these rows load asynchronously after the tab appears.
        guard height == 640 else { return }
        model.errorLogs = (1...40).map { AppErrorLogEntry(source: .miholens, level: "info", message: "row \($0)") }
        let connections = (1...40).map { connection("test-\($0)", host: "test.invalid") }
        for tab in [RootTab.logs, .connections] {
            model.setActiveMenuTab(tab)
            if tab == .connections { model.connectionsStore.applySnapshot(connections) }
            let start = try await panel.settle()
            #expect(abs(start.documentVisibleRect.minY) < 2)
            panel.scroll(start, to: 300)
            let moved = try await panel.settle()
            try #require(abs(moved.documentVisibleRect.minY - 300) < 2)
            model.setActiveMenuTab(.system)
            _ = try await panel.settle()
            model.setActiveMenuTab(tab)
            if tab == .connections { model.connectionsStore.applySnapshot(connections) }
            let restored = try await panel.settle()
            let restoredY = restored.documentVisibleRect.minY
            #expect(abs(restoredY - 300) < 2, "Restore \(tab) after async rows")
        }
    }

    @Test func dailyNodeSearchStartsAtTopAndRestoresUnfilteredScroll() async throws {
        _ = NSApplication.shared
        let nodes = (0..<120).map { ($0 < 60 ? "JP-" : "US-") + String($0) }
        let content = FoldableNodesList(nodes: nodes, folded: [], timedOut: [], language: .en,
                                        typeForNode: { _ in nil }, delayForNode: { _ in nil },
                                        embedsScrollView: true, selectedNode: "US-110") { node in
            Text(verbatim: node).frame(height: 28)
        }
        let panel = OffscreenPanel(content, size: CGSize(width: 308, height: 320))
        defer { panel.close() }
        let initial = try await panel.waitForSelection()
        try #require(initial.documentVisibleRect.minY > 2000)
        panel.scroll(initial, to: 2150)
        let before = try await panel.settle()
        try #require(abs(before.documentVisibleRect.minY - 2150) < 2)
        let field = try #require(panel.find(NSTextField.self) { $0.isEditable })
        func search(_ query: String) {
            field.stringValue = query
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        }

        search("JP")
        let jp = try await panel.settle()
        try #require(abs((jp.documentView?.frame.height ?? 0) - 1680) < 2)
        #expect(abs(jp.documentVisibleRect.minY) < 2)
        panel.scroll(jp, to: 930)
        let moved = try await panel.settle()
        #expect(abs(moved.documentVisibleRect.minY - 930) < 2)
        search("US")
        let us = try await panel.settle()
        #expect(abs(us.documentVisibleRect.minY) < 2)
        #expect(panel.find(NSTextField.self) { $0.isEditable } === field)
        search("")
        let cleared = try await panel.settle()
        #expect(abs((cleared.documentView?.frame.height ?? 0) - 3360) < 2)
        #expect(abs(cleared.documentVisibleRect.minY - 2150) < 2)
    }

    @Test func initialSelectionScrollGeometryAndDeferredLayoutPositioning() async throws {
        _ = NSApplication.shared
        let nodes = (0..<120).map { ($0 < 60 ? "JP-" : "US-") + String($0) }
        let targetFraction = try #require(
            FoldableNodesList<Text>.initialSelectionCenterFraction(
                selectedNode: "US-110",
                visible: nodes,
                hasFoldedSection: false))
        #expect(abs(PanelScrollCheckpoint.initialScrollY(
            centerFraction: targetFraction,
            documentHeight: 3360,
            viewportHeight: 260) - 2964) < 0.5)
        let firstFraction = try #require(
            FoldableNodesList<Text>.initialSelectionCenterFraction(
                selectedNode: "JP-0",
                visible: nodes,
                hasFoldedSection: false))
        #expect(PanelScrollCheckpoint.initialScrollY(
            centerFraction: firstFraction,
            documentHeight: 3360,
            viewportHeight: 260) == 0)
        let lastFraction = try #require(
            FoldableNodesList<Text>.initialSelectionCenterFraction(
                selectedNode: "US-119",
                visible: nodes,
                hasFoldedSection: false))
        #expect(abs(PanelScrollCheckpoint.initialScrollY(
            centerFraction: lastFraction,
            documentHeight: 3360,
            viewportHeight: 260) - 3100) < 0.5)
        let foldedFraction = try #require(
            FoldableNodesList<Text>.initialSelectionCenterFraction(
                selectedNode: "US-110",
                visible: nodes,
                hasFoldedSection: true))
        #expect(foldedFraction < targetFraction)
        #expect(FoldableNodesList<Text>.initialSelectionCenterFraction(
            selectedNode: "Missing",
            visible: nodes,
            hasFoldedSection: false) == nil)
        #expect(PanelScrollCheckpoint.initialScrollY(
            centerFraction: targetFraction,
            documentHeight: 200,
            viewportHeight: 260) == 0)

        final class FlippedDocumentView: NSView {
            override var isFlipped: Bool { true }
        }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 308, height: 260),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let outer = try #require(window.contentView)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 308, height: 260))
        let document = FlippedDocumentView(frame: NSRect(x: 0, y: 0, width: 308, height: 0))
        let offset = PanelScrollOffset()
        var readyCalls = 0
        let marker = PanelScrollCheckpoint.Marker()
        marker.initialCenterFraction = targetFraction
        marker.onReady = { readyCalls += 1 }
        marker.position = offset
        scroll.documentView = document
        document.addSubview(marker)
        outer.addSubview(scroll)

        // Document starts empty: marker must wait instead of consuming initial positioning early.
        try await Task.sleep(for: .milliseconds(30))
        #expect(readyCalls == 0)
        #expect(!offset.didPositionInitialSelection)

        document.frame = NSRect(x: 0, y: 0, width: 308, height: 3360)
        let deadline = ContinuousClock.now + .seconds(2)
        while readyCalls == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(readyCalls == 1)
        #expect(offset.didPositionInitialSelection)
        #expect(abs(scroll.documentVisibleRect.minY - 2964) < 2)
        #expect(abs(offset.y - 2964) < 2)

        // Returning to top and re-attaching must respect top position and not re-run initial jump.
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(abs(offset.y) < 2)
        marker.removeFromSuperview()
        let second = PanelScrollCheckpoint.Marker()
        second.initialCenterFraction = targetFraction
        second.onReady = { readyCalls += 1 }
        second.position = offset
        document.addSubview(second)
        try await Task.sleep(for: .milliseconds(40))
        #expect(readyCalls == 1)
        #expect(abs(scroll.documentVisibleRect.minY) < 2)
    }
}
