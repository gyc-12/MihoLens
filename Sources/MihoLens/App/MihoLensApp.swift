import AppKit
import Combine
import SwiftUI

@main
struct MihoLensApp: App {
    @NSApplicationDelegateAdaptor(MihoLensAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            SettingsWindowSuppressor()
                .frame(width: 0, height: 0)
        }
        .commands {
            AppCommands(state: self.appDelegate.commandsState, appDelegate: self.appDelegate)
        }
    }
}

private struct SettingsWindowSuppressor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        SuppressorNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class SuppressorNSView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.alphaValue = 0
            window.orderOut(nil)
            window.close()
        }
    }
}

@MainActor
final class AppCommandsState: ObservableObject {
    struct Snapshot: Equatable {
        let language: AppLanguage
        let isTunEnabled: Bool
        let isTunToggleEnabled: Bool
        let isModeSwitchEnabled: Bool
        let primaryCoreActionLabel: String
        let isPrimaryCoreActionEnabled: Bool
        let isStopEnabled: Bool

        @MainActor
        init(session: AppViewModel) {
            self.language = session.uiLanguage
            self.isTunEnabled = session.isTunEnabled
            self.isTunToggleEnabled = session.isTunToggleEnabled
            self.isModeSwitchEnabled = session.isModeSwitchEnabled
            self.primaryCoreActionLabel = session.primaryCoreActionLabel
            self.isPrimaryCoreActionEnabled = session.isPrimaryCoreActionEnabled && !session.isRemoteTarget
            self.isStopEnabled = !session.isRemoteTarget && !session.isCoreActionProcessing
        }
    }

    @Published private(set) var snapshot: Snapshot
    private var observation: AnyCancellable?

    init(session: AppViewModel) {
        self.snapshot = Snapshot(session: session)
        let remoteStore = session.remoteMachineStore
        let changes = [
            session.$uiLanguage.map { _ in () }.eraseToAnyPublisher(),
            session.$isTunEnabled.map { _ in () }.eraseToAnyPublisher(),
            session.$isTunSyncing.map { _ in () }.eraseToAnyPublisher(),
            session.$lifecycle.map { _ in () }.eraseToAnyPublisher(),
            session.$apiStatus.map { _ in () }.eraseToAnyPublisher(),
            remoteStore.$activeTargetID.map { _ in () }.eraseToAnyPublisher(),
            remoteStore.$machines.map { _ in () }.eraseToAnyPublisher(),
        ]
        self.observation = Publishers.MergeMany(changes)
            // Read the derived state after @Published properties have been assigned.
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak session] _ in
                guard let self, let session else { return }
                let next = Snapshot(session: session)
                if next != self.snapshot { self.snapshot = next }
            }
    }
}

private struct AppCommands: Commands {
    @ObservedObject var state: AppCommandsState
    let appDelegate: MihoLensAppDelegate

    private var session: AppViewModel { self.appDelegate.appViewModel }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(self.tr("ui.tab.system")) {
                self.appDelegate.showSettingsPanel()
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandMenu(self.tr("ui.menu.quick")) {
            Button(self.tr("ui.quick.system_proxy")) {
                Task {
                    let target = !self.session.isSystemProxyEnabled
                    await self.session.toggleSystemProxy(target)
                    guard self.session.isSystemProxyEnabled == target else { return }
                    self.showBanner(
                        symbol: "network",
                        title: self.session.tr("ui.quick.system_proxy"),
                        detail: self.session.tr(target ? "log.system_proxy.enabled" : "log.system_proxy.disabled"))
                }
            }
            .keyboardShortcut("s", modifiers: .command)

            Button(self.state.snapshot.isTunEnabled ? self.tr("ui.action.disable_tun") : self.tr("ui.action.enable_tun")) {
                Task {
                    let target = !self.session.isTunEnabled
                    await self.session.toggleTunMode(target)
                    guard self.session.isTunEnabled == target else { return }
                    self.showBanner(
                        symbol: "point.3.connected.trianglepath.dotted",
                        title: self.session.tr("ui.quick.tun_mode"),
                        detail: self.session.tr(target ? "log.tun.enabled" : "log.tun.disabled"))
                }
            }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(!self.state.snapshot.isTunToggleEnabled)

            Divider()

            ForEach(Self.modeShortcuts, id: \.mode) { entry in
                Button(self.tr(entry.key)) {
                    Task {
                        await self.session.switchMode(to: entry.mode)
                        guard self.session.currentMode == entry.mode else { return }
                        self.showBanner(
                            symbol: entry.symbol,
                            title: self.session.tr("ui.banner.mode.title"),
                            detail: self.session.tr(entry.key))
                    }
                }
                .keyboardShortcut(entry.shortcut, modifiers: [.control, .command])
                .disabled(!self.state.snapshot.isModeSwitchEnabled)
            }

            Divider()

            Button(self.tr("ui.quick.copy_terminal")) { self.session.copyLocalProxyCommand() }
                .keyboardShortcut("c", modifiers: [.command, .shift])

            Button(self.tr("ui.quick.copy_terminal_current_endpoint")) {
                self.session.copyManagedEndpointProxyCommand()
            }
            .keyboardShortcut("c", modifiers: [.command, .option])

            Divider()

            Button(self.state.snapshot.primaryCoreActionLabel) {
                let title = self.session.primaryCoreActionLabel
                let symbol = self.session.primaryCoreActionIconName
                Task {
                    await self.session.performPrimaryCoreAction()
                    guard self.session.isRuntimeRunning else { return }
                    self.showBanner(symbol: symbol, title: title, detail: self.session.selectedConfigName)
                }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!self.state.snapshot.isPrimaryCoreActionEnabled)

            Button(self.tr("ui.action.stop")) {
                Task {
                    await self.session.stopCore()
                    guard !self.session.isRuntimeRunning else { return }
                    self.showBanner(
                        symbol: "stop.fill",
                        title: self.session.tr("ui.action.stop"),
                        detail: self.session.selectedConfigName)
                }
            }
            .keyboardShortcut(".", modifiers: [.command, .shift])
            .disabled(!self.state.snapshot.isStopEnabled)
        }

        CommandMenu("Panel") {
            ForEach(Self.panelShortcuts, id: \.tab) { entry in
                Button(self.tr(entry.key)) { self.session.setActiveMenuTab(entry.tab) }
                    .keyboardShortcut(entry.shortcut, modifiers: [.command, .option])
            }
            Button(self.tr("ui.tab.system")) { self.session.setActiveMenuTab(.system) }
                .keyboardShortcut("5", modifiers: [.command, .option])
        }
    }

    private static let modeShortcuts: [(mode: CoreMode, key: String, symbol: String, shortcut: KeyEquivalent)] = [
        (.rule, "ui.mode.rule", "shield.lefthalf.filled", "1"),
        (.global, "ui.mode.global", "globe", "2"),
        (.direct, "ui.mode.direct", "bolt.fill", "3"),
    ]

    @MainActor
    private func showBanner(symbol: String, title: String, detail: String) {
        self.session.statusItemBanner = StatusItemBanner(
            symbolName: symbol,
            title: title,
            primaryDetail: detail,
            secondaryDetail: nil)
    }

    private static let panelShortcuts: [(tab: RootTab, key: String, shortcut: KeyEquivalent)] = [
        (.proxy, "ui.tab.proxy", "1"),
        (.rules, "ui.tab.rules", "2"),
        (.connections, "ui.tab.connections", "3"),
        (.logs, "ui.tab.logs", "4"),
    ]

    private func tr(_ key: String) -> String {
        L10n.t(key, language: self.state.snapshot.language)
    }
}
