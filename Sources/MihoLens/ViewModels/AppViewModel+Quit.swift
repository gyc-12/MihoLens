import AppKit

enum QuitBehavior: String, CaseIterable {
    case stopCore
    case keepCore

    var titleKey: String {
        self == .stopCore ? "ui.settings.quit.stop" : "ui.settings.quit.keep"
    }
}

struct QuitImpact: Equatable {
    let behavior: QuitBehavior
    let localPID: Int32?
    let localProxy: ManagedProxyTarget?
    let localTun: Bool
    let remoteSelected: Bool

    var keepRunning: Bool { self.localPID != nil && self.behavior == .keepCore }
}

@MainActor
struct QuitPanelSuspension {
    private let panelToRestore: NSWindow?

    init(panel: NSWindow, transientWindows: [NSWindow]) {
        self.panelToRestore = panel.isVisible ? panel : nil
        for window in transientWindows {
            window.orderOut(nil)
        }
        panel.orderOut(nil)
    }

    func restore() {
        guard let panelToRestore else { return }
        if NSApp.isActive {
            panelToRestore.makeKeyAndOrderFront(nil)
        } else {
            panelToRestore.orderFrontRegardless()
        }
    }
}

@MainActor
extension AppViewModel {
    var quitImpact: QuitImpact {
        let pid: Int32?
        if self.processManager.isRunning, case let .running(value) = self.processManager.status {
            pid = value
        } else {
            pid = nil
        }
        let tunEnabled = self.isRemoteTarget ? self.localSettingsBeforeRemoteSwitch?.tunEnabled == true : self.isTunEnabled
        return QuitImpact(
            behavior: self.quitBehavior,
            localPID: pid,
            localProxy: self.managedProxyTarget.flatMap { $0.isLocal ? $0 : nil },
            localTun: pid != nil && tunEnabled,
            remoteSelected: self.isRemoteTarget)
    }

    private var canConfirmQuit: Bool {
        self.canChangeMachineTarget && !self.modeSwitchInFlight
            && self.processManager.status != .starting
    }

    func confirmUserQuit(
        ask: ((QuitImpact) -> Bool)? = nil,
        warn: ((String) -> Void)? = nil,
        suspendPanels: () -> QuitPanelSuspension? = { nil }) -> Bool
    {
        guard !self.isAskingToQuit else { return false }
        self.isAskingToQuit = true
        let suspension = suspendPanels()
        var accepted = false
        defer {
            self.isAskingToQuit = false
            if !accepted { suspension?.restore() }
        }

        func cancel(_ key: String) -> Bool {
            if let warn {
                warn(key)
            } else {
                self.runModalAlert(
                    style: .warning,
                    message: self.tr("app.quit.cancelled"),
                    informative: self.tr(key),
                    buttons: [self.tr("ui.action.ok")])
            }
            return false
        }

        func cancelHandoff(_ failure: BackgroundCoreHandoffFailure?) -> Bool {
            self.appendLog(level: "error", message: self.tr("log.quit.core_handoff_failed", failure?.rawValue ?? "unknown"))
            return cancel("app.quit.handoff_failed")
        }

        guard self.canConfirmQuit else { return cancel("app.quit.busy") }
        let impact = self.quitImpact
        guard ask?(impact) ?? self.askToQuit(impact) else { return false }
        // NSAlert runs a nested run loop: a core can have exited or changed while it was open.
        guard self.canConfirmQuit, self.quitImpact == impact else { return cancel("app.quit.changed") }
        if impact.keepRunning, let pid = impact.localPID {
            guard let manager = self.processManager as? any BackgroundCoreManaging else {
                return cancelHandoff(.unavailable)
            }
            let digest = self.appliedProviderConfig.flatMap { config -> Data? in
                guard config.status == .running(pid: pid) else { return nil }
                return BackgroundCoreContext.digest(url: config.url, data: config.data)
            }
            do {
                try manager.leaveRunning(pid: pid, context: .init(configDigest: digest, proxy: impact.localProxy))
                self.didLeaveCoreRunning = true
            } catch {
                return cancelHandoff(error as? BackgroundCoreHandoffFailure)
            }
        }
        accepted = true
        return true
    }

    func quitAlert(_ impact: QuitImpact) -> NSAlert {
        let alert = NSAlert()
        let action: String
        var details: [String] = []
        if impact.localPID == nil {
            action = "ui.action.quit"
            details.append(self.tr("app.quit.stopped"))
        } else {
            action = impact.keepRunning ? "app.quit.action.keep" : "app.quit.action.stop"
            details.append(self.tr(impact.keepRunning ? "app.quit.keep" : "app.quit.stop"))
        }
        if impact.localProxy != nil {
            details.append(self.tr(impact.keepRunning ? "app.quit.proxy.keep" : "app.quit.proxy.stop"))
        }
        if impact.localTun {
            details.append(self.tr(impact.keepRunning ? "app.quit.tun.keep" : "app.quit.tun.stop"))
        }
        if impact.remoteSelected { details.append(self.tr("app.quit.remote")) }
        alert.alertStyle = .informational
        alert.messageText = self.tr("app.quit.title")
        alert.informativeText = details.joined(separator: "\n")
        alert.addButton(withTitle: self.tr(action))
        alert.addButton(withTitle: self.tr("ui.action.cancel")).keyEquivalent = "\u{1b}"
        return alert
    }

    private func askToQuit(_ impact: QuitImpact) -> Bool {
        let alert = self.quitAlert(impact)
        self.prepareModalWindowPresentation()
        self.configureModalWindow(alert.window)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Reuse the already-running process. Do not replay auto-start, runtime settings or proxy ownership.
    func resumeBackgroundCoreIfPresent() -> Bool {
        guard let manager = self.processManager as? any BackgroundCoreManaging else { return false }
        let context: BackgroundCoreContext
        switch manager.resumeBackgroundCore() {
        case .none:
            return false
        case let .expired(proxy):
            // The core died while the UI was closed. Only release the exact target we previously owned.
            if proxy.isLocal, self.systemProxyService.clearBlocking(proxy, timeout: 2.0) {
                self.defaults.set(true, forKey: self.systemProxyEnabledOnQuitKey)
            }
            return false
        case let .running(saved):
            context = saved
        }
        self.didAttemptAutoStart = true
        self.defaults.removeObject(forKey: self.systemProxyEnabledOnQuitKey)
        if let proxy = context.proxy, proxy.isLocal, proxy.ports.hasEnabledPort {
            self.managedProxyTarget = proxy
            self.didCheckSystemProxyConsistencyOnLaunch = true
        }
        guard let url = self.configService.selectedConfig, let data = try? Data(contentsOf: url),
              BackgroundCoreContext.digest(url: url, data: data) == context.configDigest else {
            self.backgroundCoreNeedsRestart = true
            self.apiClient = nil
            self.apiStatus = .failed
            self.startupErrorMessage = self.tr("app.quit.profile_changed")
            return true
        }
        _ = self.applyExternalControllerFromSelectedConfigFile(configPath: url.path, data: data)
        self.rememberAppliedProviderConfig(url: url, data: data, resumingCore: true)
        return true
    }
}
