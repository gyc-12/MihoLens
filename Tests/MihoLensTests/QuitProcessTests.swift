import AppKit
import Foundation
import Testing

@testable import MihoLens

/// The only exit here is in Swift Testing's isolated child. Never launch or quit the installed app.
@MainActor
struct QuitProcessTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"] != nil))
    func quitThroughStatusMenuKeepsActualCoreAndReopensSamePID() async throws {
        if let parent = ProcessInfo.processInfo.environment["MIHOLENS_TEST_QUIT_PARENT"] {
            let home = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            guard parent == String(getppid()), home.lastPathComponent.hasPrefix("native-rule-ui-"),
                  home.deletingLastPathComponent().resolvingSymlinksInPath().path ==
                    FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path else {
                throw CocoaError(.executableNotLoadable)
            }
            try await Self.quitIsolatedChild(home: home)
            return
        }
        let binary = try #require(ProcessInfo.processInfo.environment["MIHOLENS_TEST_MIHOMO"])
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(realCoreBinary: binary, systemProxy: proxy)
        let model = env.model
        let home = env.home
        let directory = model.workingDirectoryManager
        let evidence = home.appendingPathComponent("probe-identity")
        defer {
            model.cancelOwnedTasks()
            model.processManager.stopImmediately()
            if let bytes = try? Data(contentsOf: evidence),
               let child = try? JSONDecoder().decode(BackgroundCoreIdentity.self, from: bytes), child.matches(directory) {
                _ = Darwin.kill(child.pid, SIGTERM)
            }
            env.clean()
        }
        let port = try NativeRuleReloadIntegrationTests().availablePort()
        var proxyPort = try NativeRuleReloadIntegrationTests().availablePort()
        while proxyPort == port { proxyPort = try NativeRuleReloadIntegrationTests().availablePort() }
        let yaml = """
            mixed-port: \(proxyPort)
            allow-lan: false
            external-controller: 127.0.0.1:\(port)
            secret: "test-only-token"
            mode: rule
            log-level: debug
            ipv6: false
            tun: {enable: false}
            rules: ['MATCH,DIRECT']
            """
        try Data(yaml.utf8).write(to: env.config)
        // Run AppKit on the main thread in a separate SwiftPM test host, not a worker thread.
        let args = CommandLine.arguments
        let bundleIndex = try #require(args.firstIndex(of: "--test-bundle-path"))
        let bundle = args[bundleIndex + 1]
        let host = Process()
        host.executableURL = URL(fileURLWithPath: args[0])
        host.arguments = [
            "--test-bundle-path", bundle, "--filter", "quitThroughStatusMenuKeepsActualCoreAndReopensSamePID",
            "--testing-library", "swift-testing",
        ]
        host.currentDirectoryURL = home
        var environment = ProcessInfo.processInfo.environment
        environment["MIHOLENS_TEST_QUIT_PARENT"] = String(getpid())
        host.environment = environment
        try host.run()
        defer { if host.isRunning { host.terminate() } }
        let prompting = home.appendingPathComponent("prompting")
        for _ in 0..<300 {
            if FileManager.default.fileExists(atPath: prompting.path) || !host.isRunning { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(host.isRunning && FileManager.default.fileExists(atPath: prompting.path))
        let probe = Process()
        let output = Pipe()
        let ready = home.appendingPathComponent("ready")
        let done = home.appendingPathComponent("done")
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Scripts/probe_native_rule_reload.py")
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        probe.arguments = [script.path, String(proxyPort), ready.path, done.path]
        probe.standardOutput = output
        try probe.run()
        defer { if probe.isRunning { probe.terminate() } }
        for _ in 0..<200 where host.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        try #require(!host.isRunning)
        try #require(host.terminationStatus == 0)
        let child = try JSONDecoder().decode(BackgroundCoreIdentity.self, from: Data(contentsOf: evidence))
        try #require(child.matches(directory))
        let record = try #require(BackgroundCoreRecord.read(in: directory))
        #expect(record.identity == child)
        let saved = try String(contentsOf: BackgroundCoreRecord.url(in: directory), encoding: .utf8)
        #expect(!saved.contains("test-only-token"))
        // Exercise logging after the UI process is gone: an unconsumed/closed pipe would stall or exit.
        let client = MihomoAPIService(controller: "127.0.0.1:\(port)", secret: "test-only-token")
        // The existing loopback probe opens TCP *before* the quit. The policy switch
        // verifies that the same connection is still alive, not a transparent reconnect.
        let reject = yaml.replacingOccurrences(of: "MATCH,DIRECT", with: "MATCH,REJECT")
        try await client.requestNoResponse(.putConfigs(force: false, path: "", payload: reject))
        try Data("done".utf8).write(to: done)
        for _ in 0..<100 where probe.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        try #require(!probe.isRunning)
        let report = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        print("Quit continuity probe:", report)
        try #require(probe.terminationStatus == 0)
        for _ in 0..<12 {
            try await client.requestNoResponse(.putConfigs(force: false, path: env.config.path, payload: nil))
        }
        try #require(child.matches(directory))
        // Even a matching path and PID must not be enough if this is a different process lifetime.
        let stale = BackgroundCoreIdentity(pid: child.pid, seconds: child.seconds - 1, microseconds: child.microseconds)
        try BackgroundCoreRecord(identity: stale, context: record.context).save(in: directory)
        let unrelated = MihomoProcessManager(workingDirectoryManager: directory)
        #expect(unrelated.resumeBackgroundCore() == .none)
        unrelated.stopImmediately()
        try #require(child.matches(directory))
        try record.save(in: directory)
        let target = try #require(record.context.proxy)
        try await proxy.enable(host: target.host, ports: target.ports)
        env.defaults.set(env.config.path, forKey: model.lastSuccessfulConfigPathKey)
        model.start()
        try #require(model.processManager.status == .running(pid: child.pid))
        try #require(model.appliedProviderConfig?.data == Data(yaml.utf8))
        await model.controllerSession.startupRefreshTask?.value
        #expect(model.isSystemProxyEnabled && model.managedProxyTarget == target && proxy.snapshot.attempts == 0)
        let _: VersionInfo = try await model.clientOrThrow().request(.version)
        let unchanged = try await model.processManager.start(configPath: env.config.path, controller: model.controller)
        #expect(unchanged == .running(pid: child.pid))
        model.quitBehavior = .keepCore
        try #require(model.confirmUserQuit(ask: { $0.keepRunning }))
        model.shutdownForTermination()
        #expect(child.matches(directory) && proxy.snapshot.attempts == 0)

        let finalManager = MihomoProcessManager(workingDirectoryManager: directory)
        let second = try NativeRuleTestEnvironment(coreOverride: finalManager, systemProxy: proxy, reopening: home)
        defer { second.model.cancelOwnedTasks(); finalManager.stopImmediately() }
        try #require(second.model.resumeBackgroundCoreIfPresent())
        #expect(second.model.processManager.status == .running(pid: child.pid))
        second.model.quitBehavior = .stopCore
        try #require(second.model.confirmUserQuit(ask: { !$0.keepRunning && $0.localPID == child.pid }))
        second.model.shutdownForTermination()
        #expect(!child.matches(directory) && proxy.snapshot.attempts == 1 && proxy.snapshot.current == nil)
        #expect(BackgroundCoreRecord.read(in: directory) == nil)
    }

    private static func quitIsolatedChild(home: URL) async throws {
        let directory = WorkingDirectoryManager(homeDirectory: home)
        let process = MihomoProcessManager(workingDirectoryManager: directory)
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(coreOverride: process, systemProxy: proxy, reopening: home)
        let model = env.model
        let bytes = try Data(contentsOf: env.config)
        let controller = model.applyExternalControllerFromSelectedConfigFile(configPath: env.config.path, data: bytes)
        let status = try await process.startAsync(configPath: env.config.path, controller: controller)
        guard case let .running(pid) = status,
              let identity = BackgroundCoreIdentity.capture(pid: pid, binary: directory.managedMihomoBinaryURL)
        else { process.stopImmediately(); throw CocoaError(.executableNotLoadable) }
        try JSONEncoder().encode(identity).write(to: home.appendingPathComponent("probe-identity"))
        try await CoreLifecycleCoordinator.waitForController(model.clientOrThrow(), process: process, expected: status)
        model.rememberAppliedProviderConfig(url: env.config, data: bytes)
        model.quitBehavior = .keepCore
        model.isPanelPresented = true
        let config: ConfigSnapshot = try await model.clientOrThrow().request(.getConfigs)
        let ports = model.systemProxyPorts(from: config)
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: ports)
        var prompts = 0
        let delegate = MihoLensAppDelegate(appViewModel: model) { impact in
            prompts += 1
            return prompts == 2 && impact.localPID == pid && impact.keepRunning
        }
        let app = NSApplication.shared
        app.delegate = delegate
        defer { withExtendedLifetime(delegate) {} }
        let menu = CompactMenu(items: StatusItemController.makeQuickMenuItems(appViewModel: model) {})
        let quitIndex = menu.menu.indexOfItem(withTitle: model.tr("ui.action.quit"))
        menu.performAction(at: quitIndex)
        for _ in 0..<100 where prompts == 0 { try await Task.sleep(for: .milliseconds(10)) }
        guard prompts == 1, model.isPanelPresented, proxy.snapshot.attempts == 0, process.isRunning else {
            throw CocoaError(.userCancelled)
        }
        try Data("ready".utf8).write(to: home.appendingPathComponent("prompting"))
        let ready = home.appendingPathComponent("ready")
        for _ in 0..<300 {
            if FileManager.default.fileExists(atPath: ready.path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard FileManager.default.fileExists(atPath: ready.path) else { throw URLError(.timedOut) }
        await model.quitApp()
        // A confirmed request must actually terminate this test process, not merely hide windows.
        throw CocoaError(.userCancelled)
    }
}
