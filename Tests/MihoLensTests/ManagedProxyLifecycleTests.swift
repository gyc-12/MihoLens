import Foundation
import os
import Testing
@testable import MihoLens

final class SimulatedProxy: SystemProxyServicing {
    struct State {
        var current: SystemProxyPorts?
        var host = "127.0.0.1"
        var installed = true
        var attempts = 0
    }

    let state = OSAllocatedUnfairLock(initialState: State())
    var snapshot: State { state.withLock { $0 } }

    @discardableResult
    func enable(host: String, ports: SystemProxyPorts, onlyIfDisabled: Bool = false) async throws -> Bool {
        state.withLock {
            if onlyIfDisabled, $0.current != nil { return false }
            $0.host = host
            $0.current = ports
            return true
        }
    }

    func clearIfMatching(_ target: ManagedProxyTarget) async throws -> Bool {
        guard snapshot.installed else { throw SystemProxyServiceError.helperNotRegistered }
        return clearBlocking(target, timeout: 0)
    }

    func clearBlocking(_ target: ManagedProxyTarget, timeout: TimeInterval) -> Bool {
        state.withLock { state in
            state.attempts += 1
            guard state.installed, state.host == target.host, state.current == target.ports else { return false }
            state.current = nil
            return true
        }
    }

    func readExceptionsList() async throws -> [String] { [] }
    func setExceptionsList(_ exceptions: [String]) async throws {}
    func readHelperHealthSnapshot() async -> SystemProxyHelperHealthSnapshot {
        .init(helperInstalled: snapshot.installed, processRunning: snapshot.installed, failureReason: nil, rawMessage: nil)
    }
    func isConfigured(host: String, ports: SystemProxyPorts) async throws -> Bool {
        snapshot.host == host && snapshot.current == ports
    }
}

@MainActor
struct ManagedProxyLifecycleTests {
    private let ports = SystemProxyPorts(httpPort: 7890, httpsPort: 7890, socksPort: 7891)

    @Test(arguments: [false, true])
    func crashCleansLocalProxyIndependentlyOfActivePanel(remote: Bool) async throws {
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(systemProxy: proxy)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: ports)
        model.isSystemProxyEnabled = true
        model.appliedProviderConfig = AppliedProviderConfig(url: env.config, data: Data(), status: .stopped)
        model.apiStatus = .healthy
        if remote {
            let machine = RemoteMachine(name: "Remote", host: "remote.invalid")
            model.remoteMachineStore.addMachine(machine)
            model.remoteMachineStore.selectTarget(.remote(machine))
            model.mixedPort = 1234
            model.isTunEnabled = true
            model.acquisition.mediumFrequencyTask = Task {}
        }
        await model.handleLocalCoreTermination(code: 1)
        #expect(proxy.snapshot.current == nil && proxy.snapshot.attempts == 1)
        #expect(model.appliedProviderConfig == nil && model.managedProxyTarget == nil)
        #expect(model.pendingCoreFeatureRecoveryState?.systemProxyEnabled == true)
        #expect(model.pendingCoreFeatureRecoveryState?.tunEnabled == false)
        #expect(model.apiStatus == (remote ? .healthy : .failed))
        #expect(model.statusText == (remote ? "Running" : "Failed"))
        #expect((model.acquisition.mediumFrequencyTask != nil) == remote)
        #expect(model.isTunEnabled == remote)
    }

    @Test(arguments: [false, true])
    func externalTakeoverPreservedOnStopAndQuit(quit: Bool) async throws {
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore(), systemProxy: proxy)
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: ports)
        model.isSystemProxyEnabled = true
        let external = SystemProxyPorts(httpPort: 7890, httpsPort: 7890, socksPort: 8080)
        proxy.state.withLock { $0.current = external }
        if quit { model.shutdownForTermination() } else { await model.stopCore() }
        #expect(proxy.snapshot.current == external)
        #expect(model.pendingCoreFeatureRecoveryState?.systemProxyEnabled != true)
        #expect(!env.defaults.bool(forKey: model.systemProxyEnabledOnQuitKey))
    }

    @Test(arguments: [false, true])
    func matchingLocalTargetIsClearedOnStopAndQuit(quit: Bool) async throws {
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(coreOverride: DiagnosticsTestCore(), systemProxy: proxy)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: ports)
        model.mixedPort = 1234
        if quit { model.shutdownForTermination() } else { await model.stopCore() }
        #expect(proxy.snapshot.current == nil && proxy.snapshot.attempts == 1)
        #expect(model.managedProxyTarget == nil)
        if quit {
            #expect(env.defaults.bool(forKey: model.systemProxyEnabledOnQuitKey))
        } else {
            #expect(model.pendingCoreFeatureRecoveryState?.systemProxyEnabled == true)
        }
    }

    @Test func unownedProxyAndRemoteProxySurviveTermination() async throws {
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(systemProxy: proxy)
        defer { env.clean() }
        let model = env.model
        proxy.state.withLock { $0.current = ports }
        model.isTunEnabled = true
        model.isSystemProxyEnabled = true
        await model.stopCore()
        let machine = RemoteMachine(name: "Remote", host: "remote.invalid")
        model.remoteMachineStore.addMachine(machine)
        model.remoteMachineStore.selectTarget(.remote(machine))
        try await model.enableManagedSystemProxy(host: machine.host, ports: ports)
        model.shutdownForTermination()
        #expect(proxy.snapshot.current == ports && proxy.snapshot.attempts == 0)
    }

    @Test func observedTakeoverReleasesOwnershipEvenIfAddressLaterMatches() async throws {
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(systemProxy: proxy)
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: ports)
        try await proxy.enable(host: "external.invalid", ports: ports)
        await model.refreshSystemProxyStatus()
        #expect(model.managedProxyTarget == nil && !model.isSystemProxyEnabled)
        try await proxy.enable(host: "127.0.0.1", ports: ports)
        model.shutdownForTermination()
        #expect(proxy.snapshot.attempts == 0 && proxy.snapshot.current == ports)
    }

    @Test func missingHelperReportsCleanupFailureAndManualRetrySkipsDeadCore() async throws {
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(systemProxy: proxy)
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        model.controller = "127.0.0.1:1"
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: ports)
        model.isSystemProxyEnabled = true
        proxy.state.withLock { $0.installed = false }
        let message = await model.handleLocalCoreTermination(code: 2)
        let hint = try #require(model.systemProxyOpenFailureHint)
        #expect(message.contains(hint) && proxy.snapshot.current == ports)
        // Retrying manual disable while cleanup still fails must preserve a visible cleanup failure hint.
        await model.toggleSystemProxy(false)
        #expect(model.isSystemProxyEnabled && model.systemProxyOpenFailureHint != nil)
        proxy.state.withLock { $0.installed = true }
        await model.toggleSystemProxy(false)
        #expect(model.apiClient == nil && !model.isSystemProxyEnabled && model.systemProxyOpenFailureHint == nil)
        #expect(model.pendingCoreFeatureRecoveryState == nil && proxy.snapshot.current == nil)
    }
}
