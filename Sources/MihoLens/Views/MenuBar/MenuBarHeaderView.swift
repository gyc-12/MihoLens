import SwiftUI

// swiftlint:disable:next type_name
private typealias T = MenuBarLayoutTokens

extension CompactMenuItem {
    /// Low-frequency header actions, kept away from the start/stop button.
    @MainActor
    static func panelActions(model: AppViewModel, isSwitchingMachine: Bool) -> [Self] {
        [
            .action(model.tr("ui.action.open_webui"), isDisabled: isSwitchingMachine, symbol: "safari") {
                model.openControllerWebUI()
            },
            .action(model.tr("ui.quick_rule.browser"), isDisabled: !model.canEditQuickRules, symbol: "plus.circle",
                    toolTip: model.isRemoteTarget ? model.tr("ui.quick_rule.local_only") : nil) {
                Task { await model.openBrowserQuickRule() }
            },
            .separator,
            .action(model.tr("app.primary.restart"),
                    isDisabled: model.isRemoteTarget || !model.isRuntimeRunning || !model.isPrimaryCoreActionEnabled,
                    symbol: "arrow.clockwise") {
                Task { await model.performPrimaryCoreAction() }
            },
            .separator,
            .action(model.tr("ui.action.quit_app"), symbol: "power") {
                Task { await model.quitApp() }
            },
        ]
    }
}

struct MenuBarHeaderView: TranslatingView {
    @EnvironmentObject var appViewModel: AppViewModel
    @EnvironmentObject var remoteMachineStore: RemoteMachineStore
    @Binding var showRemoteMachineManager: Bool
    @Binding var isSwitchingMachine: Bool
    @Environment(\.openURL) private var openURL

    var headerLogoSize: CGFloat {
        36
    }

    var body: some View {
        self.topHeader
    }

