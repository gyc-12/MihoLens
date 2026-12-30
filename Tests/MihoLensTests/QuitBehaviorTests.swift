import AppKit
import Foundation
import Testing

@testable import MihoLens

private final class QuitTestCore: BackgroundCoreManaging, @unchecked Sendable {
    var status = CoreLifecycleStatus.running(pid: 23456)
    var isRunning: Bool {
        if case .running = self.status { return true }
        return false
    }
    var detectedBinaryPath: String? { nil }
    var stopped = false
    var handoff: BackgroundCoreContext?
    var handoffError: (any Error)?
    func validateConfigAsync(configPath: String) async throws {}
    func startAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus { self.status }
    func restartAsync(configPath: String, controller: String) async throws -> CoreLifecycleStatus { self.status }
    func stop() { self.stopped = true; self.status = .stopped }
    func stopAsync() async { self.stopImmediately() }
    func leaveRunning(pid: Int32, context: BackgroundCoreContext) throws {
        guard self.status == .running(pid: pid) else { throw BackgroundCoreHandoffFailure.unavailable }
        if let handoffError { throw handoffError }
        self.handoff = context
    }
    var expiredTarget: ManagedProxyTarget?
    func resumeBackgroundCore() -> BackgroundCoreResumption {
        if let expiredTarget { return .expired(expiredTarget) }
        return self.handoff.map(BackgroundCoreResumption.running) ?? .none
    }
}

@MainActor
struct QuitBehaviorTests {
    private let ports = SystemProxyPorts.resolve(mixedPort: 7890, httpPort: nil, socksPort: nil)

