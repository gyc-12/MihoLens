import AppKit
import Combine
import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        true
    }
}

private final class PassiveFloatingPanel: NSPanel {
    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }
}

private struct StatusItemPopoverRootView: View {
    @ObservedObject var appViewModel: AppViewModel
    @ObservedObject var popoverLayoutModel: PopoverLayoutModel

    var body: some View {
        MenuBarRootView()
            .environmentObject(self.appViewModel)
            .environmentObject(self.appViewModel.proxyStore)
            .environmentObject(self.appViewModel.trafficStore)
            .environmentObject(self.appViewModel.logsStore)
            .environmentObject(self.appViewModel.connectionsStore)
            .environmentObject(self.appViewModel.remoteMachineStore)
            .environmentObject(self.popoverLayoutModel)
            .environment(\.proxyGroupIconCache, self.appViewModel.proxyGroupIconCache)
    }
}

private struct StatusItemBannerRootView: View {
    let banner: StatusItemBanner

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                self.leadingBadge
                    .frame(width: 48, alignment: .leading)

                Spacer(minLength: 0)

                self.successBadge
                    .frame(width: 48, alignment: .trailing)
            }

            VStack(spacing: T.space4) {
                Text(self.banner.title)
                    .font(.app(size: T.FontSize.subheadline, weight: .semibold))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.tail)

                self.detailLine
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 56)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(
            width: StatusItemController.bannerContentSize.width,
            height: StatusItemController.bannerContentSize.height)
        .background {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .fill(self.panelTint)
                }
        }
        .overlay {
            Capsule(style: .continuous)
                .stroke(self.nativeControlBorder.opacity(0.78), lineWidth: 0.8)
        }
        .shadow(
            color: self.nativeShadow.opacity(T.Shadow.standard.opacity * 1.12),
            radius: 14,
            x: 0,
            y: 7)
        .frame(
            width: StatusItemController.bannerPanelSize.width,
            height: StatusItemController.bannerPanelSize.height,
            alignment: .center)
    }

    private var detailLine: some View {
        HStack(spacing: 7) {
            Text(self.banner.primaryDetail)
                .font(.app(size: T.FontSize.body, weight: .semibold))
                .foregroundStyle(self.nativePrimaryLabel)
                .lineLimit(1)
                .truncationMode(.middle)

            if let secondaryDetail = self.banner.secondaryDetail?.trimmedNonEmpty {
                Circle()
                    .fill(self.nativeTertiaryLabel)
                    .frame(width: 3, height: 3)

                Text(secondaryDetail)
                    .font(.app(size: T.FontSize.callout, weight: .medium))
                    .foregroundStyle(self.nativeSecondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.82)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder
    private var leadingBadge: some View {
        if let brandImage = BrandIcon.activeImage ?? BrandIcon.runImage {
            Image(nsImage: brandImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 34, height: 34)
        } else {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(self.logoBackground)
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(self.iconBorder, lineWidth: 0.8)
                }
                .overlay {
                    Image(systemName: self.banner.symbolName)
                        .font(.app(size: T.FontSize.body, weight: .semibold))
                        .foregroundStyle(self.iconForeground)
                }
                .frame(width: 34, height: 34)
        }
    }

    private var successBadge: some View {
        ZStack {
            Circle()
                .stroke(self.nativePositive.opacity(0.9), lineWidth: 2.2)
                .background(
                    Circle()
                        .fill(self.nativePositive.opacity(0.12)))

            Image(systemName: "checkmark")
                .font(.app(size: T.FontSize.subheadline, weight: .bold))
                .foregroundStyle(self.nativePositive.opacity(T.Opacity.solid))
        }
        .frame(width: 26, height: 26)
    }

    private var panelTint: Color {
        self.nativeAccent.opacity(self.isDarkAppearance ? 0.04 : 0.025)
    }

    private var logoBackground: some ShapeStyle {
        LinearGradient(
            colors: [
                self.nativeInfo.opacity(self.isDarkAppearance ? 0.24 : 0.16),
                self.nativeAccent.opacity(self.isDarkAppearance ? 0.16 : 0.1),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing)
    }

    private var iconBorder: Color {
        self.nativeInfo.opacity(self.isDarkAppearance ? 0.22 : 0.16)
    }

    private var iconForeground: Color {
        self.nativeInfo.opacity(T.Opacity.solid)
    }
}

enum PanelShortcutAction: Equatable {
    case closeSidePopover
    case closePanel
    case selectTab(RootTab)
    case focusSearch
}

@MainActor
final class StatusItemController: NSObject {
    private let appViewModel: AppViewModel
    private let viewModel: StatusBarViewModel
    private let statusItem: NSStatusItem
    private let panel: FloatingPanel
    private let bannerPanel: PassiveFloatingPanel
    private let statusContentView: StatusItemContentView
    private let popoverLayoutModel = PopoverLayoutModel()
    private let popoverFallbackMaxHeight: CGFloat = 640
    private let popoverScreenPadding: CGFloat = 10
    private let panelTopSpacing: CGFloat = 0
    private let panelHorizontalPadding: CGFloat = T.space8
    private let bannerContentTopSpacing: CGFloat = 6
    private var bannerTopSpacing: CGFloat {
        self.bannerContentTopSpacing - Self.bannerShadowBleed
    }

    private var changeCancellable: AnyCancellable?
    private var layoutCancellable: AnyCancellable?
    private var pinStateCancellable: AnyCancellable?
    private var bannerCancellable: AnyCancellable?
    private var refreshWorkItem: DispatchWorkItem?
    private var pendingDisplay: MenuBarDisplay?
    private var pendingRenderKey: MenuBarDisplay?
    private var lastDisplayRefreshAt: Date = .distantPast
    private var lastRenderedKey: (display: MenuBarDisplay, scale: CGFloat)?
    private var globalEventMonitor: Any?
    private var localKeyMonitor: Any?
    private var screenParametersObserver: Any?
    private var backingPropertiesObserver: Any?
    private var lockedPanelOriginX: CGFloat?
    private struct WarmHostScope: Equatable {
        let controllerSession: UUID
        let profile: String
        let language: AppLanguage
        let appearance: AppAppearanceMode
        let pinned: Bool
    }

    private let warmPopoverHost = DetachedPanelHost<StatusItemPopoverRootView, WarmHostScope>(retention: .seconds(8))
    private var bannerHostingController: NSHostingController<StatusItemBannerRootView>?
    private var panelStabilizationTask: Task<Void, Never>?
    private var bannerDismissTask: Task<Void, Never>?

    private let iconOnlyRefreshInterval: TimeInterval = 0.12
    private let speedDisplayRefreshInterval: TimeInterval = 1.0
    private static let popoverContentWidth: CGFloat = T.panelWidth
    fileprivate static let bannerShadowBleed: CGFloat = 24
    fileprivate static let bannerContentSize = NSSize(width: 328, height: 68)
    fileprivate static let bannerPanelSize = NSSize(
        width: bannerContentSize.width + bannerShadowBleed * 2,
        height: bannerContentSize.height + bannerShadowBleed * 2)
    private let bannerDisplayDurationNanoseconds: UInt64 = 2_600_000_000

    init(appViewModel: AppViewModel) {
        self.appViewModel = appViewModel
        self.viewModel = StatusBarViewModel(session: appViewModel)
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.panel = FloatingPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: Self.popoverContentWidth,
                height: self.popoverLayoutModel.resolvedPanelHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true)
        self.bannerPanel = PassiveFloatingPanel(
            contentRect: NSRect(origin: .zero, size: Self.bannerPanelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true)
        self.statusContentView = StatusItemContentView()

        super.init()

        self.configurePanel()
        self.configureBannerPanel()
        self.configureStatusItem()
        self.bindSession()
        self.bindPopoverLayout()
        self.bindBanner()
        self.observeScreenParameterChanges()
        self.refreshPopoverMaximumHeight()
        self.refreshDisplayNow()
    }

    func shutdown() {
        self.refreshWorkItem?.cancel()
        self.pendingDisplay = nil
        self.pendingRenderKey = nil
        self.panelStabilizationTask?.cancel()
        self.panelStabilizationTask = nil
        self.bannerDismissTask?.cancel()
        self.bannerDismissTask = nil
        self.changeCancellable?.cancel()
        self.layoutCancellable?.cancel()
        self.pinStateCancellable?.cancel()
        self.bannerCancellable?.cancel()
        self.stopGlobalMonitor()
        self.stopLocalKeyMonitor()
        self.stopObservingScreenParameters()
        self.hideBanner()
        self.panel.contentViewController = nil
        self.warmPopoverHost.discard()
        self.viewModel.setPanelPresented(false)
        self.appViewModel.releaseTransientUICaches()
        NSStatusBar.system.removeStatusItem(self.statusItem)
    }

    func suspendForQuitConfirmation() -> QuitPanelSuspension {
        self.warmPopoverHost.discard()
        SideAttachedPopoverRegistry.closeActivePopover()
        let suspension = QuitPanelSuspension(panel: self.panel, transientWindows: [self.bannerPanel])
        self.bannerDismissTask?.cancel()
        self.bannerDismissTask = nil
        self.appViewModel.statusItemBanner = nil
        self.hideBanner()
        return suspension
    }

    func presentPopover(tab: RootTab? = nil) {
        guard !self.appViewModel.isAskingToQuit else { return }
        if let tab {
            self.appViewModel.setActiveMenuTab(tab)
        }
        guard let button = statusItem.button else { return }
        guard !self.panel.isVisible else { return }
        self.openPopover(relativeTo: button)
    }

    @objc
    private func togglePopover(_ sender: AnyObject?) {
        guard !self.appViewModel.isAskingToQuit, let button = statusItem.button else { return }

        if let event = NSApp.currentEvent, Self.isStatusItemContextEvent(event.type, modifiers: event.modifierFlags) {
            if self.panel.isVisible {
                self.closePopover(nil)
            }
            self.presentStatusItemQuickMenu(relativeTo: button)
            return
        }

        if self.panel.isVisible {
            self.closePopover(nil)
            return
        }

        self.openPopover(relativeTo: button)
    }

    static func isStatusItemContextEvent(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags) -> Bool {
        type == .rightMouseUp
            || type == .rightMouseDown
            || ((type == .leftMouseUp || type == .leftMouseDown) && modifiers.contains(.control))
    }

    static func makeQuickMenuItems(
        appViewModel: AppViewModel,
        onOpenPanel: @escaping @MainActor () -> Void,
        onRestartApp: (@MainActor () -> Void)? = nil) -> [CompactMenuItem]
    {
        let modeEntries: [(CoreMode, String)] = [
            (.rule, "ui.mode.rule"),
            (.global, "ui.mode.global"),
            (.direct, "ui.mode.direct"),
        ]

        var items: [CompactMenuItem] = [
            .action(appViewModel.tr("ui.action.open_panel"), symbol: "macwindow") {
                onOpenPanel()
            },
            .separator,
        ]

        for (mode, key) in modeEntries {
            items.append(.toggle(
                appViewModel.tr(key),
                isOn: appViewModel.currentMode == mode,
                isDisabled: !appViewModel.isModeSwitchEnabled)
            { _ in
                Task { await appViewModel.switchMode(to: mode) }
            })
        }

        items.append(.separator)
        items.append(.toggle(
            appViewModel.tr("ui.quick.system_proxy"),
            isOn: appViewModel.isSystemProxyEnabled,
            isDisabled: appViewModel.proxyStore.isProxySyncing)
        { nextValue in
            Task { await appViewModel.toggleSystemProxy(nextValue) }
        })
        items.append(.toggle(
            appViewModel.tr("ui.quick.tun_mode"),
            isOn: appViewModel.isTunEnabled,
            isDisabled: !appViewModel.isTunToggleEnabled)
        { nextValue in
            Task { await appViewModel.toggleTunMode(nextValue) }
        })
        items.append(.action(
            appViewModel.tr("ui.quick.copy_terminal"),
            isDisabled: !appViewModel.currentSystemProxyPortsFromState().hasEnabledPort
                || appViewModel.localProxyCommandHostDisplay().trimmedNonEmpty == nil,
            symbol: "terminal") { appViewModel.copyProxyCommand() })

        let eligible = appViewModel.proxyGroups.lazy.filter { $0.type == "Selector" && $0.hidden != true && !$0.all.isEmpty }
        let global = appViewModel.currentMode == .global ? eligible.first { $0.name == "GLOBAL" } : nil
        var selectors = global.map { [$0] } ?? []
        selectors.append(contentsOf: eligible.filter { $0.name != global?.name }.prefix(6 - selectors.count))
        if !selectors.isEmpty { items.append(.separator) }
        for group in selectors {
            func abbreviated(_ text: String, limit: Int, keepTail: Bool = false) -> String {
                guard text.count > limit else { return text }
                if keepTail { return String(text.prefix(limit / 2 - 1)) + "…" + String(text.suffix(limit / 2)) }
                return String(text.prefix(limit - 1)) + "…"
            }
            let isGlobalExit = group.name == global?.name
            let selection = isGlobalExit
                ? appViewModel.globalExitSummary()?.inlineText ?? appViewModel.tr("ui.groups.global_unknown")
                : group.now.trimmedNonEmpty
            let title = selection.map {
                abbreviated(group.name, limit: 24) + " · " + abbreviated($0, limit: 24, keepTail: isGlobalExit)
            } ?? abbreviated(group.name, limit: 48)
            items.append(.submenu(title, items: group.all.map { node in
                .toggle(node, isOn: node == group.now) { _ in
                    Task { await appViewModel.switchProxy(group: group.name, target: node) }
                }
            }))
        }

        items.append(.separator)
        items.append(.action(
            appViewModel.primaryCoreActionLabel,
            isDisabled: appViewModel.isRemoteTarget || !appViewModel.isPrimaryCoreActionEnabled,
            symbol: appViewModel.primaryCoreActionIconName)
        {
            Task { await appViewModel.performPrimaryCoreAction() }
        })
        if appViewModel.isRuntimeRunning {
            items.append(.action(
                appViewModel.tr("ui.action.stop"),
                isDisabled: appViewModel.isRemoteTarget || appViewModel.isCoreActionProcessing,
                symbol: "stop.circle")
            {
                Task { await appViewModel.stopCore() }
            })
        }

        items.append(.separator)
        items.append(.action(appViewModel.tr("ui.action.restart_app"), symbol: "arrow.clockwise.circle") {
            if let onRestartApp {
                onRestartApp()
            } else {
                appViewModel.requestAppRestart()
            }
        })
        items.append(.action(appViewModel.tr("ui.action.quit"), role: .destructive, symbol: "power") {
            Task { await appViewModel.quitApp() }
        })
        return items
    }

    private func presentStatusItemQuickMenu(relativeTo button: NSStatusBarButton) {
        let compactMenu = CompactMenu(items: Self.makeQuickMenuItems(
            appViewModel: self.appViewModel,
            onOpenPanel: { [weak self] in
                self?.presentPopover()
            },
            onRestartApp: { [weak self] in
                guard let self else { return }
                self.appViewModel.requestAppRestart(
                    suspendPanels: { self.suspendForQuitConfirmation() })
            }))
        withExtendedLifetime(compactMenu) {
            _ = compactMenu.popUp(below: button)
        }
    }

    private func openPopover(relativeTo button: NSStatusBarButton) {
        self.appViewModel.rememberBrowserSource()
        self.ensurePopoverContent()
        self.refreshPopoverMaximumHeight()
        self.applyPopoverSize(
            preferredHeight: self.popoverLayoutModel.resolvedPanelHeight,
            preserveHorizontalPosition: false)
        self.placePanelRelativeToStatusButton(button, preserveHorizontalPosition: false)
        NSApp.activate(ignoringOtherApps: true)
        self.panel.makeKeyAndOrderFront(nil)
        self.clearInitialPanelFocus()
        self.placePanelRelativeToStatusButton(button, preserveHorizontalPosition: true)
        self.schedulePanelStabilizationPasses(for: button)
        self.startGlobalMonitor()
        self.startLocalKeyMonitor()
        self.viewModel.setPanelPresented(true)
    }

    @objc
    private func closePopover(_ sender: Any?) {
        SideAttachedPopoverRegistry.closeActivePopover()
        self.panel.orderOut(sender)
        self.lockedPanelOriginX = nil
        self.panelStabilizationTask?.cancel()
        self.panelStabilizationTask = nil
        self.stopGlobalMonitor()
        self.stopLocalKeyMonitor()
        let scope = self.warmHostScope
        let host = self.panel.contentViewController as? NSHostingController<StatusItemPopoverRootView>
        self.panel.contentViewController = nil
        self.viewModel.setPanelPresented(false)
        self.appViewModel.releaseTransientUICaches()
        if let scope, let host {
            self.warmPopoverHost.keepDetached(host, scope: scope)
        } else {
            self.warmPopoverHost.discard()
        }
    }

    private func configurePanel() {
        self.panel.isReleasedWhenClosed = false
        self.panel.isOpaque = false
        self.panel.backgroundColor = .clear
        self.panel.hasShadow = true
        self.panel.acceptsMouseMovedEvents = true
        self.panel.becomesKeyOnlyIfNeeded = false
        self.panel.hidesOnDeactivate = false
        self.panel.level = .statusBar
        self.panel.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]
        self.panel.contentViewController = nil
    }

    private func configureBannerPanel() {
        self.bannerPanel.isReleasedWhenClosed = false
        self.bannerPanel.isOpaque = false
        self.bannerPanel.backgroundColor = .clear
        self.bannerPanel.hasShadow = false
        self.bannerPanel.ignoresMouseEvents = true
        self.bannerPanel.level = .statusBar
        self.bannerPanel.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]
        self.bannerPanel.alphaValue = 0
        self.bannerPanel.contentViewController = nil
    }

    private var warmHostScope: WarmHostScope? {
        let model = self.appViewModel
        // Only retain a light node dashboard. Large lists, sheets and external
        // group icons can all have heavier state or independent work.
        guard model.activeMenuTab == .proxy, !model.isAskingToQuit, !model.hasPresentedSheetContext,
              self.panel.attachedSheet == nil, model.proxyGroups.count <= 48, model.proxyProvidersDetail.count <= 16,
              model.proxyGroups.allSatisfy({ $0.icon.trimmedNonEmpty == nil }) else { return nil }
        return WarmHostScope(controllerSession: model.controllerSessionID, profile: model.selectedConfigName,
                             language: model.uiLanguage, appearance: model.appearanceMode, pinned: model.isPinned)
    }

    private func ensurePopoverContent() {
        if let scope = self.warmHostScope, let cached = self.warmPopoverHost.take(scope: scope) {
            self.panel.contentViewController = cached
            return
        }
        self.warmPopoverHost.discard()
        let host = NSHostingController(rootView: self.popoverRootView)
        host.sizingOptions = [.standardBounds]
        self.panel.contentViewController = host
    }

    private var popoverRootView: StatusItemPopoverRootView {
        StatusItemPopoverRootView(
            appViewModel: self.appViewModel,
            popoverLayoutModel: self.popoverLayoutModel)
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }

        button.title = ""
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(self.togglePopover(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func bindSession() {
        self.changeCancellable = self.viewModel.$display
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] display in
                self?.scheduleRefresh(display: display)
            }

        self.pinStateCancellable = self.appViewModel.$isPinned
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] isPinned in
                self?.handlePinStateChanged(isPinned: isPinned)
            }
    }

    private func handlePinStateChanged(isPinned: Bool) {
        if isPinned {
            self.panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
            self.panel.hidesOnDeactivate = false
        } else {
            self.panel.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]
            self.panel.hidesOnDeactivate = false
        }
    }

    private func bindPopoverLayout() {
        self.layoutCancellable = self.popoverLayoutModel.$resolvedPanelHeight
            .receive(on: RunLoop.main)
            .sink { [weak self] preferredHeight in
                self?.applyPopoverSize(preferredHeight: preferredHeight, preserveHorizontalPosition: true)
            }
    }

    private func bindBanner() {
        self.bannerCancellable = self.appViewModel.$statusItemBanner
            .receive(on: RunLoop.main)
            .sink { [weak self] banner in
                guard let self else { return }
                guard let banner else {
                    self.dismissBanner(animated: true)
                    return
                }
                self.presentBanner(banner)
            }
    }

    private func scheduleRefresh(display: MenuBarDisplay) {
        let renderKey = self.renderKey(for: display)
        guard renderKey != self.lastRenderedKey?.display || self.statusItemBackingScale != self.lastRenderedKey?.scale
        else { return }
        self.pendingDisplay = display
        self.pendingRenderKey = renderKey
        self.flushScheduledRefreshIfNeeded()
    }

    private func refreshDisplayNow() {
        self.refreshWorkItem?.cancel()
        self.refreshWorkItem = nil
        self.pendingDisplay = nil
        self.pendingRenderKey = nil
        let display = self.viewModel.display
        self.refreshDisplay(display, renderKey: self.renderKey(for: display))
        self.lastDisplayRefreshAt = Date()
    }

    private func refreshDisplay(_ display: MenuBarDisplay, renderKey: MenuBarDisplay) {
        let scale = self.statusItemBackingScale
        guard renderKey != self.lastRenderedKey?.display || scale != self.lastRenderedKey?.scale else { return }

        self.lastRenderedKey = (renderKey, scale)
        self.statusContentView.apply(display: display, backingScaleFactor: scale)
        self.statusItem.button?.image = self.statusContentView.image
        let requiredWidth = self.statusContentView.requiredWidth
        if abs(self.statusItem.length - requiredWidth) > 0.5 {
            self.statusItem.length = requiredWidth
        }
    }

    private var statusItemBackingScale: CGFloat {
        self.statusItem.button?.window?.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    private func refreshDisplayForBackingScaleChange() {
        guard self.statusItemBackingScale != self.lastRenderedKey?.scale else { return }
        self.refreshDisplayNow()
    }

    private func flushScheduledRefreshIfNeeded() {
        guard let pendingDisplay, let pendingRenderKey else { return }

        let refreshInterval = self.refreshInterval(for: pendingDisplay)
        let elapsed = Date().timeIntervalSince(self.lastDisplayRefreshAt)

        if elapsed >= refreshInterval {
            self.refreshWorkItem?.cancel()
            self.refreshWorkItem = nil
            self.pendingDisplay = nil
            self.pendingRenderKey = nil
            self.refreshDisplay(pendingDisplay, renderKey: pendingRenderKey)
            self.lastDisplayRefreshAt = Date()
            return
        }

        guard self.refreshWorkItem == nil else { return }
        let remainingDelay = max(0.01, refreshInterval - elapsed)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.refreshWorkItem = nil
            guard let nextDisplay = self.pendingDisplay, let nextRenderKey = self.pendingRenderKey else { return }
            self.pendingDisplay = nil
            self.pendingRenderKey = nil
            self.refreshDisplay(nextDisplay, renderKey: nextRenderKey)
            self.lastDisplayRefreshAt = Date()
            self.flushScheduledRefreshIfNeeded()
        }
        self.refreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + remainingDelay, execute: work)
    }

    private func refreshInterval(for display: MenuBarDisplay) -> TimeInterval {
        switch display.mode {
        case .iconOnly:
            self.iconOnlyRefreshInterval
        case .iconAndSpeed, .speedOnly:
            self.speedDisplayRefreshInterval
        }
    }

    private func renderKey(for display: MenuBarDisplay) -> MenuBarDisplay {
        guard self.statusContentView.usesBrandIcon else { return display }
        return MenuBarDisplay(
            mode: display.mode,
            symbolName: nil,
            speedLines: display.speedLines,
            isRunning: display.isRunning,
            isTunEnabled: display.isTunEnabled)
    }

    static func shouldDismissPopoverOnOutsideClick(
        isPinned: Bool,
        hasAttachedSheet: Bool,
        hasModalEditorContext: Bool,
        isReadingBrowser: Bool) -> Bool
    {
        !isPinned && !hasAttachedSheet && !hasModalEditorContext && !isReadingBrowser
    }

    static func resolveShortcutAction(
        keyCode: UInt16,
        characters: String?,
        modifiers: NSEvent.ModifierFlags,
        isPinned: Bool,
        hasAttachedSheet: Bool,
        hasSidePopover: Bool,
        isEditingText: Bool,
        currentTab: RootTab) -> PanelShortcutAction?
    {
        guard !hasAttachedSheet else { return nil }
        let relevant = modifiers.intersection([.command, .option, .control, .shift])
        let lower = characters?.lowercased()

        if relevant == .command {
            switch lower {
            case "1": return .selectTab(.proxy)
            case "2": return .selectTab(.rules)
            case "3": return .selectTab(.connections)
            case "4": return .selectTab(.logs)
            case "5": return .selectTab(.system)
            case "f":
                switch currentTab {
                case .rules, .connections, .logs:
                    return .focusSearch
                case .proxy, .system:
                    return nil
                }
            default:
                return nil
            }
        }

        if keyCode == 53, relevant.isEmpty {
            if hasSidePopover {
                return .closeSidePopover
            }
            if !isEditingText, !isPinned {
                return .closePanel
            }
        }

        return nil
    }

    private func startGlobalMonitor() {
        self.stopGlobalMonitor()
        self.globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [
            .leftMouseDown,
            .rightMouseDown,
        ]) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if Self.shouldDismissPopoverOnOutsideClick(
                    isPinned: self.appViewModel.isPinned,
                    hasAttachedSheet: self.panel.attachedSheet != nil,
                    hasModalEditorContext: self.appViewModel.hasPresentedSheetContext,
                    isReadingBrowser: self.appViewModel.isReadingBrowser)
                {
                    self.closePopover(nil)
                }
            }
        }
    }

    private func stopGlobalMonitor() {
        guard let globalEventMonitor else { return }
        NSEvent.removeMonitor(globalEventMonitor)
        self.globalEventMonitor = nil
    }

    private func startLocalKeyMonitor() {
        self.stopLocalKeyMonitor()
        self.localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            let isEditingText = (NSApp.keyWindow?.firstResponder is NSTextView)
            guard let action = Self.resolveShortcutAction(
                keyCode: event.keyCode,
                characters: event.charactersIgnoringModifiers,
                modifiers: event.modifierFlags,
                isPinned: self.appViewModel.isPinned,
                hasAttachedSheet: self.panel.attachedSheet != nil || self.appViewModel.hasPresentedSheetContext,
                hasSidePopover: SideAttachedPopoverRegistry.hasActivePopover,
                isEditingText: isEditingText,
                currentTab: self.appViewModel.activeMenuTab)
            else {
                return event
            }

            switch action {
            case .closeSidePopover:
                SideAttachedPopoverRegistry.closeActivePopover()
            case .closePanel:
                self.closePopover(nil)
            case let .selectTab(tab):
                self.appViewModel.setActiveMenuTab(tab)
            case .focusSearch:
                self.appViewModel.requestSearchFocus()
            }
            return nil
        }
    }

    private func stopLocalKeyMonitor() {
        guard let localKeyMonitor else { return }
        NSEvent.removeMonitor(localKeyMonitor)
        self.localKeyMonitor = nil
    }

    private func observeScreenParameterChanges() {
        let center = NotificationCenter.default
        self.screenParametersObserver = center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main)
        { [weak self] _ in
            Task { @MainActor in
                self?.refreshPopoverMaximumHeight()
                self?.refreshDisplayForBackingScaleChange()
            }
        }

        self.backingPropertiesObserver = center.addObserver(
            forName: NSWindow.didChangeBackingPropertiesNotification,
            object: nil,
            queue: .main)
        { [weak self] notification in
            guard let window = notification.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                guard let self, window === self.statusItem.button?.window else { return }
                self.refreshDisplayForBackingScaleChange()
            }
        }
    }

    private func stopObservingScreenParameters() {
        let center = NotificationCenter.default
        if let screenParametersObserver { center.removeObserver(screenParametersObserver) }
        if let backingPropertiesObserver { center.removeObserver(backingPropertiesObserver) }
        self.screenParametersObserver = nil
        self.backingPropertiesObserver = nil
    }

    private func refreshPopoverMaximumHeight() {
        let maximumHeight = self.computeMaximumPopoverHeight()
        self.popoverLayoutModel.updateMaximumPanelHeight(maximumHeight)
    }

    private func computeMaximumPopoverHeight() -> CGFloat {
        guard let anchorContext = self.resolvedStatusItemAnchorContext(for: statusItem.button) else {
            return self.popoverFallbackMaxHeight
        }

        return anchorContext.maximumHeightBelowMenuBar(
            screenPadding: self.popoverScreenPadding,
            verticalSpacing: self.panelTopSpacing)
    }

    private func applyPopoverSize(preferredHeight: CGFloat, preserveHorizontalPosition: Bool) {
        let targetSize = NSSize(width: Self.popoverContentWidth, height: preferredHeight)

        let widthChanged = abs(panel.frame.width - targetSize.width) > 0.5
        let heightChanged = abs(panel.frame.height - targetSize.height) > 0.5
        guard widthChanged || heightChanged else { return }

        if self.panel.isVisible,
           let origin = resolvedPanelOrigin(
               for: statusItem.button,
               panelSize: targetSize,
               preserveHorizontalPosition: preserveHorizontalPosition)
        {
            let frame = NSRect(origin: origin, size: targetSize)
            self.panel.setFrame(frame, display: true, animate: false)
            return
        }

        var newFrame = self.panel.frame
        newFrame.size = targetSize
        self.panel.setFrame(newFrame, display: true, animate: false)
    }

    private func schedulePanelStabilizationPasses(for button: NSStatusBarButton) {
        self.panelStabilizationTask?.cancel()
        self.panelStabilizationTask = Task { @MainActor [weak self, weak button] in
            for pass in 0..<3 {
                do { try await Task.sleep(nanoseconds: pass == 0 ? 16_000_000 : 40_000_000) }
                catch { return }

                guard
                    let self,
                    let button,
                    self.panel.isVisible
                else {
                    return
                }

                if pass == 0 {
                    self.clearInitialPanelFocus()
                }
                self.refreshPopoverMaximumHeight()
                self.placePanelRelativeToStatusButton(button, preserveHorizontalPosition: true)
            }
        }
    }

    private func clearInitialPanelFocus() {
        guard !(self.panel.firstResponder is NSTextView), self.panel.firstResponder !== self.panel else { return }
        self.panel.makeFirstResponder(nil)
    }

    private func placePanelRelativeToStatusButton(_ button: NSStatusBarButton?, preserveHorizontalPosition: Bool) {
        guard let origin = resolvedPanelOrigin(
            for: button,
            panelSize: panel.frame.size,
            preserveHorizontalPosition: preserveHorizontalPosition)
        else {
            return
        }
        self.panel.setFrameOrigin(origin)
    }

    private func resolvedPanelOrigin(
        for button: NSStatusBarButton?,
        panelSize: NSSize,
        preserveHorizontalPosition: Bool) -> NSPoint?
    {
        guard let anchorContext = self.resolvedStatusItemAnchorContext(for: button) else { return nil }

        let placement = anchorContext.menuBarDropdownPlacement(
            panelSize: panelSize,
            options: MenuBarDropdownPlacementOptions(
                horizontalPadding: self.panelHorizontalPadding,
                verticalSpacing: self.panelTopSpacing,
                screenPadding: self.popoverScreenPadding,
                lockedOriginX: self.lockedPanelOriginX,
                preserveHorizontalPosition: preserveHorizontalPosition))

        self.lockedPanelOriginX = placement.lockedOriginX

        return placement.frame.origin
    }

    private func resolvedStatusItemAnchorContext(for button: NSStatusBarButton?) -> PanelAnchorContext? {
        PanelAnchorContext.resolve(for: button)
    }

    private func presentBanner(_ banner: StatusItemBanner) {
        guard self.appViewModel.statusItemBanner?.id == banner.id else { return }
        guard !self.appViewModel.isAskingToQuit else {
            self.appViewModel.statusItemBanner = nil
            return
        }
        self.ensureBannerContent(banner)
        self.placeBannerRelativeToStatusButton(self.statusItem.button)

        let shouldAnimate = !self.bannerPanel.isVisible
        if shouldAnimate {
            self.bannerPanel.alphaValue = 0
            self.bannerPanel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.bannerPanel.animator().alphaValue = 1
            }
        } else {
            self.bannerPanel.alphaValue = 1
            self.bannerPanel.orderFrontRegardless()
        }

        self.bannerDismissTask?.cancel()
        let bannerID = banner.id
        self.bannerDismissTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: self?.bannerDisplayDurationNanoseconds ?? 2_600_000_000)
            } catch {
                return
            }

            guard let self, self.appViewModel.statusItemBanner?.id == bannerID else { return }
            self.appViewModel.statusItemBanner = nil
        }
    }

    private func dismissBanner(animated: Bool) {
        self.bannerDismissTask?.cancel()
        self.bannerDismissTask = nil

        guard self.bannerPanel.isVisible || self.bannerHostingController != nil else { return }
        let hideBannerIfStillInactive = { [weak self] in
            guard let self, self.appViewModel.statusItemBanner == nil else { return }
            self.hideBanner()
        }

        guard animated, self.bannerPanel.isVisible else {
            hideBannerIfStillInactive()
            return
        }

        let animationDuration = 0.16
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            self.bannerPanel.animator().alphaValue = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + animationDuration) {
            hideBannerIfStillInactive()
        }
    }

    private func hideBanner() {
        self.bannerPanel.orderOut(nil)
        self.bannerPanel.alphaValue = 0
        self.bannerPanel.contentViewController = nil
        self.bannerHostingController = nil
    }

    private func ensureBannerContent(_ banner: StatusItemBanner) {
        if self.bannerHostingController == nil {
            self.bannerHostingController = NSHostingController(rootView: StatusItemBannerRootView(banner: banner))
        } else {
            self.bannerHostingController?.rootView = StatusItemBannerRootView(banner: banner)
        }
        self.bannerPanel.contentViewController = self.bannerHostingController
        self.bannerPanel.setContentSize(Self.bannerPanelSize)
    }

    private func placeBannerRelativeToStatusButton(_ button: NSStatusBarButton?) {
        guard
            let anchorContext = self.resolvedStatusItemAnchorContext(for: button)
        else {
            return
        }

        let placement = anchorContext.menuBarDropdownPlacement(
            panelSize: Self.bannerPanelSize,
            options: MenuBarDropdownPlacementOptions(
                horizontalPadding: self.panelHorizontalPadding,
                verticalSpacing: self.bannerTopSpacing,
                screenPadding: self.popoverScreenPadding,
                lockedOriginX: nil,
                preserveHorizontalPosition: false))
        self.bannerPanel.setFrame(placement.frame, display: true, animate: false)
    }
}
