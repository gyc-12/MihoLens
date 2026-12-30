import AppKit

@MainActor
final class MihoLensAppDelegate: NSObject, NSApplicationDelegate {
    let appViewModel: AppViewModel
    private let quitPrompt: ((QuitImpact) -> Bool)?

    override convenience init() {
        self.init(appViewModel: AppViewModel(dependencies: .live))
    }

    init(appViewModel: AppViewModel, quitPrompt: ((QuitImpact) -> Bool)? = nil) {
        self.appViewModel = appViewModel
        self.quitPrompt = quitPrompt
        super.init()
    }

    private(set) lazy var commandsState = AppCommandsState(session: self.appViewModel)
    private var statusItemController: StatusItemController?
    private var windowObservers: [any NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [
            "NSQuitAlwaysKeepsWindows": false,
            "NSWindowRestorationSupported": false,
        ])

        self.appViewModel.applyAppIcon(syncBundleIcon: false)
        NSApp.setActivationPolicy(.accessory)

        self.setupWindowSuppression()
        self.suppressNonPanelWindows()

        self.appViewModel.start()
        self.statusItemController = StatusItemController(appViewModel: self.appViewModel)
        self.appViewModel.presentInitialNoCoreSetupGuideIfNeeded()

        DispatchQueue.main.async { [weak self] in
            self?.suppressNonPanelWindows()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.suppressNonPanelWindows()
        }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        // Opt into secure decoding without opting this menu-bar app into window restoration.
        true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        self.statusItemController?.presentPopover()
        return false
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        self.suppressNonPanelWindows()
        self.appViewModel.handleApplicationDidBecomeActive()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if self.appViewModel.isRestartingApp { return .terminateNow }
        let event = NSAppleEventManager.shared().currentAppleEvent
        let reason = event?.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason))
            ?? event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        if Self.isEndingSession(reason?.enumCodeValue) { return .terminateNow }
        let canQuit = self.appViewModel.confirmUserQuit(
            ask: self.quitPrompt,
            suspendPanels: { self.statusItemController?.suspendForQuitConfirmation() })
        return canQuit ? .terminateNow : .terminateCancel
    }

    // Never hold up logout, restart or shutdown with an interactive prompt.
    static func isEndingSession(_ reason: OSType?) -> Bool {
        guard let reason else { return false }
        return [kAEShutDown, kAERestart, kAELogOut, kAEReallyLogOut].contains(reason)
    }

    func applicationWillTerminate(_ notification: Notification) {
        for observer in self.windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        self.windowObservers.removeAll()

        self.appViewModel.shutdownForTermination()
        self.statusItemController?.shutdown()
        self.statusItemController = nil
    }

    func showSettingsPanel() {
        self.statusItemController?.presentPopover(tab: .system)
    }

    private func setupWindowSuppression() {
        let center = NotificationCenter.default
        let notifications: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
        ]

        for name in notifications {
            let observer = center.addObserver(
                forName: name,
                object: nil,
                queue: .main)
            { [weak self] notification in
                guard let window = notification.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    self?.suppressWindowIfNeeded(window)
                }
            }
            self.windowObservers.append(observer)
        }
    }

    static func shouldSuppressWindow(
        className: String,
        isPanel: Bool,
        hasSheetParent: Bool) -> Bool
    {
        guard !isPanel, !hasSheetParent else { return false }
        let allowedClassFragments = [
            "StatusBar",
            "MenuBar",
            "Popover",
            "Alert",
            "_NSFullScreenTransition",
            "MenuWindow",
        ]
        return !allowedClassFragments.contains { className.contains($0) }
    }

    private func suppressWindowIfNeeded(_ window: NSWindow) {
        let shouldSuppress = Self.shouldSuppressWindow(
            className: String(describing: type(of: window)),
            isPanel: window is NSPanel,
            hasSheetParent: window.sheetParent != nil)
        guard shouldSuppress else { return }
        window.orderOut(nil)
        window.close()
    }

    private func suppressNonPanelWindows() {
        for window in NSApp.windows {
            self.suppressWindowIfNeeded(window)
        }
    }
}