    var topHeader: some View {
        HStack(alignment: .center, spacing: T.space8) {
            HStack(alignment: .center, spacing: T.space8) {
                Button {
                    guard let url = URL(string: "https://github.com/gyc-12/MihoLens") else { return }
                    self.openURL(url)
                } label: {
                    ZStack {
                        if let brandImage = self.appViewModel.currentAppIconImage {
                            Image(nsImage: brandImage)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .frame(width: self.headerLogoSize, height: self.headerLogoSize)
                        } else {
                            Image(systemName: "paperplane.fill")
                                .renderingMode(.template)
                                .symbolRenderingMode(.monochrome)
                                .resizable()
                                .scaledToFit()
                                .frame(width: self.headerLogoSize, height: self.headerLogoSize)
                                .foregroundStyle(nativeAccent)
                        }
                    }
                    .frame(width: self.headerLogoSize, height: self.headerLogoSize)
                }
                .buttonStyle(.plain)
                .suppressesFocusRing()
                .help(self.tr("ui.action.open_project_homepage"))
                .accessibilityLabel(self.tr("ui.action.open_project_homepage"))

                VStack(alignment: .leading, spacing: T.space2) {
                    HStack(spacing: T.space6) {
                        Text("MihoLens")
                            .font(.app(size: T.FontSize.title3, weight: .semibold))
                            .foregroundStyle(nativePrimaryLabel)
                        if self.appViewModel.isTunEnabled {
                            SemanticTag(text: "TUN", tint: self.nativeTeal)
                        }
                    }

                    HStack(spacing: T.space4) {
                        self.headerConnectionControl
                        if self.appViewModel.isExternalControllerWildcardIPv4 {
                            self.headerControllerWarningIcon
                        }
                    }
                }
            }

            Spacer(minLength: T.space6)

            HStack(spacing: T.space2) {
                self.compactTopIcon(
                    self.appViewModel.isPinned ? "pin.fill" : "pin",
                    label: self.appViewModel.isPinned ? self.tr("ui.action.unpin") : self.tr("ui.action.pin"),
                    toneOverride: self.appViewModel.isPinned ? nativeInfo : nativeTertiaryLabel)
                {
                    self.appViewModel.togglePinned()
                }

                self.compactTopIcon(
                    self.appViewModel.isRuntimeRunning ? "stop.circle" : "play.circle",
                    label: self.appViewModel.isRuntimeRunning ? self.tr("ui.action.stop") : self
                        .tr("app.primary.start"),
                    toneOverride: self.appViewModel.isRuntimeRunning ? nativeWarning : nativePositive)
                {
                    if self.appViewModel.isRuntimeRunning {
                        await self.appViewModel.stopCore()
                    } else {
                        await self.appViewModel.startCore(trigger: .manual)
                    }
                }
                .disabled(self.appViewModel.isRemoteTarget || self.appViewModel.isCoreActionProcessing)
                .opacity((self.appViewModel.isRemoteTarget || self.appViewModel.isCoreActionProcessing) ? 0.6 : 1)

                self.compactIconMenu(
                    symbol: "ellipsis.circle",
                    label: self.tr("ui.action.more"),
                    items: CompactMenuItem.panelActions(model: self.appViewModel, isSwitchingMachine: self.isSwitchingMachine))
            }
            .padding(3)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(.vertical, T.space12)
        .sheet(isPresented: self.$showRemoteMachineManager) {
            RemoteMachineManagerView(
                store: self.remoteMachineStore,
                localControllerDisplay: self.appViewModel.localExternalControllerDisplay)
            { target in
                self.isSwitchingMachine = true
                Task { @MainActor in
                    await self.appViewModel.switchToMachineTarget(target)
                    self.isSwitchingMachine = false
                }
            }
        }
    }

    var headerConnectionControl: some View {
        AttachedPopoverMenu(
            expandAnchor: false,
            opensOnHover: false,
            onWillPresent: {
                self.remoteMachineStore.checkAllConnectivity()
            },
            label: { _ in
                HStack(spacing: T.space6) {
                    if self.isSwitchingMachine {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 10, height: 10)
                    } else {
                        Circle()
                            .fill(self.headerConnectionStatusTint)
                            .frame(width: 6, height: 6)
                            .shadow(color: self.headerConnectionStatusTint.opacity(0.25), radius: 3)
                            .accessibilityHidden(true)
                    }

                    Text(self.headerConnectionDisplayText)
                        .font(.appMono(size: T.FontSize.caption))
                        .foregroundStyle(nativeSecondaryLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(nativeTertiaryLabel)
                }
                .contentShape(Rectangle())
            },
            content: { dismiss in
                self.headerPopoverSection(self.tr("ui.machine.local_label"))
                AttachedPopoverMenuItem(
                    title: self.tr("ui.machine.local"),
                    leadingSymbol: "desktopcomputer",
                    leadingTint: self.nativeInfo.opacity(T.Opacity.solid),
                    selected: self.remoteMachineStore.activeTarget.isLocal,
                    selectionIndicatorPlacement: .trailing)
                {
                    dismiss()
                    guard !self.remoteMachineStore.activeTarget.isLocal else { return }
                    self.isSwitchingMachine = true
                    Task { @MainActor in
                        await self.appViewModel.switchToMachineTarget(.local)
                        self.isSwitchingMachine = false
                    }
                }

                if !self.remoteMachineStore.machines.isEmpty {
                    AttachedPopoverMenuDivider()
                    self.headerPopoverSection(self.tr("ui.machine.remote_label"))
                }

                ForEach(self.remoteMachineStore.machines) { machine in
                    let status = self.remoteMachineStore.statusFor(machine.id)
                    let isSelected = self.remoteMachineStore.activeTargetID == machine.id
                    AttachedPopoverMenuItem(
                        title: machine.name,
                        leadingSymbol: "network",
                        leadingTint: self.machineStatusTint(status),
                        selected: isSelected,
                        selectionIndicatorPlacement: .trailing)
                    {
                        dismiss()
                        guard !isSelected else { return }
                        self.isSwitchingMachine = true
                        Task { @MainActor in
                            await self.appViewModel.switchToMachineTarget(.remote(machine))
                            self.isSwitchingMachine = false
                        }
                    }
                    .disabled(!status.isConnected && !isSelected)
                }

                AttachedPopoverMenuDivider()
                AttachedPopoverMenuItem(
                    title: self.tr("ui.machine.manage"),
                    leadingSymbol: "slider.horizontal.3",
                    leadingTint: self.nativeSecondaryLabel)
                {
                    dismiss()
                    self.showRemoteMachineManager = true
                }
            })
            .disabled(self.isSwitchingMachine)
    }

    var headerControllerWarningIcon: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.app(size: T.FontSize.caption, weight: .semibold))
            .foregroundStyle(nativeWarning)
            .help(self.tr("ui.controller.lan_warning"))
            .accessibilityLabel(self.tr("ui.controller.lan_warning"))
    }

    func headerPopoverSection(_ title: String) -> some View {
        Text(title)
            .font(.app(size: T.FontSize.caption, weight: .bold))
            .foregroundStyle(nativeTertiaryLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, T.space6)
            .padding(.top, T.space2)
            .padding(.bottom, T.space1)
            .textCase(.uppercase)
    }

    var machineSwitcherStatus: MachineConnectionStatus? {
        guard case let .remote(machine) = remoteMachineStore.activeTarget else { return nil }
        return self.remoteMachineStore.statusFor(machine.id)
    }

    var headerConnectionDisplayText: String {
        self.appViewModel.externalControllerDisplay
    }

    var headerConnectionStatusTint: Color {
        if let status = self.machineSwitcherStatus {
            return self.machineStatusTint(status)
        }
        return self.statusColor
    }
}