    @Test func preferenceIsLocalPersistentAndDefaultsToStopping() throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.clean() }
        let original = try Data(contentsOf: env.config)
        #expect(env.model.quitBehavior == .stopCore)
        env.model.quitBehavior = .keepCore
        let reopened = try NativeRuleTestEnvironment(defaults: env.defaults)
        defer { reopened.clean() }
        #expect(reopened.model.quitBehavior == .keepCore)
        #expect(try Data(contentsOf: env.config) == original)
        env.defaults.set("unknown", forKey: AppViewModel.quitBehaviorKey)
        let future = try NativeRuleTestEnvironment(defaults: env.defaults)
        defer { future.clean() }
        #expect(future.model.quitBehavior == .stopCore)
    }

    @Test(arguments: QuitBehavior.allCases)
    func cancelLeavesPanelProxyAndCoreUntouched(_ behavior: QuitBehavior) async throws {
        let core = QuitTestCore()
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(coreOverride: core, systemProxy: proxy)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        model.quitBehavior = behavior
        model.isPanelPresented = true
        model.isTunEnabled = true
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: self.ports)
        let session = model.controllerSessionID
        let delegate = MihoLensAppDelegate(appViewModel: model) { impact in
            let alert = model.quitAlert(impact)
            model.configureModalWindow(alert.window)
            #expect(alert.window.level.rawValue > NSWindow.Level.statusBar.rawValue)
            #expect(alert.window.collectionBehavior.contains(.moveToActiveSpace))
            #expect(alert.window.canBecomeKey)
            #expect(model.hasPresentedSheetContext)
            for hasSidePopover in [false, true] {
                #expect(StatusItemController.resolveShortcutAction(
                    keyCode: 53, characters: nil, modifiers: [], isPinned: false,
                    hasAttachedSheet: model.hasPresentedSheetContext, hasSidePopover: hasSidePopover,
                    isEditingText: false, currentTab: .proxy) == nil)
            }
            #expect(!StatusItemController.shouldDismissPopoverOnOutsideClick(
                isPinned: false, hasAttachedSheet: false,
                hasModalEditorContext: model.hasPresentedSheetContext, isReadingBrowser: false))
            #expect(alert.buttons.count == 2)
            #expect(alert.buttons.last?.keyEquivalent == "\u{1b}")
            #expect(alert.buttons.first?.title == model.tr(impact.keepRunning ? "app.quit.action.keep" : "app.quit.action.stop"))
            #expect(alert.informativeText.contains(model.tr(impact.keepRunning ? "app.quit.proxy.keep" : "app.quit.proxy.stop")))
            #expect(alert.informativeText.contains(model.tr(impact.keepRunning ? "app.quit.tun.keep" : "app.quit.tun.stop")))
            #expect(!model.confirmUserQuit(ask: { _ in true }))
            return false
        }
        let reply = delegate.applicationShouldTerminate(NSApplication.shared)
        #expect(reply == .terminateCancel)
        #expect(!model.hasPresentedSheetContext)
        #expect(model.isPanelPresented && model.controllerSessionID == session)
        #expect(proxy.snapshot.attempts == 0 && proxy.snapshot.current == self.ports)
        #expect(!core.stopped && core.handoff == nil && core.isRunning)
    }

    @Test(arguments: [false, true])
    func quitPromptTemporarilyRemovesOccludingPanels(isPinned: Bool) throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.clean() }
        let model = env.model
        let app = NSApplication.shared
        let panel = Self.makeInvisibleQuitProbePanel()
        let banner = Self.makeInvisibleQuitProbePanel()
        defer { panel.orderOut(nil); banner.orderOut(nil) }
        panel.collectionBehavior = isPinned ? [.canJoinAllSpaces] : [.transient, .moveToActiveSpace]
        model.isPinned = isPinned
        model.isPanelPresented = true
        panel.orderFrontRegardless()
        banner.orderFrontRegardless()
        try #require(panel.isVisible && banner.isVisible)
        let originalFrame = panel.frame
        let originalContent = panel.contentView
        let originalBehavior = panel.collectionBehavior
        let activeBefore = app.isActive
        func suspend() -> QuitPanelSuspension {
            #expect(model.isAskingToQuit)
            return QuitPanelSuspension(panel: panel, transientWindows: [banner])
        }
        let cancelled = !model.confirmUserQuit(
            ask: { _ in
                #expect(!panel.isVisible && !banner.isVisible)
                #expect(model.isPanelPresented)
                return false
            },
            suspendPanels: suspend)
        #expect(cancelled && panel.isVisible && !banner.isVisible)
        #expect(panel.contentView === originalContent && panel.frame == originalFrame)
        #expect(panel.collectionBehavior == originalBehavior && model.isPinned == isPinned)
        #expect(app.isActive == activeBefore)

        model.coreActionState = .starting
        let busyResult = model.confirmUserQuit(
            ask: { _ in Issue.record("Unexpected confirmation while busy"); return true },
            warn: { key in
                #expect(key == "app.quit.busy")
                #expect(!panel.isVisible)
            },
            suspendPanels: suspend)
        #expect(!busyResult)
        #expect(panel.isVisible)
        model.coreActionState = .idle

        let confirmed = model.confirmUserQuit(
            ask: { _ in
                #expect(!panel.isVisible)
                return true
            },
            suspendPanels: suspend)
        #expect(confirmed)
        #expect(!panel.isVisible)

        #expect(!model.confirmUserQuit(ask: { _ in false }, suspendPanels: suspend))
        #expect(!panel.isVisible)
    }

    private static func makeInvisibleQuitProbePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: -6000, y: -6000, width: 380, height: 540),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        return panel
    }

    @Test(arguments: QuitBehavior.allCases)
    func confirmationControlsOnlyLocalOwnership(_ behavior: QuitBehavior) async throws {
        let core = QuitTestCore()
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(coreOverride: core, systemProxy: proxy)
        let model = env.model
        defer { env.clean() }
        model.quitBehavior = behavior
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: self.ports)
        let remote = RemoteMachine(name: "remote", host: "remote.invalid")
        model.remoteMachineStore.addMachine(remote)
        model.remoteMachineStore.selectTarget(.remote(remote))
        model.isTunEnabled = true // Remote TUN must not be mistaken for local TUN.
        let ok = model.confirmUserQuit(ask: { impact in
            #expect(impact.remoteSelected && !impact.localTun && impact.localPID == 23456)
            #expect(model.quitAlert(impact).informativeText.contains(model.tr("app.quit.remote")))
            return true
        })
        #expect(ok && !core.stopped && proxy.snapshot.attempts == 0)
        model.shutdownForTermination()
        #expect(model.isTunEnabled)
        #expect(core.stopped == (behavior == .stopCore))
        #expect((core.handoff?.proxy?.ports == self.ports) == (behavior == .keepCore))
        #expect((proxy.snapshot.current == self.ports) == (behavior == .keepCore))
        #expect(env.defaults.bool(forKey: model.systemProxyEnabledOnQuitKey) == (behavior == .stopCore))
    }

    @Test func noCoreNeverClaimsItWillRunOrStartsIt() throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.clean() }
        let model = env.model
        model.quitBehavior = .keepCore
        let impact = model.quitImpact
        #expect(impact.localPID == nil && !impact.keepRunning)
        #expect(model.quitAlert(impact).informativeText == model.tr("app.quit.stopped"))
        #expect(model.confirmUserQuit(ask: { $0 == impact }))
        model.shutdownForTermination()
        #expect(!model.processManager.isRunning && !model.didLeaveCoreRunning)
    }

    @Test func changingBusyAndUnhandoffableStatesCancelWithoutFallback() throws {
        let core = QuitTestCore()
        let env = try NativeRuleTestEnvironment(coreOverride: core)
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        model.quitBehavior = .keepCore
        var warnings = [String]()
        model.coreActionState = .starting
        #expect(!model.confirmUserQuit(ask: { _ in Issue.record("Unexpected prompt"); return true },
                                       warn: { warnings.append($0) }))
        model.coreActionState = .idle
        #expect(!model.confirmUserQuit(ask: { _ in core.status = .running(pid: 123); return true },
                                       warn: { warnings.append($0) }))
        core.handoffError = BackgroundCoreHandoffFailure.identityUnverified
        #expect(!model.confirmUserQuit(ask: { _ in true }, warn: { warnings.append($0) }))
        let reason = BackgroundCoreHandoffFailure.identityUnverified.rawValue
        #expect(model.errorLogs.first?.message == model.tr("log.quit.core_handoff_failed", reason))
        core.handoffError = NSError(
            domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "must-not-appear-in-logs"])
        #expect(!model.confirmUserQuit(ask: { _ in true }, warn: { warnings.append($0) }))
        #expect(model.errorLogs.first?.message == model.tr("log.quit.core_handoff_failed", "unknown"))
        #expect(!model.errorLogs.contains { $0.message.contains("must-not-appear-in-logs") })
        #expect(warnings == ["app.quit.busy", "app.quit.changed", "app.quit.handoff_failed", "app.quit.handoff_failed"])
        #expect(!model.didLeaveCoreRunning && !core.stopped && core.handoff == nil)
    }

    @Test func sessionEndIsNotAnInteractiveQuit() {
        #expect(!MihoLensAppDelegate.isEndingSession(nil))
        #expect(!MihoLensAppDelegate.isEndingSession(kAEQuitAll))
        for reason in [kAELogOut, kAEReallyLogOut, kAERestart, kAEShutDown] {
            #expect(MihoLensAppDelegate.isEndingSession(reason))
        }
    }

    @Test(arguments: [false, true])
    func resumedCoreUsesVerifiedVisibilityEvenIfPollingFinishesFirst(delayedSnapshot: Bool) throws {
        let core = QuitTestCore()
        let env = try NativeRuleTestEnvironment(coreOverride: core)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        let data = try Data(contentsOf: env.config)
        core.handoff = .init(configDigest: BackgroundCoreContext.digest(url: env.config, data: data), proxy: nil)
        if delayedSnapshot { model.nativeProxyProviderDocument = nil }
        try #require(model.resumeBackgroundCoreIfPresent())
        let stale = ProxyGroupsResponse(proxies: [
            "香港节点": .init(name: "香港节点", all: ["DIRECT"], hidden: false),
            "OpenAI": .init(name: "OpenAI", all: ["DIRECT"], hidden: true),
        ])
        model.applyProxyGroupsResponse(stale, proxyProviders: [:])
        if delayedSnapshot { model.refreshNativeProxyProviderDocument() }
        for _ in 0..<2 {
            #expect(model.proxyGroups.first { $0.name == "香港节点" }?.hidden == true)
            #expect(model.proxyGroups.first { $0.name == "OpenAI" }?.hidden == false)
            model.applyProxyGroupsResponse(stale, proxyProviders: [:])
        }
        model.rememberAppliedProviderConfig(url: env.config, data: data)
        #expect(model.appliedProviderConfig?.groupVisibilityOverrides.isEmpty == true)
    }

    @Test func changedProfileCannotBeTreatedAsTheAppliedBaseline() throws {
        let core = QuitTestCore()
        let env = try NativeRuleTestEnvironment(coreOverride: core)
        defer { env.model.cancelOwnedTasks(); env.clean() }
        core.handoff = .init(configDigest: Data("not-the-same".utf8), proxy: nil)
        let model = env.model
        #expect(model.resumeBackgroundCoreIfPresent())
        #expect(model.backgroundCoreNeedsRestart && model.didAttemptAutoStart)
        #expect(model.appliedProviderConfig == nil && model.startupErrorMessage != nil)
        #expect(throws: APIError.self) { try model.clientOrThrow() }
        #expect(!core.stopped)
    }

    @Test(arguments: [false, true])
    func undoesOnlyMatchingProxyIfBackgroundCoreExited(takenOver: Bool) async throws {
        let core = QuitTestCore()
        core.status = .stopped
        let target = ManagedProxyTarget(host: "127.0.0.1", ports: self.ports, isLocal: true)
        core.expiredTarget = target
        let proxy = SimulatedProxy()
        try await proxy.enable(host: takenOver ? "external.invalid" : target.host, ports: self.ports)
        let env = try NativeRuleTestEnvironment(coreOverride: core, systemProxy: proxy)
        defer { env.model.cancelOwnedTasks(); env.clean() }
        #expect(!env.model.resumeBackgroundCoreIfPresent())
        #expect((proxy.snapshot.current != nil) == takenOver)
        #expect(env.defaults.bool(forKey: env.model.systemProxyEnabledOnQuitKey) == !takenOver)
    }

    @Test func invalidReceiptNeverAttachesToUnrelatedPID() throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.clean() }
        let directory = env.model.workingDirectoryManager
        let record = BackgroundCoreRecord(identity: .init(pid: getpid(), seconds: 1, microseconds: 1),
                                          context: .init(configDigest: nil, proxy: nil))
        try record.save(in: directory)
        let manager = MihomoProcessManager(workingDirectoryManager: directory)
        #expect(manager.resumeBackgroundCore() == .none)
        #expect(!manager.isRunning && manager.status == .stopped)
        #expect(BackgroundCoreRecord.read(in: directory) == nil)
    }

    @Test func restartAppPanelOnlyHandsOffCoreAndSkipsSecondQuitPrompt() async throws {
        let core = QuitTestCore()
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(coreOverride: core, systemProxy: proxy)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        model.isTunEnabled = true
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: self.ports)

        let fakeAppURL = FileManager.default.temporaryDirectory.appendingPathComponent("MihoLens-RestartTest.app")
        var relaunchedURL: URL?
        var terminated = false

        let ok = model.requestAppRestart(
            ask: { impact in
                let alert = model.restartAlert(impact)
                #expect(alert.buttons.count == 3)
                #expect(alert.buttons[0].title == model.tr("app.restart.action.panel_only"))
                #expect(alert.buttons[1].title == model.tr("app.restart.action.panel_and_core"))
                #expect(alert.buttons[2].keyEquivalent == "\u{1b}")
                #expect(alert.informativeText.contains(model.tr("app.restart.proxy_detail")))
                #expect(alert.informativeText.contains(model.tr("app.restart.tun_detail")))
                return .panelOnly
            },
            bundleURLProvider: { fakeAppURL },
            scheduleRelaunch: { relaunchedURL = $0 },
            terminate: { terminated = true })

        #expect(ok && terminated && relaunchedURL == fakeAppURL)
        #expect(model.isRestartingApp && model.didLeaveCoreRunning)
        #expect(!env.defaults.bool(forKey: model.relaunchStartCoreOnceKey))
        #expect(!env.defaults.bool(forKey: model.relaunchTunEnabledOnceKey))
        #expect(core.handoff?.proxy?.ports == self.ports)

        let delegate = MihoLensAppDelegate(appViewModel: model) { _ in
            Issue.record("Restart must not show a second quit confirmation prompt")
            return false
        }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow)

        model.shutdownForTermination()
        #expect(!core.stopped && core.isRunning)
        #expect(proxy.snapshot.current == self.ports)
    }

    @Test func restartAppPanelAndCoreStopsCoreAndSeedsOneShotRecovery() async throws {
        let core = QuitTestCore()
        let proxy = SimulatedProxy()
        let env = try NativeRuleTestEnvironment(coreOverride: core, systemProxy: proxy)
        let model = env.model
        defer { model.cancelOwnedTasks(); env.clean() }
        model.autoStartCore = false
        model.isTunEnabled = true
        try await model.enableManagedSystemProxy(host: "127.0.0.1", ports: self.ports)

        let fakeAppURL = FileManager.default.temporaryDirectory.appendingPathComponent("MihoLens-RestartFull.app")
        var terminated = false
        let ok = model.requestAppRestart(
            ask: { _ in .panelAndCore },
            bundleURLProvider: { fakeAppURL },
            scheduleRelaunch: { _ in },
            terminate: { terminated = true })

        #expect(ok && terminated && model.isRestartingApp && !model.didLeaveCoreRunning)
        #expect(env.defaults.bool(forKey: model.relaunchStartCoreOnceKey))
        #expect(env.defaults.bool(forKey: model.relaunchTunEnabledOnceKey))

        model.shutdownForTermination()
        #expect(core.stopped && !core.isRunning)
        #expect(proxy.snapshot.current == nil)
        #expect(env.defaults.bool(forKey: model.systemProxyEnabledOnQuitKey))

        let nextEnv = try NativeRuleTestEnvironment(defaults: env.defaults)
        defer { nextEnv.model.cancelOwnedTasks(); nextEnv.clean() }
        nextEnv.model.seedCoreFeatureRecoveryFromPersistedQuitState()
        let recovery = try #require(nextEnv.model.pendingCoreFeatureRecoveryState)
        #expect(recovery.systemProxyEnabled && recovery.tunEnabled)
        #expect(!env.defaults.bool(forKey: nextEnv.model.systemProxyEnabledOnQuitKey))
        #expect(!env.defaults.bool(forKey: nextEnv.model.relaunchTunEnabledOnceKey))
    }

    @Test func restartAppWhenCoreStoppedOffersTwoButtonsWithoutAutoStartFlag() throws {
        let env = try NativeRuleTestEnvironment()
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        let fakeAppURL = FileManager.default.temporaryDirectory.appendingPathComponent("MihoLens-Stopped.app")
        var terminated = false
        let ok = model.requestAppRestart(
            ask: { impact in
                #expect(impact.localPID == nil)
                let alert = model.restartAlert(impact)
                #expect(alert.buttons.count == 2)
                #expect(alert.buttons[0].title == model.tr("app.restart.action.panel"))
                #expect(alert.buttons[1].keyEquivalent == "\u{1b}")
                #expect(alert.informativeText == model.tr("app.restart.stopped_detail"))
                return .panelAndCore
            },
            bundleURLProvider: { fakeAppURL },
            scheduleRelaunch: { _ in },
            terminate: { terminated = true })
        #expect(ok && terminated && !model.didLeaveCoreRunning)
        #expect(!env.defaults.bool(forKey: model.relaunchStartCoreOnceKey))
        #expect(!env.defaults.bool(forKey: model.relaunchTunEnabledOnceKey))
    }

    @Test func restartAppCancelsSafelyOnBusyUnavailableChangedHandoffOrLaunchFailure() throws {
        let core = QuitTestCore()
        let env = try NativeRuleTestEnvironment(coreOverride: core)
        defer { env.model.cancelOwnedTasks(); env.clean() }
        let model = env.model
        let fakeAppURL = FileManager.default.temporaryDirectory.appendingPathComponent("MihoLens-Guard.app")
        var warnings: [String] = []
        var terminated = false

        // Busy
        model.coreActionState = .starting
        #expect(!model.requestAppRestart(
            ask: { _ in Issue.record("Unexpected prompt while busy"); return .panelOnly },
            warn: { warnings.append($0) },
            bundleURLProvider: { fakeAppURL },
            scheduleRelaunch: { _ in },
            terminate: { terminated = true }))
        model.coreActionState = .idle

        // Non-.app bundle
        #expect(!model.requestAppRestart(
            ask: { _ in Issue.record("Unexpected prompt without .app bundle"); return .panelOnly },
            warn: { warnings.append($0) },
            bundleURLProvider: { nil },
            scheduleRelaunch: { _ in },
            terminate: { terminated = true }))

        // State changed while alert open
        #expect(!model.requestAppRestart(
            ask: { _ in core.status = .running(pid: 999); return .panelOnly },
            warn: { warnings.append($0) },
            bundleURLProvider: { fakeAppURL },
            scheduleRelaunch: { _ in },
            terminate: { terminated = true }))

        // Handoff failure on panelOnly
        core.handoffError = BackgroundCoreHandoffFailure.identityUnverified
        #expect(!model.requestAppRestart(
            ask: { _ in .panelOnly },
            warn: { warnings.append($0) },
            bundleURLProvider: { fakeAppURL },
            scheduleRelaunch: { _ in Issue.record("Must not schedule relaunch when handoff fails") },
            terminate: { terminated = true }))
        core.handoffError = nil

        // Relaunch spawn failure on panelAndCore rolls back one-shot flags
        model.isTunEnabled = true
        #expect(!model.requestAppRestart(
            ask: { _ in .panelAndCore },
            warn: { warnings.append($0) },
            bundleURLProvider: { fakeAppURL },
            scheduleRelaunch: { _ in throw AppRelaunchError.launchFailed },
            terminate: { terminated = true }))
        #expect(!env.defaults.bool(forKey: model.relaunchStartCoreOnceKey))
        #expect(!env.defaults.bool(forKey: model.relaunchTunEnabledOnceKey))

        // Relaunch spawn failure on panelOnly rolls back didLeaveCoreRunning
        #expect(!model.requestAppRestart(
            ask: { _ in .panelOnly },
            warn: { warnings.append($0) },
            bundleURLProvider: { fakeAppURL },
            scheduleRelaunch: { _ in throw AppRelaunchError.launchFailed },
            terminate: { terminated = true }))

        #expect(!terminated && !model.isRestartingApp && !model.didLeaveCoreRunning)
        #expect(warnings == [
            "app.quit.busy",
            "app.restart.unavailable",
            "app.restart.changed",
            "app.restart.handoff_failed",
            "app.restart.launch_failed",
            "app.restart.launch_failed",
        ])
    }

    @Test func appRelauncherValidatesAppBundleAndUsesPositionalArguments() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("miholens-relaunch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let appDir = root.appendingPathComponent("MihoLens Test 'Quote'.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        let plainFile = root.appendingPathComponent("MihoLens.bin")
        try Data("stub".utf8).write(to: plainFile)

        #expect(AppRelauncher.resolvedAppBundleURL(from: appDir) == appDir.standardizedFileURL)
        #expect(AppRelauncher.resolvedAppBundleURL(from: plainFile) == nil)
        #expect(AppRelauncher.resolvedAppBundleURL(from: root) == nil)

        let args = AppRelauncher.relaunchArguments(waitingForPID: 4321, bundleURL: appDir)
        #expect(args.count == 5)
        #expect(args[0] == "-c")
        #expect(!args[1].contains(appDir.path))
        #expect(args[3] == "4321")
        #expect(args[4] == appDir.path)
    }
}
